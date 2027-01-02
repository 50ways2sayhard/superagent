import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/preview/state/preview_cubit.dart';
import 'package:superagent_gui/features/preview/state/preview_session_registry.dart';
import 'package:superagent_gui/features/preview/ui/preview_tab.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';

import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

Future<({ConnectionBloc conn, FakeTransport transport})> _makeConnectedBloc({
  bool admin = true,
  List<ProjectView> projects = const [
    ProjectView(id: 'proj-1', name: 'demo', kind: 'local', path: '/tmp/demo'),
  ],
  WorkspacePreviewStateView? previewState,
  List<PreviewLogEntryView> logs = const [],
}) async {
  final transport =
      FakeTransport(
          user: HubUser(login: admin ? 'alice' : 'bob', admin: admin),
          initialProjects: projects,
        )
        ..currentPreviewState = previewState
        ..currentPreviewLogs = logs;

  final conn = ConnectionBloc(
    clientFactory: ({required String baseUrl, required String token}) =>
        transport,
  );
  conn.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:7788',
      token: 'alice-token',
    ),
  );
  await conn.stream.firstWhere((s) => s.isConnected);
  return (conn: conn, transport: transport);
}

Future<void> _settleDockAnimation(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump(const Duration(milliseconds: 500));
}

Future<void> _pumpFrames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  await tester.pump(const Duration(milliseconds: 100));
}

Future<
  ({
    FakeTransport transport,
    ConnectionBloc conn,
    ShellLayoutCubit layout,
    PreviewSessionRegistry previewRegistry,
  })
>
_pumpConnectedShell(
  WidgetTester tester, {
  List<ProjectView> projects = const [
    ProjectView(id: 'proj-1', name: 'demo', kind: 'local', path: '/tmp/demo'),
  ],
  WorkspacePreviewStateView? previewState,
  List<PreviewLogEntryView> logs = const [],
  Size surfaceSize = const Size(1440, 900),
}) async {
  tester.view.physicalSize = surfaceSize;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final transport =
      FakeTransport(
          user: const HubUser(login: 'alice', admin: true),
          initialProjects: projects,
        )
        ..currentPreviewState = previewState
        ..currentPreviewLogs = logs;
  final conn = ConnectionBloc(
    clientFactory: ({required String baseUrl, required String token}) =>
        transport,
  );
  final layout = ShellLayoutCubit();
  final terminalRegistry = TerminalSessionRegistry(
    connection: conn,
    adapterFactory: FakeTerminalEmulatorAdapter.new,
  );
  final previewRegistry = PreviewSessionRegistry(
    connection: conn,
    logPollFallbackInterval: const Duration(hours: 1),
  );
  addTearDown(() {
    previewRegistry.dispose();
    terminalRegistry.dispose();
    layout.close();
    conn.close();
  });

  await tester.pumpWidget(
    SuperAgentGuiApp(
      connectionBloc: conn,
      layoutCubit: layout,
      terminalSessionRegistry: terminalRegistry,
      previewSessionRegistry: previewRegistry,
    ),
  );
  await tester.pumpAndSettle();

  conn.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:7788',
      token: 'alice-token',
    ),
  );
  await tester.pumpAndSettle();

  return (
    transport: transport,
    conn: conn,
    layout: layout,
    previewRegistry: previewRegistry,
  );
}

