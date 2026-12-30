import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/local_hub/local_hub_supervisor.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/ui_preferences_storage.dart';
import 'package:superagent_gui/core/theme/app_material_theme.dart';
import 'package:superagent_gui/core/widgets/person_source_avatar.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/lobe_shell_view.dart';

import 'support/fake_transport.dart';

class _SpyUiPreferencesStorage implements UiPreferencesStorage {
  final List<double> savedLeftWidths = [];
  final List<double> savedRightWidths = [];
  final List<String> savedThemes = [];

  double? _leftWidth;
  double? _rightWidth;
  String? _theme;
  bool? _leftOpen;
  bool? _rightOpen;
  String? _lastUserId;
  bool? _minimap;
  String? _boardViewMode;
  bool? _boardShowTokens;
  bool? _quietMode;
  String? _monoFontFamily;
  double? _monoFontSize;
  bool? _osNotificationsEnabled;
  bool? _dockBadgeEnabled;

  @override
  String? loadThemePreference() => _theme;

  @override
  Future<void> saveThemePreference(String mode) async {
    _theme = mode;
    savedThemes.add(mode);
  }

  @override
  bool? loadLeftSidebarOpen({String? userId}) => _leftOpen;

  @override
  Future<void> saveLeftSidebarOpen(bool open, {String? userId}) async {
    _leftOpen = open;
  }

  @override
  String? loadLastUserId() => _lastUserId;

  @override
  Future<void> saveLastUserId(String? userId) async {
    _lastUserId = userId;
  }

  @override
  double? loadLeftSidebarWidth() => _leftWidth;

  @override
  Future<void> saveLeftSidebarWidth(double width) async {
    _leftWidth = width;
    savedLeftWidths.add(width);
  }

  @override
  bool? loadRightInspectorOpen() => _rightOpen;

  @override
  Future<void> saveRightInspectorOpen(bool open) async {
    _rightOpen = open;
  }

  @override
  double? loadRightInspectorWidth() => _rightWidth;

  @override
  Future<void> saveRightInspectorWidth(double width) async {
    _rightWidth = width;
    savedRightWidths.add(width);
  }

  @override
  bool? loadConversationMinimapEnabled() => _minimap;

  @override
  Future<void> saveConversationMinimapEnabled(bool enabled) async {
    _minimap = enabled;
  }

  @override
  String? loadBoardViewMode() => _boardViewMode;

  @override
  Future<void> saveBoardViewMode(String mode) async {
    _boardViewMode = mode;
  }

  @override
  bool? loadBoardShowTokens() => _boardShowTokens;

  @override
  Future<void> saveBoardShowTokens(bool show) async {
    _boardShowTokens = show;
  }

  @override
  bool? loadMainSessionQuietMode() => _quietMode;

  @override
  Future<void> saveMainSessionQuietMode(bool enabled) async {
    _quietMode = enabled;
  }

  @override
  String? loadMonoFontFamily() => _monoFontFamily;

  @override
  Future<void> saveMonoFontFamily(String? family) async {
    _monoFontFamily = family;
  }

  @override
  double? loadMonoFontSize() => _monoFontSize;

  @override
  Future<void> saveMonoFontSize(double size) async {
    _monoFontSize = size;
  }

  @override
  bool? loadOsNotificationsEnabled() => _osNotificationsEnabled;

  @override
  Future<void> saveOsNotificationsEnabled(bool enabled) async {
    _osNotificationsEnabled = enabled;
  }

  @override
  bool? loadDockBadgeEnabled() => _dockBadgeEnabled;

  @override
  Future<void> saveDockBadgeEnabled(bool enabled) async {
    _dockBadgeEnabled = enabled;
  }
}

class _StubLocalHubSupervisor implements LocalHubSupervisor {
  @override
  bool get isSupported => true;

