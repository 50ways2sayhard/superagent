import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';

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
  pumpConnectedShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fake = FakeTransport(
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
      'Cmd/Ctrl+/ toggles KeyboardShortcutsDialog and palette > commands execute',
      (tester) async {
        final env = await pumpConnectedShell(tester);

        // Ctrl+/ opens shortcuts dialog
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.slash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.shortcutsDialog')), findsOneWidget);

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
  });
}
