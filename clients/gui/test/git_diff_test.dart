import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/external_editor.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/git_diff/state/diff_parser.dart';
import 'package:superagent_gui/features/git_diff/ui/git_diff_tab.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';

import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

class _FakeExternalEditor implements ExternalEditorPort {
  final bool supported;
  final List<String> openedPaths = [];

  _FakeExternalEditor({this.supported = true});

  @override
  bool get isSupported => supported;

  @override
  Future<bool> openInIde(String path) async {
    openedPaths.add(path);
    return true;
  }
}

const _sampleDiff =
    '''diff --git a/lib/right_dock_cubit.dart b/lib/right_dock_cubit.dart
index 1111111..2222222 100644
--- a/lib/right_dock_cubit.dart
+++ b/lib/right_dock_cubit.dart
@@ -14,5 +14,7 @@ class RightDockState extends Equatable {
   final bool isOpen;
-  final int activeIndex;
+  final String activeTabId;
+  final bool isWidened;
+  final DiffViewMode diffMode;
   const RightDockState();
''';

void main() {
  const projPath = '/Users/alice/Documents/projects/superagent';
  const projView = ProjectView(
    name: 'superagent',
    kind: 'local',
    path: projPath,
  );

  group('diff_parser unit tests', () {
    test(
      'parseUnifiedDiff extracts hunks with accurate old/new line numbers',
      () {
        final hunks = parseUnifiedDiff(_sampleDiff);
        expect(hunks, hasLength(1));
        final hunk = hunks.first;
        expect(hunk.oldStart, 14);
        expect(hunk.newStart, 14);
        expect(hunk.lines, hasLength(6));

        expect(hunk.lines[0].kind, DiffLineKind.context);
        expect(hunk.lines[0].oldLine, 14);
        expect(hunk.lines[0].newLine, 14);

        expect(hunk.lines[1].kind, DiffLineKind.removed);
        expect(hunk.lines[1].oldLine, 15);
        expect(hunk.lines[1].newLine, isNull);
        expect(hunk.lines[1].content, '  final int activeIndex;');

        expect(hunk.lines[2].kind, DiffLineKind.added);
        expect(hunk.lines[2].oldLine, isNull);
        expect(hunk.lines[2].newLine, 15);
        expect(hunk.lines[2].content, '  final String activeTabId;');

        expect(hunk.lines[4].newLine, 17);
        expect(hunk.lines[5].oldLine, 16);
        expect(hunk.lines[5].newLine, 18);
      },
    );

    test('buildSplitDiffRows pairs removed and added blocks side-by-side', () {
      final hunk = parseUnifiedDiff(_sampleDiff).first;
      final rows = buildSplitDiffRows(hunk);
      expect(rows, hasLength(5));
      // Context line on both sides
      expect(rows[0].left?.oldLine, 14);
      expect(rows[0].right?.newLine, 14);
      // Paired removal + first addition
      expect(rows[1].left?.kind, DiffLineKind.removed);
      expect(rows[1].right?.kind, DiffLineKind.added);
      // Extra additions have null left
      expect(rows[2].left, isNull);
      expect(rows[2].right?.newLine, 16);
      expect(rows[3].left, isNull);
      expect(rows[3].right?.newLine, 17);
      // Trailing context
      expect(rows[4].left?.oldLine, 16);
      expect(rows[4].right?.newLine, 18);
    });

    test('formatDiffSelectionQuote formats line range and markers', () {
      final hunk = parseUnifiedDiff(_sampleDiff).first;
      final quote = formatDiffSelectionQuote(hunk.lines.sublist(2, 5));
      expect(quote, startsWith('L15-L17\n'));
      expect(quote, contains('+  final String activeTabId;'));
      expect(quote, contains('+  final DiffViewMode diffMode;'));
    });
  });

  group('RightDockCubit diff tab lifecycle', () {
    test(
      'openDiffTab adds diff tab and disambiguates duplicate project tabs',
      () async {
        final transport = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        addTearDown(conn.close);
        final dock = RightDockCubit(connection: conn);
        addTearDown(dock.close);

        final first = dock.openDiffTab(
          rootPath: projPath,
          projectName: 'superagent',
        );
        expect(first, isNotNull);
        expect(first!.kind, RightPanelTabKind.diff);
        expect(dock.state.activeTabId, first.id);

        var labels = resolveRightPanelTabLabels(dock.state.tabs);
        expect(labels[first.id]?.title, 'Diff · superagent');

        final second = dock.openDiffTab(
          rootPath: projPath,
          projectName: 'superagent',
        );
        expect(second, isNotNull);
        labels = resolveRightPanelTabLabels(dock.state.tabs);
        expect(labels[first.id]?.title, 'Diff · superagent #1');
        expect(labels[second!.id]?.title, 'Diff · superagent #2');
      },
    );
  });

  group('RightDockPane + GitDiffTab widget tests', () {
    Future<(ConnectionBloc, ShellLayoutCubit, RightDockCubit)> pumpShell(
      WidgetTester tester, {
      required FakeTransport fake,
      bool wideDock = true,
    }) async {
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final layout = ShellLayoutCubit();
      late RightDockCubit dock;
      tester.view.physicalSize = const Size(1440, 900);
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
        onReset: (tabs) =>
            terminalRegistry.disposeAllByIds(tabs.map((t) => t.id)),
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
      layout.openInspector();
      if (wideDock) {
        layout.toggleRightInspectorWide();
      }
      await tester.pumpAndSettle();
      return (bloc, layout, dock);
    }

    testWidgets(
      'add tab popover contains File Browser, Git Diff, and Terminal and opens Git Diff tab',
      (tester) async {
        final fake = FakeTransport(initialProjects: [projView]);
        fake.gitStatuses[projPath] = const GitStatusView(
          isGitRepo: true,
          repoRoot: projPath,
          branch: 'feat/right-dock-cubit',
          files: [
            GitChangedFileView(
              path: 'lib/right_dock_cubit.dart',
              absolutePath: '$projPath/lib/right_dock_cubit.dart',
              status: 'M',
              added: 3,
              removed: 1,
            ),
            GitChangedFileView(
              path: 'src/workspace.ts',
              absolutePath: '$projPath/src/workspace.ts',
              status: 'A',
              added: 12,
              removed: 0,
            ),
          ],
          totalAdded: 15,
          totalRemoved: 1,
        );
        fake.gitDiffs['lib/right_dock_cubit.dart'] = const GitFileDiffView(
          repoRoot: projPath,
          filePath: 'lib/right_dock_cubit.dart',
          absolutePath: '$projPath/lib/right_dock_cubit.dart',
          status: 'M',
          added: 3,
          removed: 1,
          diff: _sampleDiff,
        );

        final (_, _, dock) = await pumpShell(tester, fake: fake);

        await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.rightDock.add.files')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightDock.add.diff')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightDock.add.terminal')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.rightDock.add.diff')));
        await tester.pumpAndSettle();

        expect(dock.state.activeTab.kind, RightPanelTabKind.diff);
        expect(find.byKey(const Key('shell.gitDiff.root')), findsOneWidget);
        expect(find.text('Changed Files (2)'), findsOneWidget);
        expect(find.text('right_dock_cubit.dart'), findsWidgets);
        expect(find.text('workspace.ts'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.gitDiff.viewModeToggle')),
          findsOneWidget,
        );

        // Toggle Split view at >= 640px
        await tester.tap(find.byKey(const Key('shell.gitDiff.mode.split')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.gitDiff.splitScroll')),
          findsOneWidget,
        );

        // Switch back to Unified view
        await tester.tap(find.byKey(const Key('shell.gitDiff.mode.unified')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.gitDiff.unifiedScroll')),
          findsOneWidget,
        );

        // Switch tabs in IndexedStack and verify selected file state is preserved
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.file.src/workspace.ts')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.tab.context')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(Key('shell.rightDock.tab.${dock.state.tabs.last.id}')),
        );
        await tester.pumpAndSettle();
        expect(find.text('workspace.ts'), findsWidgets);
      },
    );

    testWidgets('empty states render for clean repo and non-git directory', (
      tester,
    ) async {
      final fake = FakeTransport(initialProjects: [projView]);
      fake.gitStatuses[projPath] = const GitStatusView(
        isGitRepo: true,
        repoRoot: projPath,
        branch: 'main',
        files: [],
      );

      final (_, _, dock) = await pumpShell(tester, fake: fake);
      dock.openDiffTab(rootPath: projPath, projectName: 'superagent');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.gitDiff.noChanges')), findsOneWidget);

      // Switch to non-git repo and refresh
      fake.gitStatuses[projPath] = const GitStatusView(
        isGitRepo: false,
        repoRoot: projPath,
        files: [],
      );
      await tester.tap(find.byKey(const Key('shell.gitDiff.refreshButton')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.gitDiff.notGitRepo')), findsOneWidget);
    });

    testWidgets(
      'GitDiffTab renders in dark theme, quotes selected lines, and opens in IDE',
      (tester) async {
        final fake = FakeTransport(initialProjects: [projView]);
        fake.gitStatuses[projPath] = const GitStatusView(
          isGitRepo: true,
          repoRoot: projPath,
          branch: 'feat/right-dock-cubit',
          files: [
            GitChangedFileView(
              path: 'lib/right_dock_cubit.dart',
              absolutePath: '$projPath/lib/right_dock_cubit.dart',
              status: 'M',
              added: 3,
              removed: 1,
            ),
          ],
          totalAdded: 3,
          totalRemoved: 1,
        );
        fake.gitDiffs['lib/right_dock_cubit.dart'] = const GitFileDiffView(
          repoRoot: projPath,
          filePath: 'lib/right_dock_cubit.dart',
          absolutePath: '$projPath/lib/right_dock_cubit.dart',
          status: 'M',
          added: 3,
          removed: 1,
          diff: _sampleDiff,
        );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        addTearDown(conn.close);
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final fakeEditor = _FakeExternalEditor(supported: true);
        String? quotedText;
        String? quotedFile;

        final darkTheme = buildSystemCjkTheme(dark: true);
        await tester.pumpWidget(
          BlocProvider<ConnectionBloc>.value(
            value: conn,
            child: MaterialApp(
              theme: darkTheme.toApproximateMaterialTheme().copyWith(
                extensions: const [AppVisualTokens.dark],
              ),
              home: FTheme(
                data: darkTheme,
                child: Scaffold(
                  body: SizedBox(
                    width: 720,
                    height: 600,
                    child: GitDiffTab(
                      tab: const RightPanelTab(
                        id: 'diff-1',
                        kind: RightPanelTabKind.diff,
                        rootPath: projPath,
                        projectName: 'superagent',
                        ordinal: 1,
                      ),
                      layout: const ShellLayoutState(),
                      gov: const GovernanceState(projects: [projView]),
                      externalEditor: fakeEditor,
                      onQuoteFromFile:
                          (text, {required filePath, projectName}) {
                            quotedText = text;
                            quotedFile = filePath;
                          },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Select line index 2 (+ final String activeTabId;)
        await tester.tap(find.byKey(const Key('shell.gitDiff.line.2')));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.gitDiff.quoteToChatButton')),
        );
        await tester.pumpAndSettle();

        expect(quotedFile, '$projPath/lib/right_dock_cubit.dart');
        expect(quotedText, contains('L15'));
        expect(quotedText, contains('final String activeTabId;'));

        // Click Open in IDE in toolbar
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.openInIdeButton')),
        );
        await tester.pumpAndSettle();
        expect(fakeEditor.openedPaths, ['$projPath/lib/right_dock_cubit.dart']);
      },
    );
  });
}