  LocalHubInspection inspection;
  LocalHubActionResult initResult = const LocalHubActionResult(
    ok: true,
    hubUrl: 'http://127.0.0.1:8787',
    port: 8787,
    dataDir: '/tmp/.superagent',
    logFile: '/tmp/.superagent/hub.log',
  );
  final LocalHubActionResult ensureResult = const LocalHubActionResult(
    ok: true,
    hubUrl: 'http://127.0.0.1:8787',
    port: 8787,
    pid: 4242,
    ownership: LocalHubOwnership.managedByClient,
    dataDir: '/tmp/.superagent',
    logFile: '/tmp/.superagent/hub.log',
  );
  final ConnectionConfig credentials = const ConnectionConfig(
    hubUrl: 'http://127.0.0.1:8787',
    token: 'local-token',
  );

  _StubLocalHubSupervisor({required this.inspection});

  @override
  Future<LocalHubInspection> inspect({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => inspection;

  @override
  Future<LocalHubActionResult> initialize({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => initResult;

  @override
  Future<LocalHubActionResult> ensureRunning({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => ensureResult;

  @override
  Future<LocalHubActionResult> restart({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async => ensureResult;

  @override
  Future<LocalHubActionResult> stop({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async => initResult;

  @override
  Future<ConnectionConfig?> readLocalCredentials({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async => credentials;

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

IntegrationView _pluginIntegration({
  required String id,
  required String sourceName,
  required String label,
  String? accentColor,
}) {
  return IntegrationView(
    id: id,
    kind: 'plugin',
    name: label,
    status: IntegrationRuntimeStatusView(
      pluginMeta: PluginRuntimeMetaView(
        name: id,
        sourceName: sourceName,
        humanChannel: true,
        display: PluginDisplayMetaView(label: label, accentColor: accentColor),
      ),
    ),
  );
}

Future<void> _connectAndSettle(
  WidgetTester tester,
  ConnectionBloc conn, {
  String hubUrl = 'http://127.0.0.1:7788',
  String token = 'alice-token',
}) async {
  conn.add(ConnectionRequested(hubUrl: hubUrl, token: token));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  group('buildAppMaterialTheme caching', () {
    test('returns identical ThemeData for repeated calls and distinct instances for light vs dark', () {
      final light1 = buildAppMaterialTheme(systemCjkLightDesktopTheme);
      final light2 = buildAppMaterialTheme(systemCjkLightDesktopTheme);
      final dark1 = buildAppMaterialTheme(systemCjkDarkDesktopTheme);
      final dark2 = buildAppMaterialTheme(systemCjkDarkDesktopTheme);

      expect(identical(light1, light2), isTrue);
      expect(identical(dark1, dark2), isTrue);
      expect(identical(light1, dark1), isFalse);
      expect(light1.brightness, Brightness.light);
      expect(dark1.brightness, Brightness.dark);

      final customTheme = buildSystemCjkTheme(dark: false, touch: true);
      final custom1 = buildAppMaterialTheme(customTheme);
      final custom2 = buildAppMaterialTheme(customTheme);
      expect(identical(custom1, custom2), isTrue);
      expect(identical(custom1, light1), isFalse);
    });
  });

  group('ShellLayoutCubit width delta guard and deferred persistence', () {
    test('setRightInspectorWidth ignores deltas < 0.5px when rightInspectorWide is false, matching setLeftSidebarWidth', () {
      final storage = _SpyUiPreferencesStorage();
      final cubit = ShellLayoutCubit(storage: storage);
      addTearDown(() => cubit.close());

      final initialLeft = cubit.state.leftSidebarWidth;
      final initialRight = cubit.state.rightInspectorWidth;
      expect(cubit.state.rightInspectorWide, isFalse);

      // Sub-0.5px deltas are ignored for both left and right panes.
      cubit.setLeftSidebarWidth(initialLeft + 0.49);
      cubit.setRightInspectorWidth(initialRight + 0.49);
      expect(cubit.state.leftSidebarWidth, initialLeft);
      expect(cubit.state.rightInspectorWidth, initialRight);
      expect(storage.savedLeftWidths, isEmpty);
      expect(storage.savedRightWidths, isEmpty);

      // >= 0.5px deltas update and persist by default (backward compatible).
      cubit.setLeftSidebarWidth(initialLeft + 10);
      cubit.setRightInspectorWidth(initialRight + 10);
      expect(cubit.state.leftSidebarWidth, initialLeft + 10);
      expect(cubit.state.rightInspectorWidth, initialRight + 10);
      expect(storage.savedLeftWidths, [initialLeft + 10]);
      expect(storage.savedRightWidths, [initialRight + 10]);

      // When rightInspectorWide is true, calling setRightInspectorWidth with
      // the same width still exits wide mode.
      cubit.setRightInspectorWide(true);
      expect(cubit.state.rightInspectorWide, isTrue);
      cubit.setRightInspectorWidth(initialRight + 10, persist: false);
      expect(cubit.state.rightInspectorWide, isFalse);
      expect(storage.savedRightWidths, hasLength(1));
    });

    test('persist: false updates in-memory width without writing storage until persist*Width is called', () {
      final storage = _SpyUiPreferencesStorage();
      final cubit = ShellLayoutCubit(storage: storage);
      addTearDown(() => cubit.close());

      final baseLeft = cubit.state.leftSidebarWidth;
      final baseRight = cubit.state.rightInspectorWidth;

      for (var i = 1; i <= 10; i++) {
        cubit.setLeftSidebarWidth(baseLeft + i * 2, persist: false);
        cubit.setRightInspectorWidth(baseRight + i * 2, persist: false);
      }

      expect(cubit.state.leftSidebarWidth, baseLeft + 20);
      expect(cubit.state.rightInspectorWidth, baseRight + 20);
      expect(storage.savedLeftWidths, isEmpty);
      expect(storage.savedRightWidths, isEmpty);

      cubit.persistLeftSidebarWidth();
      cubit.persistRightInspectorWidth();

      expect(storage.savedLeftWidths, [baseLeft + 20]);
      expect(storage.savedRightWidths, [baseRight + 20]);
    });
  });

  group('Root builders, resize drag persistence, and theme/route updates', () {
    testWidgets(
      'dragging left and right resize handles triggers zero MaterialApp rebuilds and persists once on drag end or cancel',
      (tester) async {
        final fake = FakeTransport();
        final storage = _SpyUiPreferencesStorage();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        layoutCubit.openInspector(sizeClass: WindowSizeClass.expanded);

        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;

        var materialAppRebuilds = 0;
        addTearDown(() {
          debugOnRebuildDirtyWidget = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          conn.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: conn, layoutCubit: layoutCubit),
        );
        await _connectAndSettle(tester, conn);

        expect(find.byKey(const Key('shell.leftResizeHandle')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rightResizeHandle')),
          findsOneWidget,
        );

        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          if (e.widget is MaterialApp) materialAppRebuilds++;
        };

        // 1. Left resize handle drag -> drag end persists once.
        final leftCenter = tester.getCenter(
          find.byKey(const Key('shell.leftResizeHandle')),
        );
        final leftDrag = await tester.startGesture(leftCenter);
        for (var i = 0; i < 10; i++) {
          await leftDrag.moveBy(const Offset(4, 0));
          await tester.pump();
        }
        expect(
          storage.savedLeftWidths,
          isEmpty,
          reason: 'No disk writes during active left drag',
        );
        await leftDrag.up();
        await tester.pump();
        expect(storage.savedLeftWidths, hasLength(1));
        expect(
          storage.savedLeftWidths.single,
          layoutCubit.state.leftSidebarWidth,
        );

        // 2. Left resize handle mid-drag cancel -> persists once.
        final leftWidthBeforeCancel = layoutCubit.state.leftSidebarWidth;
        final leftCenter2 = tester.getCenter(
          find.byKey(const Key('shell.leftResizeHandle')),
        );
        final leftCancelDrag = await tester.startGesture(leftCenter2);
        for (var i = 0; i < 8; i++) {
          await leftCancelDrag.moveBy(const Offset(-4, 0));
          await tester.pump();
        }
        expect(
          layoutCubit.state.leftSidebarWidth,
          lessThan(leftWidthBeforeCancel),
        );
        expect(storage.savedLeftWidths, hasLength(1));
        await leftCancelDrag.cancel();
        await tester.pump();
        expect(storage.savedLeftWidths, hasLength(2));
        expect(
          storage.savedLeftWidths.last,
          layoutCubit.state.leftSidebarWidth,
        );

        // 3. Right resize handle drag -> drag end persists once.
        final rightCenter = tester.getCenter(
          find.byKey(const Key('shell.rightResizeHandle')),
        );
        final rightDrag = await tester.startGesture(rightCenter);
        for (var i = 0; i < 10; i++) {
          await rightDrag.moveBy(const Offset(-4, 0));
          await tester.pump();
        }
        expect(
          storage.savedRightWidths,
          isEmpty,
          reason: 'No disk writes during active right drag',
        );
        await rightDrag.up();
        await tester.pump();
        expect(storage.savedRightWidths, hasLength(1));
        expect(
          storage.savedRightWidths.single,
          layoutCubit.state.rightInspectorWidth,
        );

        // 4. Right resize handle mid-drag cancel -> persists once.
        final rightWidthBeforeCancel = layoutCubit.state.rightInspectorWidth;
        final rightCenter2 = tester.getCenter(
          find.byKey(const Key('shell.rightResizeHandle')),
        );
        final rightCancelDrag = await tester.startGesture(rightCenter2);
        for (var i = 0; i < 8; i++) {
          await rightCancelDrag.moveBy(const Offset(4, 0));
          await tester.pump();
        }
        expect(
          layoutCubit.state.rightInspectorWidth,
          lessThan(rightWidthBeforeCancel),
        );
        expect(storage.savedRightWidths, hasLength(1));
        await rightCancelDrag.cancel();
        await tester.pump();
        expect(storage.savedRightWidths, hasLength(2));
        expect(
          storage.savedRightWidths.last,
          layoutCubit.state.rightInspectorWidth,
        );

        expect(materialAppRebuilds, 0);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
      },
    );

    testWidgets(
      'keyboard resize steps, popover menu steps, and width reset persist immediately while plain tap does not write',
      (tester) async {
        final fake = FakeTransport();
        final storage = _SpyUiPreferencesStorage();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);

        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          conn.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: conn, layoutCubit: layoutCubit),
        );
        await _connectAndSettle(tester, conn);

        // Plain tap opens popover menu without writing width to storage.
        await tester.tap(find.byKey(const Key('shell.leftResizeHandle')));
        await tester.pumpAndSettle();
        expect(storage.savedLeftWidths, isEmpty);

        // Menu step (onStepWidth) persists immediately.
        await tester.tap(find.byKey(const Key('shell.leftResizeHandle.wider')));
        await tester.pumpAndSettle();
        expect(storage.savedLeftWidths, hasLength(1));
        final afterMenuWider = layoutCubit.state.leftSidebarWidth;
        expect(storage.savedLeftWidths.last, afterMenuWider);

        // Menu reset (onResetWidth) persists immediately.
        await tester.tap(find.byKey(const Key('shell.leftResizeHandle')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.leftResizeHandle.reset')));
        await tester.pumpAndSettle();
        expect(storage.savedLeftWidths, hasLength(2));
        expect(
          storage.savedLeftWidths.last,
          ShellLayoutState.defaultLeftSidebarWidth,
        );

        // Focus the resize handle and press ArrowRight -> keyboard step persists immediately.
        final handleFocus = tester.widget<FocusableActionDetector>(
          find.descendant(
            of: find.byKey(const Key('shell.leftResizeHandle')),
            matching: find.byType(FocusableActionDetector),
          ),
        );
        handleFocus.focusNode!.requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(storage.savedLeftWidths, hasLength(3));
        expect(
          storage.savedLeftWidths.last,
          ShellLayoutState.defaultLeftSidebarWidth + 24.0,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
      },
    );

    testWidgets(
      'unchanged GovernanceBloc plugins do not rebuild SourceDisplayScope and connected health/WS/sync updates do not rebuild MaterialApp.home',
      (tester) async {
        final fake = FakeTransport();
        fake.currentIntegrations = [
          _pluginIntegration(
            id: 'int-1',
            sourceName: 'lark',
            label: '飞书机器人',
            accentColor: '#3370FF',
          ),
        ];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: conn);
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;

        var sourceScopeRebuilds = 0;
        var homeShellRebuilds = 0;
        var materialAppRebuilds = 0;
        addTearDown(() {
          debugOnRebuildDirtyWidget = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          govBloc.close();
          conn.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn,
            governanceBloc: govBloc,
            layoutCubit: layoutCubit,
          ),
        );
        await _connectAndSettle(tester, conn);
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byType(LobeShellView), findsOneWidget);
        expect(find.byType(SourceDisplayScope), findsOneWidget);

        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          if (e.widget is MaterialApp) materialAppRebuilds++;
          if (e.widget is SourceDisplayScope) sourceScopeRebuilds++;
          if (e.widget is LobeShellView) homeShellRebuilds++;
        };

        // 1. Emit unrelated GovernanceState updates (same plugin metadata, reloaded integrations/skills).
        govBloc.add(const GovernanceIntegrationsReloadRequested());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        govBloc.add(const GovernanceSkillsReloadRequested());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          sourceScopeRebuilds,
          0,
          reason: 'Unchanged plugin display metadata must not rebuild SourceDisplayScope',
        );

        // 2. Emit connected health-check ticks, WebSocket state changes, and syncGeneration bumps.
        for (var i = 0; i < 3; i++) {
          conn.add(const ConnectionHealthCheckTicked());
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 20));
        }
        conn.add(
          const ConnectionWebSocketStateChanged(
            WebSocketConnectionState.degraded,
          ),
        );
        await tester.pump();
        conn.add(
          const ConnectionWebSocketStateChanged(
            WebSocketConnectionState.connected,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        conn.add(const ConnectionRefreshed());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          homeShellRebuilds,
          0,
          reason: 'Connected health ticks, WS transitions, and syncGeneration bumps must not rebuild MaterialApp.home',
        );
        expect(materialAppRebuilds, 0);

        // 3. Changing plugin display metadata DOES rebuild SourceDisplayScope.
        fake.currentIntegrations = [
          _pluginIntegration(
            id: 'int-1',
            sourceName: 'lark',
            label: '飞书协作',
            accentColor: '#00AA88',
          ),
        ];
        govBloc.add(const GovernanceIntegrationsReloadRequested());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(sourceScopeRebuilds, 1);
        final scope = tester.widget<SourceDisplayScope>(
          find.byType(SourceDisplayScope),
        );
        expect(scope.resolve('lark')?.label, '飞书协作');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
      },
    );

    testWidgets(
      'theme overrides, platform brightness changes, hub switching, and local hub bootstrap transitions update UI accurately',
      (tester) async {
        final fake = FakeTransport();
        final supervisor = _StubLocalHubSupervisor(
          inspection: const LocalHubInspection(
            supported: true,
            initialized: false,
            running: false,
            port: 8787,
            hubUrl: 'http://127.0.0.1:8787',
            dataDir: '/tmp/.superagent-test',
            logFile: '/tmp/.superagent-test/hub.log',
          ),
        );
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          localHubSupervisor: supervisor,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        tester.platformDispatcher.platformBrightnessTestValue =
            Brightness.light;
        addTearDown(() {
          tester.platformDispatcher.clearPlatformBrightnessTestValue();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          conn.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: conn, layoutCubit: layoutCubit),
        );
        await tester.pump();

        // 1. Platform brightness changes update MaterialApp and FTheme when darkModeOverride is null.
        expect(
          tester
              .widget<MaterialApp>(find.byType(MaterialApp))
              .theme
              ?.brightness,
          Brightness.light,
        );
        tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
        await tester.pump();
        expect(
          tester
              .widget<MaterialApp>(find.byType(MaterialApp))
              .theme
              ?.brightness,
          Brightness.dark,
        );

        // 2. Explicit darkModeOverride overrides platform brightness.
        layoutCubit.setThemeOverride(false);
        await tester.pump();
        expect(
          tester
              .widget<MaterialApp>(find.byType(MaterialApp))
              .theme
              ?.brightness,
          Brightness.light,
        );
        layoutCubit.setThemeOverride(true);
        await tester.pump();
        expect(
          tester
              .widget<MaterialApp>(find.byType(MaterialApp))
              .theme
              ?.brightness,
          Brightness.dark,
        );

        // 3. Local hub bootstrap transitions: checking -> needsInit -> failed -> connected.
        conn.add(const LocalHubConnectRequested());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('connect.localBootstrap')), findsOneWidget);
        expect(
          find.byKey(const Key('connect.localInitButton')),
          findsOneWidget,
        );

        supervisor.initResult = const LocalHubActionResult(
          ok: false,
          hubUrl: 'http://127.0.0.1:8787',
          port: 8787,
          errorMessage: 'port already in use',
          failureKind: LocalHubFailureKind.portConflict,
          dataDir: '/tmp/.superagent-test',
          logFile: '/tmp/.superagent-test/hub.log',
          logTail: 'EADDRINUSE 8787',
        );
        conn.add(const LocalHubInitializeAndStartRequested());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.byKey(const Key('connect.localErrorBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('connect.localPortOverrideField')),
          findsOneWidget,
        );

        // Connect cleanly to shell.
        supervisor.inspection = const LocalHubInspection(
          supported: true,
          initialized: true,
          running: true,
          port: 8787,
          hubUrl: 'http://127.0.0.1:8787',
          dataDir: '/tmp/.superagent-test',
          logFile: '/tmp/.superagent-test/hub.log',
        );
        conn.add(const LocalHubConnectRequested());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byType(LobeShellView), findsOneWidget);

        // 4. Hub switching transitions away from shell and back on cancel.
        conn.add(const ConnectionSwitchRequested());
        await tester.pump();
        expect(find.byType(LobeShellView), findsNothing);
        conn.add(const ConnectionSwitchCancelled());
        await tester.pump();
        expect(find.byType(LobeShellView), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
      },
    );

    testWidgets(
      'benchmark: 60-frame drag and 10 health-check ticks produce zero root rebuilds and one storage write per drag',
      (tester) async {
        final fake = FakeTransport();
        final storage = _SpyUiPreferencesStorage();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        layoutCubit.openInspector(sizeClass: WindowSizeClass.expanded);

        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;

        var materialAppRebuilds = 0;
        var homeShellRebuilds = 0;
        var sourceScopeRebuilds = 0;
        addTearDown(() {
          debugOnRebuildDirtyWidget = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          conn.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: conn, layoutCubit: layoutCubit),
        );
        await _connectAndSettle(tester, conn);

        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          if (e.widget is MaterialApp) materialAppRebuilds++;
          if (e.widget is LobeShellView) homeShellRebuilds++;
          if (e.widget is SourceDisplayScope) sourceScopeRebuilds++;
        };

        // Simulated 60-frame left sidebar drag.
        final leftDrag = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('shell.leftResizeHandle'))),
        );
        for (var frame = 0; frame < 60; frame++) {
          await leftDrag.moveBy(const Offset(1.5, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(storage.savedLeftWidths, isEmpty);
        await leftDrag.up();
        await tester.pump();

        // Simulated 60-frame right dock drag.
        final rightDrag = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('shell.rightResizeHandle'))),
        );
        for (var frame = 0; frame < 60; frame++) {
          await rightDrag.moveBy(const Offset(-1.5, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(storage.savedRightWidths, isEmpty);
        await rightDrag.up();
        await tester.pump();

        // Simulated 10 connected health-check ticks.
        for (var tick = 0; tick < 10; tick++) {
          conn.add(const ConnectionHealthCheckTicked());
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 16));
        }

        expect(materialAppRebuilds, 0);
        expect(homeShellRebuilds, 0);
        expect(sourceScopeRebuilds, 0);
        expect(storage.savedLeftWidths, hasLength(1));
        expect(storage.savedRightWidths, hasLength(1));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 250));
      },
    );
  });
}
