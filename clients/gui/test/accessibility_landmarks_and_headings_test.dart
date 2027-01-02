import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/guarded_authoring_dialog.dart';
import 'package:superagent_gui/core/widgets/semantic_heading.dart';
import 'package:superagent_gui/core/widgets/stage_scaffold.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/shared/governance_editor_dialog.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/dialogs/keyboard_shortcuts_dialog.dart';
import 'package:superagent_gui/features/shell/ui/lobe_shell_view.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';

import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

Widget _wrapWithTheme(Widget child) {
  return MaterialApp(
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(body: child),
    ),
  );
}

List<SemanticsNode> _collectSemanticsNodes(
  WidgetTester tester,
  bool Function(SemanticsNode node) predicate,
) {
  final root =
      tester.binding.renderViews.first.owner?.semanticsOwner?.rootSemanticsNode;
  final matches = <SemanticsNode>[];
  if (root == null) return matches;
  void visit(SemanticsNode node) {
    if (predicate(node)) {
      matches.add(node);
    }
    node.visitChildren((child) {
      visit(child);
      return true;
    });
  }

  visit(root);
  return matches;
}

Future<
  ({
    ConnectionBloc connectionBloc,
    ShellLayoutCubit layoutCubit,
    RightDockCubit rightDockCubit,
    TerminalSessionRegistry terminalRegistry,
  })
>
_pumpConnectedShell(
  WidgetTester tester, {
  Size viewport = const Size(1280, 800),
}) async {
  final fake = FakeTransport();
  final bloc = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => fake,
  );
  final layout = ShellLayoutCubit();
  late RightDockCubit dock;
  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    bloc.close();
    layout.close();
    dock.close();
  });
  final terminalRegistry = TerminalSessionRegistry(
    connection: bloc,
    adapterFactory: FakeTerminalEmulatorAdapter.new,
  );
  addTearDown(terminalRegistry.dispose);
  dock = RightDockCubit(
    connection: bloc,
    onTabClosed: (tab) => terminalRegistry.disposeTabById(tab.id),
    onReset: (tabs) => terminalRegistry.disposeAllByIds(tabs.map((t) => t.id)),
  );

  await tester.pumpWidget(
    SuperAgentGuiApp(
      connectionBloc: bloc,
      layoutCubit: layout,
      rightDockCubit: dock,
      terminalSessionRegistry: terminalRegistry,
    ),
  );
  await tester.pumpAndSettle();

  bloc.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:7788',
      token: 'alice-token',
    ),
  );
  await tester.pumpAndSettle();

  return (
    connectionBloc: bloc,
    layoutCubit: layout,
    rightDockCubit: dock,
    terminalRegistry: terminalRegistry,
  );
}