void main() {
  group('PreviewSessionRegistry', () {
    test('reuses cubit per tabId and disposes cleanly on tab close', () async {
      final (:conn, transport: _) = await _makeConnectedBloc();
      addTearDown(conn.close);

      final registry = PreviewSessionRegistry(
        connection: conn,
        logPollFallbackInterval: const Duration(hours: 1),
      );
      addTearDown(registry.dispose);

      final c1 = registry.cubitFor(
        tabId: 'preview-1',
        projectName: 'demo',
        rootPath: '/tmp/demo',
      );
      final c1Again = registry.cubitFor(
        tabId: 'preview-1',
        projectName: 'demo',
        rootPath: '/tmp/demo',
      );
      final c2 = registry.cubitFor(
        tabId: 'preview-2',
        projectName: 'other',
        rootPath: '/tmp/other',
      );

      expect(identical(c1, c1Again), isTrue);
      expect(identical(c1, c2), isFalse);
      expect(registry.activeCount, 2);
      expect(registry.containsTab('preview-1'), isTrue);

      registry.disposeTabById('preview-1');
      await Future<void>.delayed(Duration.zero);

      expect(c1.isClosed, isTrue);
      expect(c2.isClosed, isFalse);
      expect(registry.containsTab('preview-1'), isFalse);
      expect(registry.activeCount, 1);

      registry.disposeAllByIds(const ['preview-2']);
      await Future<void>.delayed(Duration.zero);

      expect(c2.isClosed, isTrue);
      expect(registry.activeCount, 0);
    });

    test('dispose closes all tracked cubits and clears the registry', () async {
      final (:conn, transport: _) = await _makeConnectedBloc();
      addTearDown(conn.close);

      final registry = PreviewSessionRegistry(
        connection: conn,
        logPollFallbackInterval: const Duration(hours: 1),
      );

      final c1 = registry.cubitFor(
        tabId: 'preview-1',
        projectName: 'demo',
        rootPath: '/tmp/demo',
      );
      final c2 = registry.cubitFor(
        tabId: 'preview-2',
        projectName: 'other',
        rootPath: '/tmp/other',
      );
      expect(registry.activeCount, 2);

      registry.dispose();
      await Future<void>.delayed(Duration.zero);

      expect(c1.isClosed, isTrue);
      expect(c2.isClosed, isTrue);
      expect(registry.activeCount, 0);
      expect(registry.containsTab('preview-1'), isFalse);
      expect(registry.containsTab('preview-2'), isFalse);
    });

    test(
      'RightDockCubit onTabClosed and onReset close and remove PreviewCubit',
      () async {
        final (:conn, transport: _) = await _makeConnectedBloc();
        addTearDown(conn.close);

        final registry = PreviewSessionRegistry(
          connection: conn,
          logPollFallbackInterval: const Duration(hours: 1),
        );
        addTearDown(registry.dispose);

        final dock = RightDockCubit(
          connection: conn,
          onTabClosed: (tab) => registry.disposeTabById(tab.id),
          onReset: (tabs) =>
              registry.disposeAllByIds(tabs.map((t) => t.id).toList()),
        );
        addTearDown(dock.close);

        final tab1 = dock.openPreviewTab(
          rootPath: '/tmp/demo',
          projectName: 'demo',
        )!;
        final cubit1 = registry.cubitFor(
          tabId: tab1.id,
          rootPath: tab1.rootPath,
          projectName: tab1.projectName,
        );
        expect(registry.containsTab(tab1.id), isTrue);

        dock.closeTab(tab1.id);
        await Future<void>.delayed(Duration.zero);
        expect(registry.containsTab(tab1.id), isFalse);
        expect(cubit1.isClosed, isTrue);

        final tab2 = dock.openPreviewTab(
          rootPath: '/tmp/demo',
          projectName: 'demo',
        )!;
        final cubit2 = registry.cubitFor(
          tabId: tab2.id,
          rootPath: tab2.rootPath,
          projectName: tab2.projectName,
        );
        expect(registry.containsTab(tab2.id), isTrue);

        conn.add(const ConnectionDisconnected());
        await conn.stream.firstWhere((s) => !s.isConnected);
        await Future<void>.delayed(Duration.zero);
        expect(registry.containsTab(tab2.id), isFalse);
        expect(cubit2.isClosed, isTrue);
      },
    );

    test('hub switch through connecting resets RightDockCubit and disposes PreviewCubit', () async {
      final transportA = FakeTransport(
        user: const HubUser(login: 'alice', admin: true),
        initialProjects: const [
          ProjectView(
            id: 'proj-1',
            name: 'demo',
            kind: 'local',
            path: '/tmp/demo',
          ),
        ],
      );
      final transportB = FakeTransport(
        user: const HubUser(login: 'alice', admin: true),
        initialProjects: const [
          ProjectView(
            id: 'proj-2',
            name: 'remote-demo',
            kind: 'local',
            path: '/tmp/remote-demo',
          ),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required String baseUrl, required String token}) =>
            baseUrl.contains('8899') ? transportB : transportA,
      );
      addTearDown(conn.close);

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'alice-token',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);

      final registry = PreviewSessionRegistry(
        connection: conn,
        logPollFallbackInterval: const Duration(hours: 1),
      );
      addTearDown(registry.dispose);

      final dock = RightDockCubit(
        connection: conn,
        onTabClosed: (tab) => registry.disposeTabById(tab.id),
        onReset: (tabs) =>
            registry.disposeAllByIds(tabs.map((t) => t.id).toList()),
      );
      addTearDown(dock.close);

      final tab = dock.openPreviewTab(
        rootPath: '/tmp/demo',
        projectName: 'demo',
      )!;
      final cubit = registry.cubitFor(
        tabId: tab.id,
        rootPath: tab.rootPath,
        projectName: tab.projectName,
      );
      expect(registry.containsTab(tab.id), isTrue);

      // Switch to a different Hub: ConnectionBloc transitions through
      // connecting -> connected, triggering RightDockCubit.onReset.
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:8899',
          token: 'alice-token-2',
        ),
      );
      await conn.stream.firstWhere(
        (s) => s.isConnected && s.hubUrl == 'http://127.0.0.1:8899',
      );
      await Future<void>.delayed(Duration.zero);

      expect(dock.state.tabs, isEmpty);
      expect(registry.containsTab(tab.id), isFalse);
      expect(registry.activeCount, 0);
      expect(cubit.isClosed, isTrue);
    });
  });

  group('Right Dock Preview entry points & session persistence', () {
    testWidgets(
      '_EmptyDockLauncher renders Preview card and opens Preview tab on tap',
      (tester) async {
        final env = await _pumpConnectedShell(
          tester,
          previewState: const WorkspacePreviewStateView(
            workspaceRoot: '/tmp/demo',
            configPath: '/tmp/demo/.superagent/launch.json',
            hasConfig: false,
            autoVerify: true,
          ),
        );

        // Open Right Dock to see _EmptyDockLauncher.
        env.layout.openInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);

        final previewCard = find.byKey(
          const Key('shell.rightDock.launch.preview'),
        );
        expect(previewCard, findsOneWidget);
        expect(
          find.descendant(of: previewCard, matching: find.text('预览')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: previewCard,
            matching: find.byIcon(LucideIcons.globe),
          ),
          findsOneWidget,
        );

        await tester.tap(previewCard);
        await _pumpFrames(tester);

        expect(find.byType(PreviewTab), findsOneWidget);
        expect(env.previewRegistry.activeCount, 1);

        // Unmount before teardown so animations/timers are cleanly disposed.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'Quick Search matches preview and 预览, opens Preview tab, and expands collapsed Right Dock',
      (tester) async {
        final env = await _pumpConnectedShell(
          tester,
          previewState: const WorkspacePreviewStateView(
            workspaceRoot: '/tmp/demo',
            configPath: '/tmp/demo/.superagent/launch.json',
            hasConfig: false,
            autoVerify: true,
          ),
        );

        expect(env.layout.state.rightInspectorOpen, isFalse);

        // Open Quick Search via Ctrl+K and search "preview".
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        final searchInput = find.byKey(const Key('shell.quickSearch.input'));
        expect(searchInput, findsOneWidget);

        await tester.enterText(searchInput, 'preview');
        await tester.pumpAndSettle();

        final previewCmdItem = find.byKey(
          const Key('shell.quickSearch.item.command.open_preview_tab'),
        );
        expect(previewCmdItem, findsOneWidget);
        expect(
          find.descendant(
            of: previewCmdItem,
            matching: find.byIcon(LucideIcons.globe),
          ),
          findsOneWidget,
        );

        // Also verify Chinese keyword "预览" matches the same command.
        await tester.enterText(searchInput, '预览');
        await tester.pumpAndSettle();
        expect(previewCmdItem, findsOneWidget);

        // Execute the command.
        await tester.tap(previewCmdItem);
        await _settleDockAnimation(tester);

        expect(env.layout.state.rightInspectorOpen, isTrue);
        expect(find.byType(PreviewTab), findsOneWidget);
        expect(env.previewRegistry.activeCount, 1);

        // Collapse the dock and execute Quick Search again: focuses existing tab without duplicating.
        env.layout.toggleRightInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);
        expect(env.layout.state.rightInspectorOpen, isFalse);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          'preview',
        );
        await tester.pumpAndSettle();
        await tester.tap(previewCmdItem);
        await _settleDockAnimation(tester);

        expect(env.layout.state.rightInspectorOpen, isTrue);
        expect(find.byType(PreviewTab), findsOneWidget);
        expect(env.previewRegistry.activeCount, 1);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'collapsing AnimatedRightDockSlot unmounts PreviewTab and reopening restores full PreviewCubit state',
      (tester) async {
        const sampleLogs = [
          PreviewLogEntryView(
            seq: 1,
            server: 'web',
            stream: 'stdout',
            line: 'VITE v6 ready at http://localhost:5173',
            at: 1700000000000,
          ),
          PreviewLogEntryView(
            seq: 2,
            server: 'api',
            stream: 'stderr',
            line: 'WARN slow query',
            at: 1700000001000,
          ),
        ];

        final env = await _pumpConnectedShell(
          tester,
          previewState: const WorkspacePreviewStateView(
            workspaceRoot: '/tmp/demo',
            configPath: '/tmp/demo/.superagent/launch.json',
            hasConfig: true,
            autoVerify: true,
            servers: [
              PreviewServerStateView(
                name: 'web',
                command: 'npm run dev',
                cwd: '/tmp/demo',
                port: 5173,
                url: 'http://localhost:5173',
                status: 'running',
              ),
              PreviewServerStateView(
                name: 'api',
                command: 'node server.js',
                cwd: '/tmp/demo',
                port: 8080,
                url: 'http://localhost:8080',
                status: 'running',
              ),
            ],
          ),
          logs: sampleLogs,
        );

        // Open wide dock and launch Preview from _EmptyDockLauncher.
        env.layout.openInspector(sizeClass: WindowSizeClass.expanded);
        env.layout.toggleRightInspectorWide();
        await _settleDockAnimation(tester);
        await tester.tap(
          find.byKey(const Key('shell.rightDock.launch.preview')),
        );
        await _pumpFrames(tester);

        final previewElement = tester.element(
          find.byKey(const Key('preview.tab.root')),
        );
        final cubit = previewElement.read<PreviewCubit>();
        final dock = previewElement.read<RightDockCubit>();
        final tabId = dock.state.activeTabId;
        expect(env.previewRegistry.maybeCubitFor(tabId), same(cubit));

        // Mutate URL history, viewport, logs drawer, server filter, stream filter, and buffer logs.
        cubit.navigateToUrl('http://localhost:5173/dashboard');
        cubit.navigateToUrl('http://localhost:5173/settings');
        cubit.goBack(); // currentUrl = /dashboard, historyIndex = 1
        cubit.setViewport(PreviewViewportPreset.mobile);
        cubit.toggleLogsDrawer();
        cubit.setLogServerFilter('web');
        cubit.toggleLogStreamFilter('stderr'); // keep only stdout
        await _pumpFrames(tester);

        expect(cubit.state.currentUrl, 'http://localhost:5173/dashboard');
        expect(cubit.state.history.length, greaterThanOrEqualTo(2));
        final savedHistory = List<String>.from(cubit.state.history);
        final savedHistoryIndex = cubit.state.historyIndex;
        expect(cubit.state.viewport, PreviewViewportPreset.mobile);
        expect(cubit.state.logsOpen, isTrue);
        expect(cubit.state.logServerFilter, 'web');
        expect(cubit.state.logStreamFilters, {'stdout'});
        expect(cubit.state.logs, hasLength(2));
        expect(cubit.state.logTransportMode, PreviewLogTransportMode.streaming);

        // Collapse Right Dock completely: AnimatedRightDockSlot must unmount PreviewTab
        // and pause log transport without closing the registry-owned PreviewCubit.
        env.layout.toggleRightInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        expect(find.byType(PreviewTab), findsNothing);
        expect(cubit.isClosed, isFalse);
        expect(cubit.state.logTransportMode, PreviewLogTransportMode.idle);

        // Reopen Right Dock: PreviewTab remounts bound to the exact same PreviewCubit
        // and resumes log transport.
        env.layout.openInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        expect(find.byType(PreviewTab), findsOneWidget);

        final remountedCubit = tester
            .element(find.byKey(const Key('preview.tab.root')))
            .read<PreviewCubit>();
        expect(identical(remountedCubit, cubit), isTrue);
        expect(
          remountedCubit.state.currentUrl,
          'http://localhost:5173/dashboard',
        );
        expect(remountedCubit.state.history, savedHistory);
        expect(remountedCubit.state.historyIndex, savedHistoryIndex);
        expect(remountedCubit.state.viewport, PreviewViewportPreset.mobile);
        expect(remountedCubit.state.logsOpen, isTrue);
        expect(remountedCubit.state.logServerFilter, 'web');
        expect(remountedCubit.state.logStreamFilters, {'stdout'});
        expect(remountedCubit.state.logs, hasLength(2));
        expect(
          remountedCubit.state.logTransportMode,
          PreviewLogTransportMode.streaming,
        );

        // Verify the remounted URL field displays the restored currentUrl.
        final urlEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('preview.toolbar.urlField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(urlEditable.controller.text, 'http://localhost:5173/dashboard');

        // Closing the Preview tab disposes and removes the cubit from the registry.
        dock.closeTab(tabId);
        await _pumpFrames(tester);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        expect(env.previewRegistry.containsTab(tabId), isFalse);
        expect(env.previewRegistry.activeCount, 0);
        expect(cubit.isClosed, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'disconnecting Hub connection resets RightDockCubit and disposes PreviewCubit from registry',
      (tester) async {
        final env = await _pumpConnectedShell(
          tester,
          previewState: const WorkspacePreviewStateView(
            workspaceRoot: '/tmp/demo',
            configPath: '/tmp/demo/.superagent/launch.json',
            hasConfig: false,
            autoVerify: true,
          ),
        );

        env.layout.openInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);
        await tester.tap(
          find.byKey(const Key('shell.rightDock.launch.preview')),
        );
        await _pumpFrames(tester);

        final previewElement = tester.element(
          find.byKey(const Key('preview.tab.root')),
        );
        final cubit = previewElement.read<PreviewCubit>();
        final tabId = previewElement.read<RightDockCubit>().state.activeTabId;
        expect(env.previewRegistry.containsTab(tabId), isTrue);

        // Disconnect Hub -> RightDockCubit.onReset disposes all preview cubits.
        env.conn.add(const ConnectionDisconnected());
        await _pumpFrames(tester);
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));

        expect(env.previewRegistry.containsTab(tabId), isFalse);
        expect(env.previewRegistry.activeCount, 0);
        expect(cubit.isClosed, isTrue);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'opening Preview without a bound workspace renders unconfigured prompt unchanged',
      (tester) async {
        final env = await _pumpConnectedShell(tester, projects: const []);

        env.layout.openInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);
        await tester.tap(
          find.byKey(const Key('shell.rightDock.launch.preview')),
        );
        await _pumpFrames(tester);

        expect(
          find.byKey(const Key('preview.unconfiguredView')),
          findsOneWidget,
        );
        expect(env.previewRegistry.activeCount, 1);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'remounting after dock collapse applies openPreviewTab URL and workspace updates without overwriting normal collapse/reopen URL',
      (tester) async {
        final env = await _pumpConnectedShell(
          tester,
          projects: const [
            ProjectView(
              id: 'proj-1',
              name: 'demo',
              kind: 'local',
              path: '/tmp/demo',
            ),
            ProjectView(
              id: 'proj-2',
              name: 'other',
              kind: 'local',
              path: '/tmp/other',
            ),
          ],
          previewState: const WorkspacePreviewStateView(
            workspaceRoot: '/tmp/demo',
            configPath: '/tmp/demo/.superagent/launch.json',
            hasConfig: true,
            autoVerify: true,
            servers: [
              PreviewServerStateView(
                name: 'web',
                command: 'npm run dev',
                cwd: '/tmp/demo',
                port: 5173,
                url: 'http://localhost:5173',
                status: 'running',
              ),
            ],
          ),
        );

        env.layout.openInspector(sizeClass: WindowSizeClass.expanded);
        env.layout.toggleRightInspectorWide();
        await _settleDockAnimation(tester);
        await tester.tap(
          find.byKey(const Key('shell.rightDock.launch.preview')),
        );
        await _pumpFrames(tester);

        final previewElement = tester.element(
          find.byKey(const Key('preview.tab.root')),
        );
        final cubit = previewElement.read<PreviewCubit>();
        final dock = previewElement.read<RightDockCubit>();
        final tabId = dock.state.activeTabId;

        cubit.navigateToUrl('http://localhost:5173/dashboard');
        await _pumpFrames(tester);
        expect(cubit.state.currentUrl, 'http://localhost:5173/dashboard');

        // Collapse the Right Dock so PreviewTab unmounts.
        env.layout.toggleRightInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);
        expect(find.byType(PreviewTab), findsNothing);

        // Update the collapsed Preview tab via openPreviewTab with a new URL.
        dock.openPreviewTab(
          rootPath: '/tmp/demo',
          projectName: 'demo',
          url: 'http://localhost:5173/settings',
        );
        await tester.pump();

        // Reopen Right Dock: remounted PreviewTab must apply the new URL.
        env.layout.openInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);
        expect(find.byType(PreviewTab), findsOneWidget);

        final remountedCubit = tester
            .element(find.byKey(const Key('preview.tab.root')))
            .read<PreviewCubit>();
        expect(identical(remountedCubit, cubit), isTrue);
        expect(
          remountedCubit.state.currentUrl,
          'http://localhost:5173/settings',
        );
        final urlEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('preview.toolbar.urlField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(urlEditable.controller.text, 'http://localhost:5173/settings');

        // Navigate manually, then collapse and reopen WITHOUT openPreviewTab:
        // must preserve the user's manual URL instead of re-applying /settings.
        remountedCubit.navigateToUrl('http://localhost:5173/profile');
        await _pumpFrames(tester);
        env.layout.toggleRightInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);
        expect(find.byType(PreviewTab), findsNothing);

        env.layout.openInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);
        expect(
          remountedCubit.state.currentUrl,
          'http://localhost:5173/profile',
        );
        final preservedUrlEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('preview.toolbar.urlField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(
          preservedUrlEditable.controller.text,
          'http://localhost:5173/profile',
        );

        // Collapse again and update workspace metadata while collapsed.
        env.layout.toggleRightInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);
        expect(find.byType(PreviewTab), findsNothing);

        dock.updateTab(tabId, rootPath: '/tmp/other', projectName: 'other');
        await tester.pump();

        env.layout.openInspector(sizeClass: WindowSizeClass.expanded);
        await _settleDockAnimation(tester);
        expect(remountedCubit.state.rootPath, '/tmp/other');
        expect(remountedCubit.state.projectName, 'other');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
