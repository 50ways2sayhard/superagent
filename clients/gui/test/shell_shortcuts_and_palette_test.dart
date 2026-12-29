import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/widgets/board_shortcut_isolation_scope.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/lobe_shell_view.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';

import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

void main() {
  Future<
    ({
      FakeTransport fake,
      ConnectionBloc conn,
      ShellLayoutCubit layout,
      RightDockCubit dock,
    })
  >
  pumpConnectedShell(
    WidgetTester tester, {
    bool isAdmin = true,
    Size surfaceSize = const Size(1440, 900),
  }) async {
    tester.view.physicalSize = surfaceSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fake = FakeTransport(
      user: HubUser(login: isAdmin ? 'alice' : 'bob', admin: isAdmin),
      initialProjects: const [
        ProjectView(
          id: 'proj-1',
          name: 'demo',
          kind: 'local',
          path: '/tmp/demo',
        ),
      ],
    );
    final conn = ConnectionBloc(
      clientFactory: ({required baseUrl, required token}) => fake,
    );
    final layout = ShellLayoutCubit();
    final terminalRegistry = TerminalSessionRegistry(
      connection: conn,
      adapterFactory: FakeTerminalEmulatorAdapter.new,
    );
    final dock = RightDockCubit(
      connection: conn,
      onTabClosed: (tab) => terminalRegistry.disposeTabById(tab.id),
      onReset: (tabs) =>
          terminalRegistry.disposeAllByIds(tabs.map((t) => t.id)),
    );
    addTearDown(() {
      terminalRegistry.dispose();
      dock.close();
      layout.close();
      conn.close();
    });

    await tester.pumpWidget(
      SuperAgentGuiApp(
        connectionBloc: conn,
        layoutCubit: layout,
        rightDockCubit: dock,
        terminalSessionRegistry: terminalRegistry,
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

    return (fake: fake, conn: conn, layout: layout, dock: dock);
  }

  group('Shell shortcuts & executable command palette', () {
    testWidgets(
      'Cmd/Ctrl+/ toggles KeyboardShortcutsDialog with 1-5 nav copy and palette > commands execute',
      (tester) async {
        final env = await pumpConnectedShell(tester);

        // Ctrl+/ opens shortcuts dialog
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.slash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.shortcutsDialog')), findsOneWidget);
        expect(find.textContaining('1–5'), findsOneWidget);

        // Ctrl+/ closes shortcuts dialog
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.slash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.shortcutsDialog')), findsNothing);

        // Ctrl+K opens palette, typing > lists commands and Enter executes toggle_right_dock
        expect(env.layout.state.rightInspectorOpen, isFalse);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );

        // Shell shortcuts must be ignored while QuickSearchOverlay is open
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(env.layout.state.rightInspectorOpen, isFalse);
        expect(env.layout.state.section, NavSection.workbench);
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          '> 右侧',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const Key('shell.quickSearch.item.command.toggle_right_dock'),
          ),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );
        expect(env.layout.state.rightInspectorOpen, isTrue);
      },
    );

    testWidgets(
      'palette focus_composer focuses composer and open_settings keeps settings open when already in settings',
      (tester) async {
        final env = await pumpConnectedShell(tester);

        // Navigate to Settings first
        env.layout.openSettings();
        await tester.pumpAndSettle();
        expect(env.layout.state.section.isSettings, isTrue);

        // Open palette and run open_settings -> stays in Settings
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          '> 设置',
        );
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(env.layout.state.section.isSettings, isTrue);

        // Open palette and run focus_composer -> switches to workbench and focuses composer
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          '> 聚焦主会话',
        );
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(env.layout.state.section, NavSection.workbench);
        final composerEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.composerField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(composerEditable.focusNode.hasFocus, isTrue);
      },
    );

    testWidgets(
      'non-admin cannot create terminal via Ctrl+J or palette, and 4-tab cap blocks 5th terminal with toast',
      (tester) async {
        final nonAdminEnv = await pumpConnectedShell(tester, isAdmin: false);

        // Ctrl+J does not open dock or add a terminal tab
        final initialTabs = nonAdminEnv.dock.state.tabs.length;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(nonAdminEnv.layout.state.rightInspectorOpen, isFalse);
        expect(nonAdminEnv.dock.state.tabs.length, initialTabs);
        expect(find.textContaining('仅管理员'), findsOneWidget);

        // Palette omits new_terminal_tab for non-admin
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          '> 终端',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const Key('shell.quickSearch.item.command.new_terminal_tab'),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      '4-tab terminal cap prevents 5th terminal tab via Ctrl+J and palette',
      (tester) async {
        final env = await pumpConnectedShell(tester, isAdmin: true);

        // Fill all 4 terminal tabs
        for (var i = 0; i < RightDockState.maxTerminalTabs; i++) {
          final tab = env.dock.openTerminalTab();
          expect(tab, isNotNull);
        }
        await tester.pumpAndSettle();
        expect(env.dock.state.canAddTerminalTab, isFalse);

        // Switch dock tab to files so Ctrl+J is not swallowed by terminal focus
        env.dock.selectTab(env.dock.state.tabs.first.id);
        await tester.pumpAndSettle();

        final tabsBefore = env.dock.state.tabs.length;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(env.dock.state.tabs.length, tabsBefore);
        expect(find.textContaining('上限'), findsOneWidget);

        // Palette omits new_terminal_tab when capped
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          '> 终端',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const Key('shell.quickSearch.item.command.new_terminal_tab'),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'KeyboardShortcutsDialog fits narrow viewports without overflow',
      (tester) async {
        await pumpConnectedShell(tester, surfaceSize: const Size(390, 600));

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.slash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.shortcutsDialog')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Cmd/Ctrl+Alt+B toggles dock, Cmd/Ctrl+J opens terminal, Cmd/Ctrl+L focuses composer, and terminal guards single-modifier Ctrl',
      (tester) async {
        final env = await pumpConnectedShell(tester);

        // Switch away to Work section first
        env.layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();
        expect(env.layout.state.section, NavSection.work);

        // Ctrl+L switches to workbench and focuses main composer
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(env.layout.state.section, NavSection.workbench);
        final composerEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.composerField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(composerEditable.focusNode.hasFocus, isTrue);

        // Ctrl+Alt+B toggles right dock open then closed
        expect(env.layout.state.rightInspectorOpen, isFalse);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(env.layout.state.rightInspectorOpen, isTrue);

        // Ctrl+J opens a new terminal tab in the right dock
        final beforeTabs = env.dock.state.tabs.length;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(env.dock.state.tabs.length, beforeTabs + 1);
        expect(env.dock.state.activeTab.kind, RightPanelTabKind.terminal);

        // Now terminal tab is active in open right dock: single-modifier Ctrl+/ and Ctrl+J must be ignored!
        final tabCountWhenTerminalActive = env.dock.state.tabs.length;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.slash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.shortcutsDialog')), findsNothing);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(env.dock.state.tabs.length, tabCountWhenTerminalActive);

        // But Ctrl+Shift+/ still works when terminal is active!
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.slash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.shortcutsDialog')), findsOneWidget);
      },
    );

    testWidgets(
      'production LobeShellView/CenterStagePane wires selectedTicketIds into BoardStage so checkboxes, X, and bulk bar work end-to-end',
      (tester) async {
        final env = await pumpConnectedShell(tester);
        env.layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();

        final board = tester
            .element(find.byType(LobeShellView))
            .read<TicketBoardCubit>();

        // Press X in production Work stage -> selects first visible ticket and shows bulk bar
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(board.state.selectedTicketIds, isNotEmpty);
        expect(
          find.byKey(const Key('shell.board.bulkActionBar')),
          findsOneWidget,
        );
        expect(find.text('已选 1 项'), findsOneWidget);

        // Press Esc -> clears selection and hides bulk bar
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(board.state.selectedTicketIds, isEmpty);
        expect(
          find.byKey(const Key('shell.board.bulkActionBar')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'non-admin KeyboardShortcutsDialog omits unavailable terminal shortcut',
      (tester) async {
        await pumpConnectedShell(tester, isAdmin: false);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.slash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.shortcutsDialog')), findsOneWidget);
        expect(find.text('新建终端标签'), findsNothing);
      },
    );

    testWidgets(
      'production overlays and TerminalTab isolate board X, Ctrl+A, and Esc shortcuts',
      (tester) async {
        final env = await pumpConnectedShell(tester);
        env.layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();

        final board = tester
            .element(find.byType(LobeShellView))
            .read<TicketBoardCubit>();

        // Pre-select one ticket on the production Work board so both X/Ctrl+A
        // (mutating selection) and Esc (clearing selection) would visibly fire
        // if isolation broke.
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        final initialSelection = Set<String>.from(
          board.state.selectedTicketIds,
        );
        expect(initialSelection, hasLength(1));

        // 1. Open the real QuickSearchOverlay and verify both its scrim and
        // overlay are isolated from board X, Ctrl+A, and Esc.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );
        expect(
          BoardShortcutIsolationScope.isIsolated(
            tester.element(find.byKey(const Key('shell.quickSearch.scrim'))),
          ),
          isTrue,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );
        expect(board.state.selectedTicketIds, initialSelection);

        // 2. Open the real KeyboardShortcutsDialog (no EditableText inside)
        // and verify X, Ctrl+A, and Esc do not reach the board.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.slash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.shortcutsDialog')), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.shortcutsDialog')), findsNothing);
        expect(board.state.selectedTicketIds, initialSelection);

        // 3. Open a real TerminalTab in the right dock and focus a
        // release-shaped (debugLabel == null, non-EditableText) control inside
        // TerminalTab.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyJ);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        final clearBtnFinder = find.byKey(
          const Key('shell.terminal.clearButton'),
        );
        expect(clearBtnFinder, findsOneWidget);
        final clearFocus = tester.widget<Focus>(
          find
              .descendant(of: clearBtnFinder, matching: find.byType(Focus))
              .first,
        );
        clearFocus.focusNode!.requestFocus();
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, isNull);
        expect(
          BoardShortcutIsolationScope.isIsolated(
            FocusManager.instance.primaryFocus?.context,
          ),
          isTrue,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(board.state.selectedTicketIds, initialSelection);
      },
    );
  });
}