void main() {
  group('Shell landmarks (WCAG 1.3.1 / 2.4.1)', () {
    testWidgets(
      'desktop shell exposes main, header region, primary navigation, and complementary landmarks',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          final app = await _pumpConnectedShell(
            tester,
            viewport: const Size(1280, 800),
          );
          app.layoutCubit.openInspector();
          await tester.pumpAndSettle();

          final mainNodes = _collectSemanticsNodes(
            tester,
            (n) => n.role == SemanticsRole.main,
          );
          expect(mainNodes, isNotEmpty);
          expect(mainNodes.any((n) => n.label.contains('主内容区')), isTrue);

          final headerRegionNodes = _collectSemanticsNodes(
            tester,
            (n) => n.role == SemanticsRole.region && n.label.contains('顶部栏'),
          );
          expect(headerRegionNodes, isNotEmpty);

          final navNodes = _collectSemanticsNodes(
            tester,
            (n) => n.role == SemanticsRole.navigation,
          );
          expect(navNodes.any((n) => n.label.contains('主导航')), isTrue);

          final complementaryNodes = _collectSemanticsNodes(
            tester,
            (n) => n.role == SemanticsRole.complementary,
          );
          expect(complementaryNodes, isNotEmpty);
          expect(
            complementaryNodes.any((n) => n.label.contains('右侧工具面板')),
            isTrue,
          );
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'compact shell exposes bottom navigation landmark distinct from primary and settings navigation',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          final app = await _pumpConnectedShell(
            tester,
            viewport: const Size(390, 844),
          );

          final bottomNavNodes = _collectSemanticsNodes(
            tester,
            (n) =>
                n.role == SemanticsRole.navigation && n.label.contains('底部导航'),
          );
          expect(bottomNavNodes, isNotEmpty);

          // Navigate to settings on compact viewport to verify settings nav landmark.
          app.layoutCubit.selectSection(NavSection.general);
          await tester.pumpAndSettle();

          final settingsNavNodes = _collectSemanticsNodes(
            tester,
            (n) =>
                n.role == SemanticsRole.navigation && n.label.contains('设置导航'),
          );
          expect(settingsNavNodes, isNotEmpty);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'QuickSearchOverlay exposes dialog role and excludes background shell landmarks while open',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await _pumpConnectedShell(tester, viewport: const Size(1280, 800));

          // Trigger QuickSearchOverlay via Ctrl+K shortcut.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();

          final dialogNodes = _collectSemanticsNodes(
            tester,
            (n) => n.role == SemanticsRole.dialog && n.label.contains('快速搜索'),
          );
          expect(dialogNodes, isNotEmpty);

          // Background shell landmarks should be excluded from semantics tree.
          final mainNodes = _collectSemanticsNodes(
            tester,
            (n) => n.role == SemanticsRole.main,
          );
          expect(mainNodes, isEmpty);
        } finally {
          handle.dispose();
        }
      },
    );
  });

  group('Skip-to-main control (WCAG 2.4.1)', () {
    testWidgets(
      'is visually hidden and non-hit-testable until focused, then transfers focus to main content on Enter and Space',
      (tester) async {
        await _pumpConnectedShell(tester, viewport: const Size(1280, 800));

        final skipLinkFinder = find.byKey(const Key('shell.skipToMainLink'));
        expect(skipLinkFinder, findsOneWidget);

        // Unfocused: opacity is 0 and pointer events are ignored.
        final initialOpacity = tester.widget<Opacity>(
          find.descendant(of: skipLinkFinder, matching: find.byType(Opacity)),
        );
        expect(initialOpacity.opacity, 0.0);

        final initialIgnore = tester.widget<IgnorePointer>(
          find
              .ancestor(
                of: skipLinkFinder,
                matching: find.byType(IgnorePointer),
              )
              .first,
        );
        expect(initialIgnore.ignoring, isTrue);

        // Clear any existing focus so Tab lands on the first traversal item (NumericFocusOrder(0)).
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();

        final focusedOpacity = tester.widget<Opacity>(
          find.descendant(of: skipLinkFinder, matching: find.byType(Opacity)),
        );
        expect(focusedOpacity.opacity, 1.0);

        // Activate with Enter -> moves focus directly to main content FocusNode.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'shell.mainContent',
        );

        // Refocus skip link and activate with Space.
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();

        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'shell.mainContent',
        );
      },
    );
  });

  group('Dynamic document title (WCAG 2.4.2)', () {
    test('buildShellDocumentTitle formats context-aware titles cleanly', () {
      expect(
        buildShellDocumentTitle(section: NavSection.workbench),
        '主会话 - SuperAgent',
      );
      expect(
        buildShellDocumentTitle(
          section: NavSection.work,
          boardViewMode: 'kanban',
        ),
        '任务 · 看板 - SuperAgent',
      );
      expect(
        buildShellDocumentTitle(
          section: NavSection.plans,
          activePlanTitle: '无障碍改造计划',
        ),
        '无障碍改造计划 · 计划 - SuperAgent',
      );
      expect(
        buildShellDocumentTitle(
          section: NavSection.work,
          boardViewMode: 'kanban',
          openTicketLabel: 'TK-42',
          openTicketTitle: '修复导航地标',
        ),
        'TK-42 修复导航地标 · 任务 - SuperAgent',
      );
      expect(
        buildShellDocumentTitle(section: NavSection.general),
        '设置 · 连接与账号 - SuperAgent',
      );
      expect(
        buildShellDocumentTitle(section: NavSection.observability),
        '健康与用量 - SuperAgent',
      );
    });

    testWidgets('LobeShellView updates Title widget when switching sections', (
      tester,
    ) async {
      final app = await _pumpConnectedShell(
        tester,
        viewport: const Size(1280, 800),
      );

      String currentTitle() {
        final titles = tester.widgetList<Title>(find.byType(Title)).toList();
        return titles.last.title;
      }

      expect(currentTitle(), '主会话 - SuperAgent');

      app.layoutCubit.selectSection(NavSection.work);
      await tester.pumpAndSettle();
      expect(currentTitle(), startsWith('任务 · '));
      expect(currentTitle(), endsWith('- SuperAgent'));

      app.layoutCubit.selectSection(NavSection.plans);
      await tester.pumpAndSettle();
      expect(currentTitle(), '计划 - SuperAgent');

      app.layoutCubit.selectSection(NavSection.general);
      await tester.pumpAndSettle();
      expect(currentTitle(), '设置 · 连接与账号 - SuperAgent');

      app.layoutCubit.selectSection(NavSection.appearance);
      await tester.pumpAndSettle();
      expect(currentTitle(), '设置 · 外观 - SuperAgent');
    });
  });

  group('Heading hierarchy & shared scaffolds (WCAG 1.3.1 / 2.4.6)', () {
    testWidgets(
      'CenterStageHeader exposes level-1 SemanticHeading on active stage title',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await _pumpConnectedShell(tester, viewport: const Size(1280, 800));

          final h1Finder = find.descendant(
            of: find.byKey(const Key('shell.centerStageHeader')),
            matching: find.byWidgetPredicate(
              (w) => w is SemanticHeading && w.level == 1,
            ),
          );
          expect(h1Finder, findsOneWidget);

          final node = tester.getSemantics(h1Finder);
          expect(node.flagsCollection.isHeader, isTrue);
          expect(node.headingLevel, 1);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets('StageHeader exposes level-2 SemanticHeading', (tester) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _wrapWithTheme(const StageHeader(title: '角色', subtitle: '管理工作区协作角色')),
        );

        final node = tester.getSemantics(find.text('角色'));
        expect(node.flagsCollection.isHeader, isTrue);
        expect(node.headingLevel, 2);
      } finally {
        handle.dispose();
      }
    });

    testWidgets(
      'StageScrollBody optional sectionTitle exposes level-2 SemanticHeading',
      (tester) async {
        final handle = tester.ensureSemantics();
        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              StageScrollBody(
                controller: scrollCtrl,
                sectionTitle: '概览设置',
                sectionSubtitle: '配置基础参数',
                children: const [Text('正文内容')],
              ),
            ),
          );

          final node = tester.getSemantics(find.text('概览设置'));
          expect(node.flagsCollection.isHeader, isTrue);
          expect(node.headingLevel, 2);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'showConfirmActionDialog exposes dialog role and level-2 heading',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              Builder(
                builder: (ctx) => SaButton.custom(
                  onPressed: () => showConfirmActionDialog(
                    ctx,
                    title: '确认删除项目？',
                    description: '此操作不可撤销。',
                    confirmLabel: '删除',
                  ),
                  child: const Text('打开确认'),
                ),
              ),
            ),
          );

          await tester.tap(find.text('打开确认'));
          await tester.pumpAndSettle();

          final dialogNodes = _collectSemanticsNodes(
            tester,
            (n) =>
                n.role == SemanticsRole.dialog && n.label.contains('确认删除项目？'),
          );
          expect(dialogNodes, isNotEmpty);

          final headingNode = tester.getSemantics(find.text('确认删除项目？'));
          expect(headingNode.flagsCollection.isHeader, isTrue);
          expect(headingNode.headingLevel, 2);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets('GuardedDialogShell exposes dialog role and level-2 heading', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      try {
        await tester.pumpWidget(
          _wrapWithTheme(
            GuardedDialogShell<void>(
              title: '新建工单',
              builder: (_, _) => const Text('表单内容'),
            ),
          ),
        );

        final dialogNodes = _collectSemanticsNodes(
          tester,
          (n) => n.role == SemanticsRole.dialog && n.label.contains('新建工单'),
        );
        expect(dialogNodes, isNotEmpty);

        final headingNode = tester.getSemantics(find.text('新建工单'));
        expect(headingNode.flagsCollection.isHeader, isTrue);
        expect(headingNode.headingLevel, 2);
      } finally {
        handle.dispose();
      }
    });

    testWidgets(
      'showGovernanceEditorDialog exposes dialog role and level-2 heading',
      (tester) async {
        final handle = tester.ensureSemantics();
        final fake = FakeTransport();
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        addTearDown(() {
          govBloc.close();
          connBloc.close();
        });

        try {
          await tester.pumpWidget(
            MultiBlocProvider(
              providers: [
                BlocProvider<ConnectionBloc>.value(value: connBloc),
                BlocProvider<GovernanceBloc>.value(value: govBloc),
              ],
              child: _wrapWithTheme(
                Builder(
                  builder: (ctx) => SaButton.custom(
                    onPressed: () => showGovernanceEditorDialog(
                      ctx,
                      title: '新建角色',
                      dialogKey: const Key('test.gov.roleEditor'),
                      builder: (_, _, _, onCancel, _) => const Text('角色表单'),
                    ),
                    child: const Text('打开编辑'),
                  ),
                ),
              ),
            ),
          );

          await tester.tap(find.text('打开编辑'));
          await tester.pumpAndSettle();

          final dialogNodes = _collectSemanticsNodes(
            tester,
            (n) => n.role == SemanticsRole.dialog && n.label.contains('新建角色'),
          );
          expect(dialogNodes, isNotEmpty);

          final headingNode = tester.getSemantics(find.text('新建角色'));
          expect(headingNode.flagsCollection.isHeader, isTrue);
          expect(headingNode.headingLevel, 2);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'KeyboardShortcutsDialog exposes dialog role, level-2 title, and level-3 section headings',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapWithTheme(
              Builder(
                builder: (ctx) => SaButton.custom(
                  onPressed: () => showKeyboardShortcutsDialog(ctx),
                  child: const Text('快捷键'),
                ),
              ),
            ),
          );

          await tester.tap(find.text('快捷键'));
          await tester.pumpAndSettle();

          final dialogNodes = _collectSemanticsNodes(
            tester,
            (n) => n.role == SemanticsRole.dialog && n.label.contains('快捷键速查'),
          );
          expect(dialogNodes, isNotEmpty);

          final titleNode = tester.getSemantics(find.text('快捷键速查'));
          expect(titleNode.flagsCollection.isHeader, isTrue);
          expect(titleNode.headingLevel, 2);

          final sectionNode = tester.getSemantics(find.text('全局快捷键'));
          expect(sectionNode.flagsCollection.isHeader, isTrue);
          expect(sectionNode.headingLevel, 3);
        } finally {
          handle.dispose();
        }
      },
    );
  });
}
