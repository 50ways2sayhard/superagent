import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/widgets/board_shortcut_isolation_scope.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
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
    FakeTransport? transport,
  }) async {
    tester.view.physicalSize = surfaceSize;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fake =
        transport ??
        FakeTransport(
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
        expect(env.dock.state.activeTab?.kind, RightPanelTabKind.terminal);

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

        // Press X without focusing a card -> must not select anything
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(board.state.selectedTicketIds, isEmpty);

        // Focus a Kanban card and press X -> selects that card and shows bulk bar
        final firstTicketId = board.state.tickets.first.id;
        final firstCard = tester.widget<FocusableInteractiveControl>(
          find.byKey(Key('shell.board.card.$firstTicketId')),
        );
        firstCard.focusNode!.requestFocus();
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(board.state.selectedTicketIds, {firstTicketId});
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
        expect(find.text('勾选 / 取消勾选已聚焦的看板工单卡片'), findsOneWidget);
      },
    );

    testWidgets(
      'QuickSearchOverlay and TerminalTab isolate board X, Ctrl+A, and Esc shortcuts for non-text focus',
      (tester) async {
        bool hasEditableTextAncestor(BuildContext? ctx) {
          if (ctx == null) return false;
          return ctx.widget is EditableText ||
              ctx.findAncestorWidgetOfExactType<EditableText>() != null;
        }

        final env = await pumpConnectedShell(tester);
        env.layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();

        final board = tester
            .element(find.byType(LobeShellView))
            .read<TicketBoardCubit>();

        // Pre-select one ticket on the production Work board by focusing a card
        // and pressing X, so both Ctrl+A (mutating selection) and Esc (clearing
        // selection) would visibly fire if isolation broke.
        final firstTicketId = board.state.tickets.first.id;
        tester
            .widget<FocusableInteractiveControl>(
              find.byKey(Key('shell.board.card.$firstTicketId')),
            )
            .focusNode!
            .requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        final initialSelection = Set<String>.from(
          board.state.selectedTicketIds,
        );
        expect(initialSelection, hasLength(1));

        // 1. Open the real QuickSearchOverlay, enter a query so the non-text
        // clear button renders, Tab focus off the EditableText onto a non-text
        // control inside QuickSearchOverlay (inTextInput == false,
        // isCurrentRoute == true), and verify X, Ctrl+A, and Esc do not mutate
        // board selection while the scrim is also isolated.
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

        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          'a',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.clear')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(
          hasEditableTextAncestor(FocusManager.instance.primaryFocus?.context),
          isFalse,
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

        // 2. Open a real TerminalTab in the expanded inline right dock and
        // focus a release-shaped (debugLabel == null, non-EditableText) control
        // inside TerminalTab so TerminalTab's own BoardShortcutIsolationScope
        // is the sole guard blocking X, Ctrl+A, and Esc.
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
          hasEditableTextAncestor(FocusManager.instance.primaryFocus?.context),
          isFalse,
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

    testWidgets(
      'ModalOverlayShell medium right inspector overlay isolates board X, Ctrl+A, and Esc shortcuts for non-text focus',
      (tester) async {
        bool hasEditableTextAncestor(BuildContext? ctx) {
          if (ctx == null) return false;
          return ctx.widget is EditableText ||
              ctx.findAncestorWidgetOfExactType<EditableText>() != null;
        }

        // Medium viewport mounts RightDockPane inside ModalOverlayShell
        // (_wrapFocusTrap) without QuickSearchOverlay or TerminalTab in tree.
        final env = await pumpConnectedShell(
          tester,
          surfaceSize: const Size(1000, 800),
        );
        env.layout.selectSection(NavSection.work);
        await tester.pumpAndSettle();

        final board = tester
            .element(find.byType(LobeShellView))
            .read<TicketBoardCubit>();

        final firstTicketId = board.state.tickets.first.id;
        tester
            .widget<FocusableInteractiveControl>(
              find.byKey(Key('shell.board.card.$firstTicketId')),
            )
            .focusNode!
            .requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        final initialSelection = Set<String>.from(
          board.state.selectedTicketIds,
        );
        expect(initialSelection, hasLength(1));

        // Open the right inspector overlay on the default Context tab.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.mediumInspectorScrim')),
          findsOneWidget,
        );
        expect(
          BoardShortcutIsolationScope.isIsolated(
            tester.element(find.byKey(const Key('shell.mediumInspectorScrim'))),
          ),
          isTrue,
        );

        final closeInspectorFinder = find.byKey(
          const Key('shell.closeRightInspectorButton'),
        );
        expect(closeInspectorFinder, findsOneWidget);
        final closeFocus = tester
            .widgetList<Focus>(
              find.descendant(
                of: closeInspectorFinder,
                matching: find.byType(Focus),
              ),
            )
            .firstWhere((f) => f.canRequestFocus && f.focusNode != null);
        closeFocus.focusNode!.requestFocus();
        await tester.pumpAndSettle();
        expect(
          hasEditableTextAncestor(FocusManager.instance.primaryFocus?.context),
          isFalse,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.mediumInspectorScrim')),
          findsNothing,
        );
        expect(board.state.selectedTicketIds, initialSelection);
      },
    );

    testWidgets(
      'QuickSearchOverlay loads archived tickets on demand and BoardStage deps view resolves archived prerequisites',
      (tester) async {
        final transport =
            FakeTransport(
                initialTickets: const [
                  TicketSummary(
                    id: 'T-ACTIVE-DEP',
                    shortName: 't-active-dep',
                    title: 'Follow-up task',
                    planId: 50,
                    phase: TicketPhase.working,
                    dependsOn: ['T-ARC-PREREQ'],
                  ),
                  TicketSummary(
                    id: 'T-ARC-PREREQ',
                    shortName: 't-arc-prereq',
                    title: 'Archived prereq',
                    planId: 50,
                    phase: TicketPhase.archived,
                  ),
                ],
              )
              ..currentPlans = const [
                PlanDetailView(
                  id: 50,
                  slug: 'dep-archive-plan',
                  title: 'Dep archive plan',
                  project: 'app',
                  status: PlanStatus.executing,
                ),
              ];
        final env = await pumpConnectedShell(tester, transport: transport);

        final board = tester
            .element(find.byType(LobeShellView))
            .read<TicketBoardCubit>();
        // Main session initial load excludes archived tickets.
        expect(board.archivedLoaded, isFalse);
        expect(board.state.summaryById('T-ARC-PREREQ'), isNull);

        // Open Quick Search (Ctrl+K) and search for archived ticket.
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
          'is:archived',
        );
        await tester.pumpAndSettle();

        expect(board.shouldIncludeArchived, isTrue);
        expect(board.archivedLoaded, isTrue);
        expect(
          find.byKey(const Key('shell.quickSearch.item.ticket.T-ARC-PREREQ')),
          findsOneWidget,
        );

        // A mid-search hub.changed push must NOT evict archived results while
        // Quick Search has an active non-command query.
        transport.emitHubChange('ticket', ticketId: 'T-ACTIVE-DEP');
        await tester.pumpAndSettle();
        expect(board.shouldIncludeArchived, isTrue);
        expect(board.archivedLoaded, isTrue);
        expect(
          find.byKey(const Key('shell.quickSearch.item.ticket.T-ARC-PREREQ')),
          findsOneWidget,
        );

        // Clearing the Quick Search query releases the archive-view owner.
        await tester.tap(find.byKey(const Key('shell.quickSearch.clear')));
        await tester.pumpAndSettle();
        expect(board.shouldIncludeArchived, isFalse);

        // Re-entering a query re-acquires the owner, and closing releases it.
        await tester.enterText(
          find.byKey(const Key('shell.quickSearch.input')),
          'is:archived',
        );
        await tester.pumpAndSettle();
        expect(board.shouldIncludeArchived, isTrue);

        // Close Quick Search, reset to unarchived board state, and enter Work -> deps view.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(board.shouldIncludeArchived, isFalse);
        await board.refresh(null, false);
        expect(board.archivedLoaded, isFalse);

        // Open PlanDetailPane Blueprint mode where ticket dependency topology lives.
        env.layout.openPlans();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.item.dep-archive-plan')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const Key('plans.detail.mode.blueprint')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(board.shouldIncludeArchived, isTrue);
        expect(board.archivedLoaded, isTrue);
        final waitText = find.text('等待: Archived prereq');
        await tester.ensureVisible(waitText);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(waitText, findsOneWidget);
      },
    );
  });
}
