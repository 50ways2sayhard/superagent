import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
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
import 'package:superagent_gui/features/file_browser/ui/code_syntax_highlighter.dart';
import 'package:superagent_gui/features/git_diff/state/diff_parser.dart';
import 'package:superagent_gui/features/git_diff/state/git_diff_cubit.dart';
import 'package:superagent_gui/features/git_diff/state/review_comment.dart';
import 'package:superagent_gui/features/git_diff/ui/git_diff_tab.dart';
import 'package:superagent_gui/features/git_diff/ui/git_pr_action_bar.dart';
import 'package:superagent_gui/features/git_diff/ui/inline_review_widgets.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/ui_action_coordinator.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/artifact_detail_dialog.dart';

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
    test('openDiffTab reuses existing diff tab for same rootPath and disambiguates distinct roots', () async {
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

      // Re-opening the same rootPath activates & reuses the existing tab
      final reused = dock.openDiffTab(
        rootPath: projPath,
        projectName: 'superagent',
      );
      expect(reused?.id, first.id);
      expect(
        dock.state.tabs.where((t) => t.kind == RightPanelTabKind.diff),
        hasLength(1),
      );

      // A different rootPath with the same projectName creates a second tab
      final second = dock.openDiffTab(
        rootPath: '$projPath-wt2',
        projectName: 'superagent',
      );
      expect(second, isNotNull);
      expect(second!.id, isNot(first.id));
      labels = resolveRightPanelTabLabels(dock.state.tabs);
      expect(labels[first.id]?.title, 'Diff · superagent #1');
      expect(labels[second.id]?.title, 'Diff · superagent #2');
    });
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
        expect(find.text('变更文件 (2)'), findsOneWidget);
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

  group('review_comment & GitDiffCubit unit tests', () {
    test('formatReviewBatchMessage groups multi-file comments cleanly', () {
      expect(formatReviewBatchMessage(const []), isEmpty);
      final msg = formatReviewBatchMessage(const [
        ReviewCommentDraft(
          id: 'c1',
          filePath: 'lib/a.dart',
          startLine: 15,
          endLine: 15,
          side: 'new',
          codeSnippet: 'final String activeTabId;',
          body: 'Use a typed ID wrapper here.',
        ),
        ReviewCommentDraft(
          id: 'c2',
          filePath: 'lib/b.dart',
          startLine: 42,
          endLine: 42,
          side: 'old',
          codeSnippet: 'return null;',
          body: 'Avoid returning null directly.',
        ),
        ReviewCommentDraft(
          id: 'c3',
          filePath: 'lib/a.dart',
          startLine: 20,
          endLine: 20,
          side: 'new',
          codeSnippet: 'final bool isWidened;',
          body: 'Document default value.',
        ),
      ]);
      expect(
        msg,
        contains('Code review feedback (3 comments across 2 files):'),
      );
      expect(msg, contains('### `lib/a.dart`'));
      expect(msg, contains('### `lib/b.dart`'));
      expect(msg, contains('Line 15'));
      expect(msg, contains('Use a typed ID wrapper here.'));
      expect(msg, contains('Line 42'));
    });

    test('formatReviewBatchMessage indents multi-line snippets and uses dynamic fence for triple backticks', () {
      final msg = formatReviewBatchMessage(const [
        ReviewCommentDraft(
          id: 'c1',
          filePath: 'README.md',
          startLine: 10,
          endLine: 12,
          side: 'new',
          codeSnippet: '```dart\nfinal x = 1;\n```',
          body: 'Close fence cleanly.',
        ),
      ]);
      expect(msg, contains('  ````\n  ```dart\n  final x = 1;\n  ```\n  ````'));
    });

    test('GitDiffCubit preserves drafts across file switches and executes mutations', () async {
      final fake = FakeTransport();
      fake.gitStatuses[projPath] = const GitStatusView(
        isGitRepo: true,
        repoRoot: projPath,
        branch: 'feat/pr-workflow',
        files: [
          GitChangedFileView(
            path: 'lib/a.dart',
            absolutePath: '$projPath/lib/a.dart',
            status: 'M',
            added: 2,
            removed: 1,
            unstaged: true,
          ),
          GitChangedFileView(
            path: 'lib/b.dart',
            absolutePath: '$projPath/lib/b.dart',
            status: 'M',
            added: 1,
            removed: 0,
            staged: true,
          ),
        ],
        totalAdded: 3,
        totalRemoved: 1,
      );
      fake.gitDiffs['lib/a.dart'] = const GitFileDiffView(
        repoRoot: projPath,
        filePath: 'lib/a.dart',
        absolutePath: '$projPath/lib/a.dart',
        status: 'M',
        added: 2,
        removed: 1,
        diff: _sampleDiff,
      );
      fake.gitDiffs['lib/b.dart'] = const GitFileDiffView(
        repoRoot: projPath,
        filePath: 'lib/b.dart',
        absolutePath: '$projPath/lib/b.dart',
        status: 'M',
        added: 1,
        removed: 0,
        diff: _sampleDiff,
      );
      fake.prStatuses[projPath] = const PrStatusView(
        isGitRepo: true,
        repoRoot: projPath,
        ghAvailable: true,
        ghAuthenticated: true,
        branch: 'feat/pr-workflow',
        pr: PullRequestInfoView(
          number: 418,
          title: 'Inline review comments',
          url: 'https://github.com/org/repo/pull/418',
          state: 'OPEN',
          isDraft: false,
          mergeable: 'MERGEABLE',
          headRefName: 'feat/pr-workflow',
          baseRefName: 'master',
          checksTotal: 4,
          checksPassed: 4,
          checksFailed: 0,
          checksPending: 0,
          checks: [],
        ),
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
      await conn.stream.firstWhere((s) => s.isConnected);

      final cubit = GitDiffCubit(sessionPort: conn);
      addTearDown(cubit.close);
      await cubit.initialize(
        initialRoot: projPath,
        localProjects: const [projView],
      );
      expect(cubit.state.prStatus?.pr?.number, 418);

      cubit.addReviewComment(
        filePath: 'lib/a.dart',
        startLine: 15,
        side: 'new',
        codeSnippet: 'final String activeTabId;',
        body: 'First comment',
      );
      await cubit.selectFile('lib/b.dart');
      cubit.addReviewComment(
        filePath: 'lib/b.dart',
        startLine: 16,
        side: 'new',
        codeSnippet: 'final bool isWidened;',
        body: 'Second comment',
      );
      expect(cubit.state.reviewComments, hasLength(2));

      final firstId = cubit.state.reviewComments.first.id;
      cubit.updateReviewComment(firstId, 'Updated first comment');
      expect(cubit.state.reviewComments.first.body, 'Updated first comment');

      final batch = cubit.takeReviewBatchMessage();
      expect(batch, contains('Updated first comment'));
      expect(batch, contains('Second comment'));
      expect(cubit.state.reviewComments, isEmpty);

      // Mutations
      expect(await cubit.stageFiles(filePaths: ['lib/a.dart']), isTrue);
      expect(await cubit.unstageFiles(filePaths: ['lib/b.dart']), isTrue);
      expect(await cubit.revertFile('lib/a.dart'), isTrue);
      expect(
        await cubit.commitAndPush(message: 'feat: review bar', push: true),
        isTrue,
      );
      expect(await cubit.createPr(title: 'New PR', body: 'Details'), isTrue);
      expect(await cubit.mergePr(prNumber: 418), isTrue);

      expect(fake.calls.any((c) => c.startsWith('gitStage:')), isTrue);
      expect(fake.calls.any((c) => c.startsWith('gitUnstage:')), isTrue);
      expect(fake.calls.any((c) => c.startsWith('gitRevert:')), isTrue);
      expect(fake.calls.any((c) => c.startsWith('gitCommit:')), isTrue);
      expect(fake.calls.any((c) => c.startsWith('gitPush:')), isTrue);
      expect(fake.calls.any((c) => c.startsWith('prCreate:')), isTrue);
      expect(fake.calls.any((c) => c.startsWith('prMerge:')), isTrue);

      // Review comment lifecycle: revertFile prunes only reverted file; setScope and commit clear all
      cubit.addReviewComment(
        filePath: 'lib/a.dart',
        startLine: 15,
        side: 'new',
        codeSnippet: '+a',
        body: 'Comment on a',
      );
      cubit.addReviewComment(
        filePath: 'lib/b.dart',
        startLine: 16,
        side: 'new',
        codeSnippet: '+b',
        body: 'Comment on b',
      );
      await cubit.revertFile('lib/a.dart');
      expect(cubit.state.reviewComments, hasLength(1));
      expect(cubit.state.reviewComments.single.filePath, 'lib/b.dart');

      await cubit.setScope(GitDiffScope.base);
      expect(cubit.state.reviewComments, isEmpty);

      cubit.addReviewComment(
        filePath: 'lib/b.dart',
        startLine: 16,
        side: 'new',
        codeSnippet: '+b',
        body: 'Comment before commit',
      );
      await cubit.commitAndPush(message: 'feat: clear drafts', push: false);
      expect(cubit.state.reviewComments, isEmpty);
    });
  });

  group('Inline review comments & PR action bar widget tests', () {
    const secondFileDiff = '''diff --git a/lib/other.dart b/lib/other.dart
index 3333333..4444444 100644
--- a/lib/other.dart
+++ b/lib/other.dart
@@ -1,3 +1,4 @@
 void run() {
+  print('hello');
   return;
 }
''';

    Future<ConnectionBloc> pumpDiffTab(
      WidgetTester tester, {
      required FakeTransport fake,
      bool Function(String message)? onSendReviewBatch,
      Future<bool> Function(Uri uri)? onLaunchUrl,
    }) async {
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

      final theme = buildSystemCjkTheme(dark: false);
      await tester.pumpWidget(
        BlocProvider<ConnectionBloc>.value(
          value: conn,
          child: MaterialApp(
            theme: theme.toApproximateMaterialTheme().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            home: FTheme(
              data: theme,
              child: Scaffold(
                body: SizedBox(
                  width: 960,
                  height: 700,
                  child: GitDiffTab(
                    key: UniqueKey(),
                    tab: const RightPanelTab(
                      id: 'diff-review-1',
                      kind: RightPanelTabKind.diff,
                      rootPath: projPath,
                      projectName: 'superagent',
                      ordinal: 1,
                    ),
                    layout: const ShellLayoutState(),
                    gov: const GovernanceState(projects: [projView]),
                    onSendReviewBatch: onSendReviewBatch,
                    onLaunchUrl: onLaunchUrl,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return conn;
    }

    FakeTransport buildTwoFileFake({
      PrStatusView? prStatus,
      HubUser user = const HubUser(login: 'alice', admin: true),
      String? branch = 'feat/pr-workflow',
    }) {
      final fake = FakeTransport(user: user);
      fake.gitStatuses[projPath] = GitStatusView(
        isGitRepo: true,
        repoRoot: projPath,
        branch: branch,
        files: const [
          GitChangedFileView(
            path: 'lib/right_dock_cubit.dart',
            absolutePath: '$projPath/lib/right_dock_cubit.dart',
            status: 'M',
            added: 3,
            removed: 1,
            unstaged: true,
          ),
          GitChangedFileView(
            path: 'lib/other.dart',
            absolutePath: '$projPath/lib/other.dart',
            status: 'M',
            added: 1,
            removed: 0,
            unstaged: true,
          ),
        ],
        totalAdded: 4,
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
      fake.gitDiffs['lib/other.dart'] = const GitFileDiffView(
        repoRoot: projPath,
        filePath: 'lib/other.dart',
        absolutePath: '$projPath/lib/other.dart',
        status: 'M',
        added: 1,
        removed: 0,
        diff: secondFileDiff,
      );
      if (prStatus != null) {
        fake.prStatuses[projPath] = prStatus;
      }
      return fake;
    }

    testWidgets(
      'add, edit, delete, persist across files, and submit batched inline comments',
      (tester) async {
        final fake = buildTwoFileFake();
        final submitted = <String>[];
        await pumpDiffTab(
          tester,
          fake: fake,
          onSendReviewBatch: (msg) {
            submitted.add(msg);
            return true;
          },
        );

        // Select line 2 in first file so `+` gutter trigger is visible
        await tester.tap(find.byKey(const Key('shell.gitDiff.line.2')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.gitDiff.addComment.2')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.commentEditorField')),
          'Ensure activeTabId validates empty strings.',
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.gitDiff.commentAddButton')),
        );
        await tester.pumpAndSettle();

        expect(find.text('第 15 行 · 草稿'), findsOneWidget);
        expect(find.text('提交评审 (1)'), findsOneWidget);

        // Switch to second file and add a second comment
        await tester.tap(find.text('other.dart'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.gitDiff.line.1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.gitDiff.addComment.1')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.commentEditorField')),
          'Remove debug print before merging.',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.commentAddButton')),
        );
        await tester.pumpAndSettle();

        expect(find.text('提交评审 (2)'), findsOneWidget);

        // Submit review batch
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.submitReviewButton')),
        );
        await tester.pumpAndSettle();

        expect(submitted, hasLength(1));
        expect(submitted.single, contains('lib/right_dock_cubit.dart'));
        expect(
          submitted.single,
          contains('Ensure activeTabId validates empty strings.'),
        );
        expect(submitted.single, contains('lib/other.dart'));
        expect(
          submitted.single,
          contains('Remove debug print before merging.'),
        );
        expect(
          find.byKey(const Key('shell.gitDiff.stickyReviewBar')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Cmd+Enter / Ctrl+Enter submits review comments in Split view',
      (tester) async {
        final fake = buildTwoFileFake();
        final submitted = <String>[];
        await pumpDiffTab(
          tester,
          fake: fake,
          onSendReviewBatch: (msg) {
            submitted.add(msg);
            return true;
          },
        );

        // Switch to Split view
        await tester.tap(find.byKey(const Key('shell.gitDiff.mode.split')));
        await tester.pumpAndSettle();

        await tester.tap(find.text('  final String activeTabId;'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.splitAddComment.R.2')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.commentEditorField')),
          'Split view comment',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.commentAddButton')),
        );
        await tester.pumpAndSettle();
        expect(find.text('提交评审 (1)'), findsOneWidget);

        // Send Ctrl+Enter shortcut
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(submitted, hasLength(1));
        expect(submitted.single, contains('Split view comment'));
      },
    );

    testWidgets(
      'PR & Checks action bar supports Open PR, Commit & Push, Merge PR, Fix Checks, Create PR, and gh missing notice',
      (tester) async {
        // 1. Passing PR state
        final launchedUrls = <Uri>[];
        final fakePassing = buildTwoFileFake(
          prStatus: const PrStatusView(
            isGitRepo: true,
            repoRoot: projPath,
            ghAvailable: true,
            ghAuthenticated: true,
            branch: 'feat/pr-workflow',
            pr: PullRequestInfoView(
              number: 418,
              title: 'Inline review comments',
              url: 'https://github.com/org/repo/pull/418',
              state: 'OPEN',
              isDraft: false,
              mergeable: 'MERGEABLE',
              headRefName: 'feat/pr-workflow',
              baseRefName: 'master',
              checksTotal: 4,
              checksPassed: 4,
              checksFailed: 0,
              checksPending: 0,
              checks: [],
            ),
          ),
        );
        await pumpDiffTab(
          tester,
          fake: fakePassing,
          onLaunchUrl: (uri) async {
            launchedUrls.add(uri);
            return true;
          },
        );

        expect(find.text('PR #418'), findsOneWidget);
        expect(find.text('检查通过 (4/4)'), findsOneWidget);

        // Open PR
        await tester.tap(find.byKey(const Key('shell.gitDiff.openPrButton')));
        await tester.pumpAndSettle();
        expect(launchedUrls, [
          Uri.parse('https://github.com/org/repo/pull/418'),
        ]);

        // Commit & Push dialog
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.commitPushButton')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.commitMessageField')),
          'feat: inline comments',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.confirmCommitButton')),
        );
        await tester.pumpAndSettle();
        expect(
          fakePassing.calls.any((c) => c.startsWith('gitCommit:')),
          isTrue,
        );
        expect(fakePassing.calls.any((c) => c.startsWith('gitPush:')), isTrue);

        // Merge PR confirmation dialog
        await tester.tap(find.byKey(const Key('shell.gitDiff.mergePrButton')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.confirmMergePrButton')),
        );
        await tester.pumpAndSettle();
        expect(fakePassing.calls.any((c) => c.startsWith('prMerge:')), isTrue);

        // File Revert confirmation dialog
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.revertFileButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.confirmRevertButton')),
        );
        await tester.pumpAndSettle();
        expect(
          fakePassing.calls.any((c) => c.startsWith('gitRevert:')),
          isTrue,
        );

        // 2. Failing checks state -> Fix Checks
        final fixMessages = <String>[];
        final fakeFailing = buildTwoFileFake(
          prStatus: const PrStatusView(
            isGitRepo: true,
            repoRoot: projPath,
            ghAvailable: true,
            ghAuthenticated: true,
            branch: 'feat/pr-workflow',
            pr: PullRequestInfoView(
              number: 418,
              title: 'Inline review comments',
              url: 'https://github.com/org/repo/pull/418',
              state: 'OPEN',
              isDraft: false,
              mergeable: 'MERGEABLE',
              headRefName: 'feat/pr-workflow',
              baseRefName: 'master',
              checksTotal: 2,
              checksPassed: 1,
              checksFailed: 1,
              checksPending: 0,
              checks: [
                PrCheckItemView(
                  name: 'unit-tests',
                  status: 'COMPLETED',
                  conclusion: 'fail',
                  detailsUrl: 'https://github.com/org/repo/actions/runs/1',
                ),
              ],
            ),
          ),
        );
        await pumpDiffTab(
          tester,
          fake: fakeFailing,
          onSendReviewBatch: (msg) {
            fixMessages.add(msg);
            return true;
          },
        );
        expect(find.text('检查失败 (1/2)'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.fixChecksButton')),
        );
        await tester.pumpAndSettle();
        // Confirm Fix Checks dialog
        expect(find.text('发送 CI 修复请求？'), findsOneWidget);
        await tester.tap(find.text('发送修复请求'));
        await tester.pumpAndSettle();
        expect(fixMessages, hasLength(1));
        expect(fixMessages.single, contains('unit-tests'));

        // 3. No PR -> Create PR
        final fakeNoPr = buildTwoFileFake(
          prStatus: const PrStatusView(
            isGitRepo: true,
            repoRoot: projPath,
            ghAvailable: true,
            ghAuthenticated: true,
            branch: 'feat/pr-workflow',
          ),
        );
        await pumpDiffTab(tester, fake: fakeNoPr);
        await tester.tap(find.byKey(const Key('shell.gitDiff.createPrButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.prTitleField')),
          'feat: add PR action bar',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.confirmCreatePrButton')),
        );
        await tester.pumpAndSettle();
        expect(fakeNoPr.calls.any((c) => c.startsWith('prCreate:')), isTrue);

        // 4. gh missing -> non-blocking notice while local actions still work
        final fakeNoGh = buildTwoFileFake(
          prStatus: const PrStatusView(
            isGitRepo: true,
            repoRoot: projPath,
            ghAvailable: false,
            ghAuthenticated: false,
            branch: 'feat/pr-workflow',
            ghNotice: 'gh CLI is not installed on the Hub host.',
          ),
        );
        await pumpDiffTab(tester, fake: fakeNoGh);
        expect(
          find.byKey(const Key('shell.gitDiff.ghNoticeBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.commitPushButton')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'ArtifactDetailDialog upgrades PR display with Open PR, PR/Diff panel jump, and Copy URL',
      (tester) async {
        final launched = <Uri>[];
        var openedPrPanel = false;
        final deliverable = DeliverableView(
          reportId: 7,
          assignmentId: 'A-1',
          ticketId: 'T-1',
          status: 'ready',
          at: DateTime(2026, 1, 1).millisecondsSinceEpoch,
          title: 'PR Review Feature',
          pr: 'https://github.com/org/repo/pull/418',
        );
        final theme = buildSystemCjkTheme(dark: false);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme.toApproximateMaterialTheme().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            home: FTheme(
              data: theme,
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => FButton(
                    key: const Key('open-artifact-dialog'),
                    onPress: () => showArtifactDetailDialog(
                      ctx,
                      deliverable,
                      onLaunchUrl: (uri) async {
                        launched.add(uri);
                        return true;
                      },
                      onOpenPrPanel: () => openedPrPanel = true,
                    ),
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.byKey(const Key('open-artifact-dialog')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.artifactDialog.openPr')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.artifactDialog.openPrPanel')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.artifactDialog.copyPr')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.artifactDialog.openPr')));
        await tester.pumpAndSettle();
        expect(launched, [Uri.parse('https://github.com/org/repo/pull/418')]);

        await tester.tap(
          find.byKey(const Key('shell.artifactDialog.openPrPanel')),
        );
        await tester.pumpAndSettle();
        expect(openedPrPanel, isTrue);
      },
    );

    testWidgets(
      'non-admin user hides mutating git and PR buttons while keeping read-only review working',
      (tester) async {
        final fake = buildTwoFileFake(
          user: const HubUser(login: 'bob', admin: false),
          prStatus: const PrStatusView(
            isGitRepo: true,
            repoRoot: projPath,
            ghAvailable: true,
            ghAuthenticated: true,
            branch: 'feat/pr-workflow',
            pr: PullRequestInfoView(
              number: 418,
              title: 'Inline review comments',
              url: 'https://github.com/org/repo/pull/418',
              state: 'OPEN',
              isDraft: false,
              mergeable: 'MERGEABLE',
              headRefName: 'feat/pr-workflow',
              baseRefName: 'master',
              checksTotal: 2,
              checksPassed: 0,
              checksFailed: 0,
              checksPending: 0,
              checks: [],
            ),
          ),
        );
        await pumpDiffTab(tester, fake: fake);

        expect(
          find.byKey(const Key('shell.gitDiff.stageFileButton')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.revertFileButton')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.commitPushButton')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.mergePrButton')),
          findsNothing,
        );
        // Open PR (read-only) and skipped checks label still render
        expect(
          find.byKey(const Key('shell.gitDiff.openPrButton')),
          findsOneWidget,
        );
        expect(find.text('检查已跳过 (2)'), findsOneWidget);
      },
    );

    testWidgets(
      'Ctrl+Enter inside editing comment card saves edit without submitting review batch, and failed submit retains drafts',
      (tester) async {
        final fake = buildTwoFileFake();
        final submitted = <String>[];
        var shouldDeliver = false;
        await pumpDiffTab(
          tester,
          fake: fake,
          onSendReviewBatch: (msg) {
            submitted.add(msg);
            return shouldDeliver;
          },
        );

        // Add a comment on line 2
        await tester.tap(find.byKey(const Key('shell.gitDiff.line.2')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.gitDiff.addComment.2')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.commentEditorField')),
          'Original body',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.commentAddButton')),
        );
        await tester.pumpAndSettle();

        // Enter edit mode on the saved comment card
        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(FTextField), 'Edited body');
        await tester.pumpAndSettle();

        // Ctrl+Enter saves the edit and does NOT submit the review batch
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        expect(submitted, isEmpty);
        expect(find.text('Edited body'), findsOneWidget);
        expect(find.text('提交评审 (1)'), findsOneWidget);

        // Clicking Submit when callback returns false retains drafts
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.submitReviewButton')),
        );
        await tester.pumpAndSettle();
        expect(submitted, hasLength(1));
        expect(find.text('提交评审 (1)'), findsOneWidget);

        // When callback returns true, drafts are cleared
        shouldDeliver = true;
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.submitReviewButton')),
        );
        await tester.pumpAndSettle();
        expect(submitted, hasLength(2));
        expect(
          find.byKey(const Key('shell.gitDiff.stickyReviewBar')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'GitPrActionBar and inline review widgets render cleanly inside FScaffold without outer Material',
      (tester) async {
        final theme = buildSystemCjkTheme(dark: false);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme.toApproximateMaterialTheme().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            home: FTheme(
              data: theme,
              child: FScaffold(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GitPrActionBar(
                      status: const GitStatusView(
                        isGitRepo: true,
                        repoRoot: projPath,
                        branch: 'HEAD',
                        files: [],
                      ),
                      prStatus: const PrStatusView(
                        isGitRepo: true,
                        repoRoot: projPath,
                        ghAvailable: true,
                        ghAuthenticated: true,
                        branch: 'HEAD',
                        ghNotice: 'gh pr view warning',
                      ),
                      prLoading: false,
                      prError: 'Network timeout',
                      mutationBusy: false,
                      mutationError: null,
                      mutationNotice: null,
                      canMutate: true,
                      isDetachedHead: true,
                      onCommitOrPush: () {},
                      onCreatePr: () {},
                      onOpenPr: () {},
                      onFixChecks: () {},
                      onMergePr: () {},
                      onDismissFeedback: () {},
                    ),
                    InlineReviewCommentCard(
                      draft: const ReviewCommentDraft(
                        id: 'd1',
                        filePath: 'lib/a.dart',
                        startLine: 5,
                        endLine: 5,
                        side: 'new',
                        codeSnippet: '+x',
                        body: 'Looks good',
                      ),
                      onSaveEdit: (_) {},
                      onDelete: () {},
                    ),
                    StickyReviewBar(
                      commentCount: 1,
                      fileCount: 1,
                      targetLabel: '插入工作台输入框',
                      onSubmit: () {},
                      onClear: () {},
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        // Both ghNotice (even when ghReady == true) and prError render
        expect(
          find.byKey(const Key('shell.gitDiff.ghNoticeBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.prErrorBanner')),
          findsOneWidget,
        );
        expect(find.textContaining('插入工作台输入框'), findsOneWidget);
      },
    );

    testWidgets(
      'unmounting an editing comment card on file switch or Clear does not throw and deleting earlier card does not leak edit state',
      (tester) async {
        final fake = buildTwoFileFake();
        await pumpDiffTab(tester, fake: fake);

        // Add two comments on the same line
        await tester.tap(find.byKey(const Key('shell.gitDiff.line.2')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.gitDiff.addComment.2')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.commentEditorField')),
          'First comment',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.commentAddButton')),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.gitDiff.addComment.2')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.commentEditorField')),
          'Second comment',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.commentAddButton')),
        );
        await tester.pumpAndSettle();

        // Enter edit mode on the second comment card (the first card keeps its Delete action)
        await tester.tap(find.text('编辑').last);
        await tester.pumpAndSettle();
        expect(find.byType(FTextField), findsOneWidget);

        // 1. Delete the first card -> must not throw and second card keeps its own keyed edit state
        await tester.tap(find.text('删除').first);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('First comment'), findsNothing);
        expect(find.byType(FTextField), findsOneWidget);

        // 2. Switch files while the remaining card is still in edit mode -> must unmount cleanly without throwing
        await tester.tap(find.text('other.dart'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // 3. Switch back, enter edit mode again, then click Clear -> must unmount cleanly without throwing
        await tester.tap(find.text('right_dock_cubit.dart'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('编辑'));
        await tester.pumpAndSettle();
        expect(find.byType(FTextField), findsOneWidget);

        await tester.tap(find.text('清空'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const Key('shell.gitDiff.stickyReviewBar')),
          findsNothing,
        );
      },
    );
  });

  group('Multi-repo and compare-branch Git Diff', () {
    const repoA = '/Users/alice/repos/service-a';
    const repoB = '/Users/alice/repos/service-b';
    const readmeDiffA = '''diff --git a/README.md b/README.md
index 1111111..2222222 100644
--- a/README.md
+++ b/README.md
@@ -1,2 +1,3 @@
 line 1
-old-a
+new-a
+extra-a
''';
    const readmeDiffB = '''diff --git a/README.md b/README.md
index 3333333..4444444 100644
--- a/README.md
+++ b/README.md
@@ -1,2 +1,2 @@
 line 1
-old-b
+new-b
''';

    Future<ConnectionBloc> pumpConnectedBloc(FakeTransport fake) async {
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
      await conn.stream.firstWhere((s) => s.isConnected);
      return conn;
    }

    test('GitDiffTarget and GitRefsView JSON round-trip and dedupeKey', () {
      const target = GitDiffTarget(
        key: 'svc-a',
        label: 'Service A',
        repoPath: repoA,
        scope: 'compare',
        sourceRef: 'feat/x',
        targetRef: 'main',
        compareMode: 'two-dot',
        prUrl: 'https://github.com/acme/service-a/pull/42',
        note: 'API changes',
      );
      final parsed = GitDiffTarget.fromJson(target.toJson());
      expect(parsed, target);
      expect(parsed.isCompare, isTrue);
      expect(parsed.displayName, 'Service A');
      expect(parsed.branchSpecLabel, 'main ← feat/x');

      const trimmedDup = GitDiffTarget(
        repoPath: '$repoA/',
        scope: 'compare',
        sourceRef: 'feat/x',
        targetRef: 'main',
        compareMode: 'two-dot',
      );
      expect(trimmedDup.dedupeKey, target.dedupeKey);

      const diffMode = GitDiffTarget(
        repoPath: repoA,
        scope: 'compare',
        sourceRef: 'feat/x',
        targetRef: 'main',
        compareMode: 'three-dot',
      );
      expect(diffMode.dedupeKey, isNot(target.dedupeKey));

      final refs = GitRefsView.fromJson(const {
        'isGitRepo': true,
        'repoRoot': repoA,
        'currentBranch': 'feat/x',
        'defaultBaseRef': 'origin/main',
        'localBranches': ['main', 'feat/x'],
        'remoteBranches': ['origin/main'],
        'truncated': true,
      });
      expect(refs.isGitRepo, isTrue);
      expect(refs.currentBranch, 'feat/x');
      expect(refs.defaultBaseRef, 'origin/main');
      expect(refs.localBranches, ['main', 'feat/x']);
      expect(refs.remoteBranches, ['origin/main']);
      expect(refs.truncated, isTrue);
    });

    test('RightDockCubit.openDiffTab creates multi-repo tabs, dedupes order-insensitively, and separates distinct compare specs', () async {
      final conn = await pumpConnectedBloc(FakeTransport());
      final dock = RightDockCubit(connection: conn);
      addTearDown(dock.close);

      const tA = GitDiffTarget(
        label: 'Service A',
        repoPath: repoA,
        scope: 'compare',
        sourceRef: 'feat/a',
        targetRef: 'main',
      );
      const tB = GitDiffTarget(
        label: 'Service B',
        repoPath: repoB,
        scope: 'compare',
        sourceRef: 'feat/b',
        targetRef: 'main',
      );
      const tADiffBranch = GitDiffTarget(
        label: 'Service A',
        repoPath: repoA,
        scope: 'compare',
        sourceRef: 'feat/other',
        targetRef: 'main',
      );

      final tab1 = dock.openDiffTab(targets: const [tA, tB]);
      expect(tab1, isNotNull);
      expect(tab1!.kind, RightPanelTabKind.diff);
      expect(tab1.diffTargets, [tA, tB]);
      expect(
        resolveRightPanelTabLabels(dock.state.tabs)[tab1.id]?.title,
        contains('2'),
      );

      // Same set in reversed order reuses the existing tab
      final tab1Again = dock.openDiffTab(targets: const [tB, tA]);
      expect(tab1Again, isNotNull);
      expect(tab1Again!.id, tab1.id);

      // Distinct branch comparison opens a separate tab
      final tab2 = dock.openDiffTab(targets: const [tADiffBranch]);
      expect(tab2, isNotNull);
      expect(tab2!.id, isNot(tab1.id));
      expect(tab2.diffTargets, [tADiffBranch]);
    });

    test('GitDiffCubit isolates partial multi-repo errors, supports compare/refs/swap, separates same-path comments, and guards cross-branch writes', () async {
      final fake = FakeTransport(
        initialProjects: const [
          ProjectView(name: 'orch', kind: 'local', path: projPath),
        ],
      );
      fake.gitRefsMap[repoA] = const GitRefsView(
        isGitRepo: true,
        repoRoot: repoA,
        currentBranch: 'main',
        defaultBaseRef: 'origin/main',
        localBranches: ['main', 'feat/a', 'other'],
        remoteBranches: ['origin/main'],
      );
      fake.gitStatuses['$repoA:compare:feat/a:main:three-dot'] =
          const GitStatusView(
            isGitRepo: true,
            repoRoot: repoA,
            branch: 'main',
            checkedOutBranch: 'main',
            scope: 'compare',
            sourceRef: 'feat/a',
            targetRef: 'main',
            compareMode: 'three-dot',
            files: [
              GitChangedFileView(
                path: 'README.md',
                absolutePath: '$repoA/README.md',
                status: 'M',
                added: 2,
                removed: 1,
              ),
            ],
            totalAdded: 2,
            totalRemoved: 1,
          );
      fake.gitStatuses['$repoA:compare:main:feat/a:three-dot'] =
          const GitStatusView(
            isGitRepo: true,
            repoRoot: repoA,
            branch: 'main',
            checkedOutBranch: 'main',
            scope: 'compare',
            sourceRef: 'main',
            targetRef: 'feat/a',
            compareMode: 'three-dot',
            files: [
              GitChangedFileView(
                path: 'README.md',
                absolutePath: '$repoA/README.md',
                status: 'M',
                added: 1,
                removed: 2,
              ),
            ],
            totalAdded: 1,
            totalRemoved: 2,
          );
      fake.gitDiffs['$repoA:README.md:compare'] = const GitFileDiffView(
        repoRoot: repoA,
        filePath: 'README.md',
        absolutePath: '$repoA/README.md',
        status: 'M',
        scope: 'compare',
        sourceRef: 'feat/a',
        targetRef: 'main',
        compareMode: 'three-dot',
        added: 2,
        removed: 1,
        diff: readmeDiffA,
      );
      fake.gitDiffs['$repoB:README.md:compare'] = const GitFileDiffView(
        repoRoot: repoB,
        filePath: 'README.md',
        absolutePath: '$repoB/README.md',
        status: 'M',
        scope: 'compare',
        sourceRef: 'feat/b',
        targetRef: 'main',
        compareMode: 'three-dot',
        added: 1,
        removed: 1,
        diff: readmeDiffB,
      );

      // Partial error: repoB fails while repoA succeeds
      fake.onGitStatus = (path, scope, baseRef) async {
        if (path == repoB) {
          throw StateError('branch feat/b missing');
        }
        return fake.gitStatuses['$repoA:compare:feat/a:main:three-dot']!;
      };

      final conn = await pumpConnectedBloc(fake);
      final cubit = GitDiffCubit(sessionPort: conn);
      addTearDown(cubit.close);

      await cubit.initialize(
        initialTargets: const [
          GitDiffTarget(
            key: 'a',
            label: 'Service A',
            repoPath: repoA,
            scope: 'compare',
            sourceRef: 'feat/a',
            targetRef: 'main',
          ),
          GitDiffTarget(
            key: 'b',
            label: 'Service B',
            repoPath: repoB,
            scope: 'compare',
            sourceRef: 'feat/b',
            targetRef: 'main',
          ),
        ],
        localProjects: const [],
      );

      expect(cubit.state.entries, hasLength(2));
      expect(cubit.state.entryById('a')?.statusError, isNull);
      expect(cubit.state.entryById('a')?.status?.files, hasLength(1));
      expect(cubit.state.entryById('b')?.statusError, contains('feat/b'));

      // Cross-branch read-only blocks mutations when sourceRef != checkedOutBranch
      expect(cubit.state.isCrossBranchReadOnly, isTrue);
      final commitOk = await cubit.commitAndPush(message: 'should block');
      expect(commitOk, isFalse);
      expect(fake.calls.any((c) => c.startsWith('gitCommit:')), isFalse);

      // Collapse, remove, add, loadRefs, and swap refs
      cubit.toggleTargetCollapsed('b');
      expect(cubit.state.entryById('b')?.collapsed, isTrue);

      await cubit.loadRefs('a');
      expect(
        cubit.state.entryById('a')?.refs?.localBranches,
        contains('feat/a'),
      );

      // Add comments on identical relative path README.md in two different repos
      cubit.addReviewComment(
        targetKey: 'a',
        repoLabel: 'Service A',
        repoPath: repoA,
        diffContextLabel: 'main...feat/a',
        filePath: 'README.md',
        startLine: 2,
        body: 'Comment in A',
      );
      cubit.addReviewComment(
        targetKey: 'b',
        repoLabel: 'Service B',
        repoPath: repoB,
        diffContextLabel: 'main...feat/b',
        filePath: 'README.md',
        startLine: 2,
        body: 'Comment in B',
      );
      expect(
        cubit.state.commentsForFile('README.md', targetKey: 'a'),
        hasLength(1),
      );
      expect(
        cubit.state.commentsForFile('README.md', targetKey: 'b'),
        hasLength(1),
      );
      expect(cubit.state.reviewCommentRepoCount, 2);
      expect(cubit.state.reviewCommentFileCount, 2);

      final batch = cubit.formatReviewBatch();
      expect(batch, contains('Service A'));
      expect(batch, contains('main...feat/a'));
      expect(batch, contains('Comment in A'));
      expect(batch, contains('Service B'));
      expect(batch, contains('main...feat/b'));
      expect(batch, contains('Comment in B'));

      await cubit.removeTarget('b');
      expect(cubit.state.entries, hasLength(1));
      expect(cubit.state.reviewComments, hasLength(1));

      fake.onGitStatus = null;
      await cubit.swapCompareRefs();
      expect(cubit.state.activeTarget?.sourceRef, 'main');
      expect(cubit.state.activeTarget?.targetRef, 'feat/a');

      await cubit.addTarget(
        const GitDiffTarget(
          key: 'c',
          label: 'Service B',
          repoPath: repoB,
          scope: 'working',
        ),
      );
      expect(cubit.state.entries, hasLength(2));
      cubit.selectTarget('a');
      expect(cubit.state.activeTargetId, 'a');
    });

    testWidgets(
      'GitDiffTab renders compare bar, multi-repo collapsible sidebar, read-only cross-branch external PR link, and StickyReviewBar repo count',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'alice', admin: true),
        );
        fake.gitRefsMap[repoA] = const GitRefsView(
          isGitRepo: true,
          repoRoot: repoA,
          currentBranch: 'main',
          defaultBaseRef: 'origin/main',
          localBranches: ['main', 'feat/a'],
          remoteBranches: ['origin/main'],
        );
        fake.gitStatuses['$repoA:compare:feat/a:main:three-dot'] =
            const GitStatusView(
              isGitRepo: true,
              repoRoot: repoA,
              branch: 'main',
              checkedOutBranch: 'main',
              scope: 'compare',
              sourceRef: 'feat/a',
              targetRef: 'main',
              compareMode: 'three-dot',
              files: [
                GitChangedFileView(
                  path: 'README.md',
                  absolutePath: '$repoA/README.md',
                  status: 'M',
                  added: 2,
                  removed: 1,
                ),
              ],
              totalAdded: 2,
              totalRemoved: 1,
            );
        fake.gitStatuses['$repoB:compare:feat/b:main:three-dot'] =
            const GitStatusView(
              isGitRepo: true,
              repoRoot: repoB,
              branch: 'main',
              checkedOutBranch: 'main',
              scope: 'compare',
              sourceRef: 'feat/b',
              targetRef: 'main',
              compareMode: 'three-dot',
              files: [
                GitChangedFileView(
                  path: 'README.md',
                  absolutePath: '$repoB/README.md',
                  status: 'M',
                  added: 1,
                  removed: 1,
                ),
              ],
              totalAdded: 1,
              totalRemoved: 1,
            );
        fake.gitDiffs['$repoA:README.md:compare'] = const GitFileDiffView(
          repoRoot: repoA,
          filePath: 'README.md',
          absolutePath: '$repoA/README.md',
          status: 'M',
          scope: 'compare',
          sourceRef: 'feat/a',
          targetRef: 'main',
          compareMode: 'three-dot',
          added: 2,
          removed: 1,
          diff: readmeDiffA,
        );
        fake.gitDiffs['$repoB:README.md:compare'] = const GitFileDiffView(
          repoRoot: repoB,
          filePath: 'README.md',
          absolutePath: '$repoB/README.md',
          status: 'M',
          scope: 'compare',
          sourceRef: 'feat/b',
          targetRef: 'main',
          compareMode: 'three-dot',
          added: 1,
          removed: 1,
          diff: readmeDiffB,
        );
        fake.prStatuses[repoA] = const PrStatusView(
          isGitRepo: true,
          repoRoot: repoA,
          ghAvailable: false,
          ghAuthenticated: false,
          ghNotice: 'gh CLI missing',
        );

        final launched = <Uri>[];
        final conn = await pumpConnectedBloc(fake);
        final theme = buildSystemCjkTheme(dark: false);
        await tester.pumpWidget(
          BlocProvider<ConnectionBloc>.value(
            value: conn,
            child: MaterialApp(
              theme: theme.toApproximateMaterialTheme().copyWith(
                extensions: const [AppVisualTokens.light],
              ),
              home: FTheme(
                data: theme,
                child: Scaffold(
                  body: SizedBox(
                    width: 1020,
                    height: 760,
                    child: GitDiffTab(
                      tab: const RightPanelTab(
                        id: 'diff-multi-1',
                        kind: RightPanelTabKind.diff,
                        ordinal: 1,
                        diffTargets: [
                          GitDiffTarget(
                            key: 'svc-a',
                            label: 'Service A',
                            repoPath: repoA,
                            scope: 'compare',
                            sourceRef: 'feat/a',
                            targetRef: 'main',
                            prUrl: 'https://github.com/acme/service-a/pull/12',
                          ),
                          GitDiffTarget(
                            key: 'svc-b',
                            label: 'Service B',
                            repoPath: repoB,
                            scope: 'compare',
                            sourceRef: 'feat/b',
                            targetRef: 'main',
                          ),
                        ],
                      ),
                      layout: const ShellLayoutState(),
                      gov: const GovernanceState(projects: [projView]),
                      onLaunchUrl: (uri) async {
                        launched.add(uri);
                        return true;
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Compare bar and multi-repo collapsible sections are rendered
        expect(
          find.byKey(const Key('shell.gitDiff.compareBar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.targetRefButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.sourceRefButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.swapRefsButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.compareMode.threeDot')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.compareMode.twoDot')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.repoSection.svc-a')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.repoSection.svc-b')),
          findsOneWidget,
        );

        // Cross-branch read-only hides write buttons & ghNoticeBanner, shows external PR button
        expect(
          find.byKey(const Key('shell.gitDiff.readOnlyCompareBadge')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.commitPushButton')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.createPrButton')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.ghNoticeBanner')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.gitDiff.openExternalPrButton')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.gitDiff.openExternalPrButton')),
        );
        await tester.pumpAndSettle();
        expect(launched, [
          Uri.parse('https://github.com/acme/service-a/pull/12'),
        ]);

        // Add comment on svc-a README.md, switch to svc-b README.md, verify StickyReviewBar repoCount == 2
        await tester.tap(find.byKey(const Key('shell.gitDiff.line.2')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.gitDiff.addComment.2')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.commentEditorField')),
          'Check svc-a README',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.commentAddButton')),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.gitDiff.file.svc-b.README.md')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.gitDiff.line.2')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.gitDiff.addComment.2')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.commentEditorField')),
          'Check svc-b README',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.gitDiff.commentAddButton')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.gitDiff.pendingCommentsSummary')),
          findsOneWidget,
        );
        expect(find.textContaining('2 个仓库'), findsOneWidget);
      },
    );

    testWidgets(
      'UiActionCoordinator.dispatch open_diff handles plural targets and single-repo compare payload',
      (tester) async {
        final conn = await pumpConnectedBloc(FakeTransport());
        final layout = ShellLayoutCubit();
        final dock = RightDockCubit(connection: conn);
        addTearDown(layout.close);
        addTearDown(dock.close);
        late BuildContext captured;

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<ShellLayoutCubit>.value(value: layout),
              BlocProvider<RightDockCubit>.value(value: dock),
            ],
            child: MaterialApp(
              home: Builder(
                builder: (ctx) {
                  captured = ctx;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Multi-repo targets payload
        UiActionCoordinator.dispatch(
          captured,
          const UiActionEvent(
            actionId: 'act-diff-multi',
            at: 1000,
            kind: 'open_diff',
            label: 'Diff · 2 个仓库',
            payload: {
              'planId': 42,
              'ticketId': 'T-9',
              'targets': [
                {
                  'label': 'Service A',
                  'repoPath': repoA,
                  'scope': 'compare',
                  'sourceRef': 'feat/a',
                  'targetRef': 'main',
                },
                {
                  'label': 'Service B',
                  'repoPath': repoB,
                  'scope': 'compare',
                  'sourceRef': 'feat/b',
                  'targetRef': 'main',
                },
              ],
            },
          ),
          sizeClass: WindowSizeClass.expanded,
        );
        final multiTab = dock.state.activeTab;
        expect(multiTab.kind, RightPanelTabKind.diff);
        expect(multiTab.diffTargets, hasLength(2));
        expect(multiTab.diffPlanId, 42);
        expect(multiTab.diffTicketId, 'T-9');

        // 2. Single-repo compare payload synthesizes a GitDiffTarget
        UiActionCoordinator.dispatch(
          captured,
          const UiActionEvent(
            actionId: 'act-diff-single',
            at: 2000,
            kind: 'open_diff',
            payload: {
              'repoPath': repoA,
              'sourceRef': 'feat/single',
              'targetRef': 'main',
              'compareMode': 'two-dot',
            },
          ),
          sizeClass: WindowSizeClass.expanded,
        );
        final singleTab = dock.state.activeTab;
        expect(singleTab.id, isNot(multiTab.id));
        expect(singleTab.diffTargets, hasLength(1));
        expect(singleTab.diffTargets.first.scope, 'compare');
        expect(singleTab.diffTargets.first.sourceRef, 'feat/single');
        expect(singleTab.diffTargets.first.targetRef, 'main');
        expect(singleTab.diffTargets.first.compareMode, 'two-dot');
      },
    );

    testWidgets(
      'GitPrActionBar distinguishes branch diff file count from uncommitted working-tree changes in compare scope',
      (tester) async {
        final theme = buildSystemCjkTheme(dark: false);
        const diffFile = GitChangedFileView(
          path: 'lib/a.dart',
          absolutePath: '$repoA/lib/a.dart',
          status: 'M',
          added: 10,
          removed: 2,
        );

        Widget buildBar(GitStatusView status) {
          return MaterialApp(
            theme: theme.toApproximateMaterialTheme().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            home: FTheme(
              data: theme,
              child: Scaffold(
                body: GitPrActionBar(
                  status: status,
                  prStatus: null,
                  prLoading: false,
                  mutationBusy: false,
                  mutationError: null,
                  mutationNotice: null,
                  workingTreeDirty: status.workingTreeDirty == true,
                  onCommitOrPush: () {},
                  onCreatePr: () {},
                  onOpenPr: () {},
                  onFixChecks: () {},
                  onMergePr: () {},
                  onDismissFeedback: () {},
                ),
              ),
            ),
          );
        }

        // 1. Clean working tree in compare mode on checked-out branch
        await tester.pumpWidget(
          buildBar(
            const GitStatusView(
              isGitRepo: true,
              repoRoot: repoA,
              branch: 'feat/a',
              checkedOutBranch: 'feat/a',
              scope: 'compare',
              sourceRef: 'feat/a',
              targetRef: 'main',
              compareMode: 'three-dot',
              workingTreeDirty: false,
              uncommittedCount: 0,
              files: [diffFile],
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.gitDiff.diffCountBadge')),
          findsOneWidget,
        );
        expect(find.text('1 个差异文件'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.gitDiff.uncommittedBadge')),
          findsNothing,
        );
        expect(find.text('推送'), findsOneWidget);
        expect(find.text('提交并推送'), findsNothing);

        // 2. Dirty working tree with 2 uncommitted changes + 1 diff file
        await tester.pumpWidget(
          buildBar(
            const GitStatusView(
              isGitRepo: true,
              repoRoot: repoA,
              branch: 'feat/a',
              checkedOutBranch: 'feat/a',
              scope: 'compare',
              sourceRef: 'feat/a',
              targetRef: 'main',
              compareMode: 'three-dot',
              workingTreeDirty: true,
              uncommittedCount: 2,
              files: [diffFile],
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('1 个差异文件'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.gitDiff.uncommittedBadge')),
          findsOneWidget,
        );
        expect(find.text('2 个未提交变更'), findsOneWidget);
        expect(find.text('提交并推送'), findsOneWidget);
      },
    );

    test('resolveDiffReviewTarget prioritizes active Plan-originated Diff and Plans view over active Ticket', () {
      const activePlanSummary = PlanSummary(
        id: 42,
        slug: 'slide-anim-fix',
        title: 'Slide Anim Fix',
        summary: '',
        status: PlanStatus.executing,
        initiator: 'alice',
      );
      const completedPlanSummary = PlanSummary(
        id: 99,
        slug: 'old-plan',
        title: 'Old Plan',
        summary: '',
        status: PlanStatus.completed,
        initiator: 'alice',
      );
      const activePlanDetail = PlanDetailView(
        id: 77,
        slug: 'active-detail',
        title: 'Active Detail',
        summary: '',
        bodyMarkdown: '',
        status: PlanStatus.pendingAcceptance,
        initiator: 'alice',
      );
      final activeTicket = TicketSummary(
        id: 'T-1',
        shortName: 'fix-bug',
        phase: TicketPhase.working,
        title: 'Fix bug',
        updatedAt: 1000,
      );

      // 1. Explicit diffPlanId pointing to an active Plan wins over active Ticket even when not viewing Plans
      final explicitPlan = resolveDiffReviewTarget(
        diffPlanId: 42,
        knownPlans: const [activePlanSummary, completedPlanSummary],
        viewingPlans: false,
        activeTicket: activeTicket,
      );
      expect(explicitPlan.kind, DiffReviewTargetKind.plan);
      expect(explicitPlan.planId, 42);
      expect(explicitPlan.label, '发送到计划「Slide Anim Fix」');

      // 2. Active Plan in Plans view wins over a previously selected active Ticket even when diffPlanId is null
      final viewingPlan = resolveDiffReviewTarget(
        activePlanDetail: activePlanDetail,
        viewingPlans: true,
        activeTicket: activeTicket,
      );
      expect(viewingPlan.kind, DiffReviewTargetKind.plan);
      expect(viewingPlan.planId, 77);
      expect(viewingPlan.label, '发送到计划「Active Detail」');

      // 3. Inactive/completed diffPlanId falls through to active Ticket (or workbench if none)
      final inactivePlanWithTicket = resolveDiffReviewTarget(
        diffPlanId: 99,
        knownPlans: const [completedPlanSummary],
        viewingPlans: false,
        activeTicket: activeTicket,
      );
      expect(inactivePlanWithTicket.kind, DiffReviewTargetKind.ticket);
      expect(inactivePlanWithTicket.ticketId, 'T-1');
      expect(inactivePlanWithTicket.label, '发送到任务 fix-bug');

      final inactivePlanNoTicket = resolveDiffReviewTarget(
        diffPlanId: 99,
        knownPlans: const [completedPlanSummary],
        viewingPlans: false,
      );
      expect(inactivePlanNoTicket.kind, DiffReviewTargetKind.workbench);
      expect(inactivePlanNoTicket.label, '插入工作台输入框');

      // 4. Standalone Diff routes to active Ticket when present, else workbench
      final standaloneWithTicket = resolveDiffReviewTarget(
        viewingPlans: false,
        activeTicket: activeTicket,
      );
      expect(standaloneWithTicket.kind, DiffReviewTargetKind.ticket);
      final standaloneEmpty = resolveDiffReviewTarget(viewingPlans: false);
      expect(standaloneEmpty.kind, DiffReviewTargetKind.workbench);
    });
  });

  group('GitDiffTab virtualization, caching, and performance', () {
    String buildLargeDiff(int lineCount) {
      final buf = StringBuffer()
        ..writeln('diff --git a/lib/large_file.dart b/lib/large_file.dart')
        ..writeln('index 1111111..2222222 100644')
        ..writeln('--- a/lib/large_file.dart')
        ..writeln('+++ b/lib/large_file.dart')
        ..writeln('@@ -1,$lineCount +1,$lineCount @@ class LargeWidget {');
      for (var i = 0; i < lineCount; i++) {
        final prefix = switch (i % 4) {
          0 => ' ',
          1 => '-',
          2 => '+',
          _ => ' ',
        };
        buf.writeln(
          '${prefix}final int value$i = computeSomething($i, "sample_string_$i"); // comment $i',
        );
      }
      return buf.toString();
    }

    FakeTransport buildLargeDiffFake({required String diffText}) {
      final fake = FakeTransport(initialProjects: [projView]);
      fake.gitStatuses[projPath] = const GitStatusView(
        isGitRepo: true,
        repoRoot: projPath,
        branch: 'feat/perf',
        files: [
          GitChangedFileView(
            path: 'lib/large_file.dart',
            absolutePath: '$projPath/lib/large_file.dart',
            status: 'M',
            added: 500,
            removed: 500,
            unstaged: true,
          ),
        ],
        totalAdded: 500,
        totalRemoved: 500,
      );
      fake.gitDiffs['lib/large_file.dart'] = GitFileDiffView(
        repoRoot: projPath,
        filePath: 'lib/large_file.dart',
        absolutePath: '$projPath/lib/large_file.dart',
        status: 'M',
        added: 500,
        removed: 500,
        diff: diffText,
      );
      return fake;
    }

    test('CodeHighlightPalette implements value equality and hashCode', () {
      final light1 = CodeHighlightPalette.forBrightness(Brightness.light);
      final light2 = CodeHighlightPalette.forBrightness(Brightness.light);
      final dark = CodeHighlightPalette.forBrightness(Brightness.dark);

      expect(light1, equals(light2));
      expect(light1.hashCode, equals(light2.hashCode));
      expect(light1, isNot(equals(dark)));
    });

    test('GitDiffState pre-indexes comments in O(1) while preserving order and precomputes splitRowsByHunk', () async {
      const c1 = ReviewCommentDraft(
        id: 'c1',
        filePath: 'lib/a.dart',
        startLine: 10,
        endLine: 10,
        side: 'new',
        codeSnippet: '+a',
        body: 'First',
      );
      const c2 = ReviewCommentDraft(
        id: 'c2',
        filePath: 'lib/a.dart',
        startLine: 8,
        endLine: 10,
        side: 'new',
        codeSnippet: '+b',
        body: 'Second',
      );
      const c3 = ReviewCommentDraft(
        id: 'c3',
        filePath: 'lib/a.dart',
        startLine: 10,
        endLine: 10,
        side: 'old',
        codeSnippet: '-c',
        body: 'Old side',
      );
      const c4 = ReviewCommentDraft(
        id: 'c4',
        filePath: 'lib/b.dart',
        startLine: 2,
        endLine: 2,
        side: 'new',
        codeSnippet: '+d',
        body: 'Other file',
      );

      final hunks = parseUnifiedDiff(_sampleDiff);
      final state = GitDiffState(
        hunks: hunks,
        reviewComments: const [c1, c2, c3, c4],
      );

      expect(state.reviewCommentFileCount, 2);
      expect(state.commentsForFile('lib/a.dart'), [c1, c2, c3]);
      expect(state.commentsForFile('lib/b.dart'), [c4]);
      expect(state.commentsForFile('lib/missing.dart'), isEmpty);
      expect(state.commentsForLine('lib/a.dart', lineNumber: 10, side: 'new'), [
        c1,
        c2,
      ]);
      expect(state.commentsForLine('lib/a.dart', lineNumber: 10, side: 'old'), [
        c3,
      ]);
      expect(
        state.commentsForLine('lib/a.dart', lineNumber: 99, side: 'new'),
        isEmpty,
      );
      expect(state.splitRowsByHunk, hasLength(1));
      expect(state.splitRowsByHunk.first, buildSplitDiffRows(hunks.first));

      // copyWith without changing reviewComments or hunks preserves indexes
      final selected = state.copyWith(
        selectionStartIndex: 1,
        selectionEndIndex: 2,
      );
      expect(
        identical(selected.splitRowsByHunk, state.splitRowsByHunk),
        isTrue,
      );
      expect(
        selected.commentsForLine('lib/a.dart', lineNumber: 10, side: 'new'),
        [c1, c2],
      );
    });

    testWidgets(
      'virtualizes 2,000-line diff in unified and split modes without IntrinsicWidth or IntrinsicHeight',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = buildLargeDiffFake(diffText: buildLargeDiff(2000));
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

        var unifiedLinesBuilt = 0;
        final theme = buildSystemCjkTheme(dark: false);
        await tester.pumpWidget(
          BlocProvider<ConnectionBloc>.value(
            value: conn,
            child: MaterialApp(
              theme: theme.toApproximateMaterialTheme().copyWith(
                extensions: const [AppVisualTokens.light],
              ),
              home: FTheme(
                data: theme,
                child: Scaffold(
                  body: SizedBox(
                    width: 960,
                    height: 700,
                    child: GitDiffTab(
                      tab: const RightPanelTab(
                        id: 'diff-virt',
                        kind: RightPanelTabKind.diff,
                        rootPath: projPath,
                        projectName: 'superagent',
                        ordinal: 1,
                      ),
                      layout: const ShellLayoutState(),
                      gov: const GovernanceState(projects: [projView]),
                      onDiffLineBuilt: () => unifiedLinesBuilt++,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Unified mode: only visible viewport + cacheExtent lines are built
        expect(
          find.byKey(const Key('shell.gitDiff.unifiedScroll')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.gitDiff.line.0')), findsOneWidget);
        expect(find.byKey(const Key('shell.gitDiff.line.1999')), findsNothing);
        expect(unifiedLinesBuilt, greaterThan(0));
        expect(unifiedLinesBuilt, lessThan(150));
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.gitDiff.diffPane')),
            matching: find.byType(IntrinsicWidth),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.gitDiff.diffPane')),
            matching: find.byType(IntrinsicHeight),
          ),
          findsNothing,
        );

        // Switch to split mode and verify virtualization + zero IntrinsicHeight
        unifiedLinesBuilt = 0;
        await tester.tap(find.byKey(const Key('shell.gitDiff.mode.split')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.gitDiff.splitScroll')),
          findsOneWidget,
        );
        expect(unifiedLinesBuilt, greaterThan(0));
        expect(unifiedLinesBuilt, lessThan(150));
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.gitDiff.diffPane')),
            matching: find.byType(IntrinsicHeight),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.gitDiff.diffPane')),
            matching: find.byType(IntrinsicWidth),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'unified mode re-measures width for wide CJK lines and font-size changes without overflow',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const cjkDiff = '''diff --git a/lib/cjk.dart b/lib/cjk.dart
index 1111111..2222222 100644
--- a/lib/cjk.dart
+++ b/lib/cjk.dart
@@ -1,2 +1,2 @@
 final short = 1;
+final message = "这是一段非常非常长的中文宽字符测试文本用于验证统一差异视图在字体变化时不会发生水平截断或者溢出";
''';
        final fake = FakeTransport(initialProjects: [projView]);
        fake.gitStatuses[projPath] = const GitStatusView(
          isGitRepo: true,
          repoRoot: projPath,
          branch: 'feat/cjk',
          files: [
            GitChangedFileView(
              path: 'lib/cjk.dart',
              absolutePath: '$projPath/lib/cjk.dart',
              status: 'M',
              added: 1,
              removed: 0,
            ),
          ],
          totalAdded: 1,
          totalRemoved: 0,
        );
        fake.gitDiffs['lib/cjk.dart'] = const GitFileDiffView(
          repoRoot: projPath,
          filePath: 'lib/cjk.dart',
          absolutePath: '$projPath/lib/cjk.dart',
          status: 'M',
          added: 1,
          removed: 0,
          diff: cjkDiff,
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

        final theme = buildSystemCjkTheme(dark: false);
        Widget buildTree(double fontSize) {
          return BlocProvider<ConnectionBloc>.value(
            value: conn,
            child: MaterialApp(
              theme: theme.toApproximateMaterialTheme().copyWith(
                extensions: const [AppVisualTokens.light],
              ),
              home: FTheme(
                data: theme,
                child: Scaffold(
                  body: SizedBox(
                    width: 680,
                    height: 500,
                    child: GitDiffTab(
                      tab: const RightPanelTab(
                        id: 'diff-cjk',
                        kind: RightPanelTabKind.diff,
                        rootPath: projPath,
                        projectName: 'superagent',
                        ordinal: 1,
                      ),
                      layout: ShellLayoutState(monoFontSize: fontSize),
                      gov: const GovernanceState(projects: [projView]),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(buildTree(12.0));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final widthSmall = tester
            .getSize(find.byKey(const Key('shell.gitDiff.unifiedScroll')))
            .width;

        await tester.pumpWidget(buildTree(20.0));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final widthLarge = tester
            .getSize(find.byKey(const Key('shell.gitDiff.unifiedScroll')))
            .width;

        expect(widthLarge, greaterThan(widthSmall));
      },
    );

    testWidgets(
      'unrelated TicketDetailBloc and ConnectionBloc updates trigger zero diff list rebuilds',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = buildLargeDiffFake(diffText: _sampleDiff);
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final ticketDetail = TicketDetailBloc(connection: conn, board: board);
        addTearDown(() async {
          await ticketDetail.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        var diffLineBuilds = 0;
        final theme = buildSystemCjkTheme(dark: false);
        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<TicketDetailBloc>.value(value: ticketDetail),
            ],
            child: MaterialApp(
              theme: theme.toApproximateMaterialTheme().copyWith(
                extensions: const [AppVisualTokens.light],
              ),
              home: FTheme(
                data: theme,
                child: Scaffold(
                  body: SizedBox(
                    width: 960,
                    height: 700,
                    child: GitDiffTab(
                      tab: const RightPanelTab(
                        id: 'diff-iso',
                        kind: RightPanelTabKind.diff,
                        rootPath: projPath,
                        projectName: 'superagent',
                        ordinal: 1,
                      ),
                      layout: const ShellLayoutState(),
                      gov: const GovernanceState(projects: [projView]),
                      onDiffLineBuilt: () => diffLineBuilds++,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(diffLineBuilds, greaterThan(0));

        final baselineBuilds = diffLineBuilds;

        // Emit unrelated ConnectionBloc state changes (admin flag unchanged)
        conn.add(const ConnectionErrorReported('transient warning 1'));
        await tester.pump();
        conn.add(const ConnectionErrorReported('transient warning 2'));
        await tester.pump();

        // Emit unrelated TicketDetailBloc state changes (reviewTargetLabel unchanged)
        ticketDetail.add(const TicketDetailPolled());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));

        expect(diffLineBuilds, equals(baselineBuilds));
      },
    );

    testWidgets(
      'hovering a diff line toggles _GutterAddCommentButton without re-invoking highlightCodeLine',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = buildLargeDiffFake(diffText: _sampleDiff);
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

        var highlightCalls = 0;
        List<TextSpan> countingHighlight(
          String line, {
          required String language,
          required TextStyle baseStyle,
          required CodeHighlightPalette palette,
        }) {
          highlightCalls++;
          return highlightCodeLine(
            line,
            language: language,
            baseStyle: baseStyle,
            palette: palette,
          );
        }

        final theme = buildSystemCjkTheme(dark: false);
        await tester.pumpWidget(
          BlocProvider<ConnectionBloc>.value(
            value: conn,
            child: MaterialApp(
              theme: theme.toApproximateMaterialTheme().copyWith(
                extensions: const [AppVisualTokens.light],
              ),
              home: FTheme(
                data: theme,
                child: Scaffold(
                  body: SizedBox(
                    width: 960,
                    height: 700,
                    child: GitDiffTab(
                      tab: const RightPanelTab(
                        id: 'diff-hover',
                        kind: RightPanelTabKind.diff,
                        rootPath: projPath,
                        projectName: 'superagent',
                        ordinal: 1,
                      ),
                      layout: const ShellLayoutState(),
                      gov: const GovernanceState(projects: [projView]),
                      highlightLine: countingHighlight,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(highlightCalls, greaterThan(0));
        final callsAfterInitial = highlightCalls;

        // Hover unified line 2 -> gutter button appears, zero extra highlight calls
        final line2 = find.byKey(const Key('shell.gitDiff.line.2'));
        expect(
          find.byKey(const Key('shell.gitDiff.addComment.2')),
          findsNothing,
        );

        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);

        final hoverPos = tester.getTopLeft(line2) + const Offset(20, 10);
        await gesture.moveTo(hoverPos);
        await tester.pump();
        expect(
          find.byKey(const Key('shell.gitDiff.addComment.2')),
          findsOneWidget,
        );
        expect(highlightCalls, equals(callsAfterInitial));

        // Move pointer away -> gutter button disappears, zero extra highlight calls
        await gesture.moveTo(const Offset(1, 1));
        await tester.pump();
        expect(
          find.byKey(const Key('shell.gitDiff.addComment.2')),
          findsNothing,
        );
        expect(highlightCalls, equals(callsAfterInitial));

        // Selecting line 2 reuses cached highlight spans
        await tester.tapAt(hoverPos);
        await tester.pump();
        expect(highlightCalls, equals(callsAfterInitial));

        // Switching to split mode on the same diff also reuses cached spans
        await tester.tap(find.byKey(const Key('shell.gitDiff.mode.split')));
        await tester.pumpAndSettle();
        expect(highlightCalls, equals(callsAfterInitial));
      },
    );

    testWidgets(
      'benchmark: 2,000-line diff with 50 inline comments stays under 16ms per selection and hover',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = buildLargeDiffFake(diffText: buildLargeDiff(2000));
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

        final theme = buildSystemCjkTheme(dark: false);
        final swInitial = Stopwatch()..start();
        await tester.pumpWidget(
          BlocProvider<ConnectionBloc>.value(
            value: conn,
            child: MaterialApp(
              theme: theme.toApproximateMaterialTheme().copyWith(
                extensions: const [AppVisualTokens.light],
              ),
              home: FTheme(
                data: theme,
                child: Scaffold(
                  body: SizedBox(
                    width: 960,
                    height: 700,
                    child: GitDiffTab(
                      tab: const RightPanelTab(
                        id: 'diff-bench',
                        kind: RightPanelTabKind.diff,
                        rootPath: projPath,
                        projectName: 'superagent',
                        ordinal: 1,
                      ),
                      layout: const ShellLayoutState(),
                      gov: const GovernanceState(projects: [projView]),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        swInitial.stop();

        final cubit = BlocProvider.of<GitDiffCubit>(
          tester.element(find.byKey(const Key('shell.gitDiff.root'))),
        );
        for (var i = 0; i < 50; i++) {
          cubit.addReviewComment(
            filePath: 'lib/large_file.dart',
            startLine: (i + 1) * 20,
            side: 'new',
            codeSnippet: '+line',
            body: 'Review comment #$i',
          );
        }
        await tester.pumpAndSettle();

        // Warm up JIT and layout caches before measuring interaction latencies
        for (var i = 0; i < 5; i++) {
          cubit.toggleLineSelection(2);
          await tester.pump();
        }

        // Measure 10 line selection toggle frames
        const selectIterations = 10;
        final swSelect = Stopwatch()..start();
        for (var i = 0; i < selectIterations; i++) {
          cubit.toggleLineSelection(2);
          await tester.pump();
        }
        swSelect.stop();
        final avgSelectMs =
            swSelect.elapsedMicroseconds / selectIterations / 1000;

        // Measure 20 hover transitions on line 3
        final line3 = find.byKey(const Key('shell.gitDiff.line.3'));
        final line3Point = tester.getTopLeft(line3) + const Offset(20, 10);
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);

        // Warm up hover gesture path
        await gesture.moveTo(line3Point);
        await tester.pump();
        await gesture.moveTo(const Offset(1, 1));
        await tester.pump();

        final swHover = Stopwatch()..start();
        for (var i = 0; i < 20; i++) {
          await gesture.moveTo(i.isEven ? line3Point : const Offset(1, 1));
          await tester.pump();
        }
        swHover.stop();

        final avgHoverMs = swHover.elapsedMicroseconds / 20 / 1000;
        // ignore: avoid_print
        print(
          'POST_FIX_UNIFIED: initial=${swInitial.elapsedMilliseconds}ms, '
          'select10_avg=${avgSelectMs.toStringAsFixed(2)}ms/toggle, '
          'hover20_total=${swHover.elapsedMilliseconds}ms '
          '(avg=${avgHoverMs.toStringAsFixed(2)}ms/hover)',
        );

        expect(avgSelectMs, lessThan(16));
        expect(avgHoverMs, lessThan(16));
      },
    );
  });
}
