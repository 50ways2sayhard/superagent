import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_material_theme.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/core/widgets/layout_primitives.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/file_browser/ui/file_browser_tab.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';

import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';
import 'support/gestures.dart';

/// Regression tests for the Right Dock file browser security/UX fixes:
///
/// 1. Root boundary clamping: breadcrumbs, the `.. 上一级` parent row and
///    `_navigateTo` must never let a user climb above the explicit root
///    boundary (project root for members, the resolved home for admin `~`).
/// 2. `FContextMenu` right-click menu on file rows: 引用到会话 / 复制路径 /
///    复制文件名 with correct path + project attribution.
/// 3. Selected text in the code preview → 引用 chain: the composer draft must
///    keep the mention token line OUTSIDE the markdown quote block. Verified
///    against `src/hub/mentions.ts`: `extractFileMentions` scans every `@`
///    not preceded by `[A-Za-z0-9._-]` with no markdown-quote awareness, so
///    a `> `-prefixed token would technically still parse — the separation is
///    what keeps the attachment an instruction and the excerpt pure evidence
///    (and keeps the draft honest about which `@file:` tokens are deliberate).
void main() {
  const projPath = '/Users/alice/Documents/projects/superagent';
  const projView = ProjectView(
    name: 'superagent',
    kind: 'local',
    path: projPath,
  );

  Future<(ConnectionBloc, ShellLayoutCubit, RightDockCubit)> pumpShell(
    WidgetTester tester, {
    FakeTransport? fake,
  }) async {
    final transport = fake ?? FakeTransport();
    final bloc = ConnectionBloc(
      clientFactory: ({required baseUrl, required token}) => transport,
    );
    final layout = ShellLayoutCubit();
    late RightDockCubit dock;
    tester.view.physicalSize = const Size(1280, 800);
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
    // The right inspector starts collapsed by default; the file browser lives
    // inside it, so open it before driving any dock interactions.
    layout.openInspector();
    await tester.pumpAndSettle();
    return (bloc, layout, dock);
  }

  Future<void> openFilesTabViaMenu(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('shell.rightDock.add.files')));
    await tester.pumpAndSettle();
  }

  /// Ordered clickable segment labels inside the breadcrumb row, e.g.
  /// `['superagent', 'src']`. Separators and the parent-arrow InkWell (which
  /// holds an icon, not text) are excluded, so an unclamped breadcrumb
  /// exposing `/`, `Users` or other out-of-boundary ancestors fails the
  /// exact-match assertion.
  List<String?> breadcrumbLabels(WidgetTester tester) {
    final breadcrumb = find.byKey(const Key('shell.fileBrowser.breadcrumb'));
    final labels = <String?>[];
    for (final chip in tester.widgetList<CompactInteractiveChip>(
      find.descendant(
        of: breadcrumb,
        matching: find.byType(CompactInteractiveChip),
      ),
    )) {
      final texts = tester.widgetList<Text>(
        find.descendant(of: find.byWidget(chip), matching: find.byType(Text)),
      );
      if (texts.isNotEmpty) labels.add(texts.first.data);
    }
    return labels;
  }

  /// Every directory the browser asked the Hub to list, in request order.
  List<String> requestedListings(FakeTransport fake) {
    return fake.calls
        .where((c) => c.startsWith('fsEntries:'))
        .map((c) => c.substring('fsEntries:'.length).split(':').first)
        .toList();
  }

  String composerText(WidgetTester tester) {
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const Key('shell.composerField')),
        matching: find.byType(EditableText),
      ),
    );
    return editable.controller.text;
  }

  group('file browser root boundary clamping', () {
    testWidgets(
      'non-admin browsing a project cannot climb above the project root',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'bob', admin: false),
          initialProjects: const [projView],
        );
        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        // At the project root the breadcrumb is exactly the clamped boundary
        // segment — no '/', 'Users', 'alice', 'Documents' or 'projects'
        // ancestors — and there is no parent row to climb with.
        expect(find.byKey(const Key('shell.fileBrowser.list')), findsOneWidget);
        expect(breadcrumbLabels(tester), ['superagent']);
        expect(
          find.byKey(const Key('shell.fileBrowser.parentRow')),
          findsNothing,
        );

        // Drill into src/: breadcrumb gains exactly one segment; the parent
        // row appears because the parent is still inside the boundary.
        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.src')));
        await tester.pumpAndSettle();
        expect(breadcrumbLabels(tester), ['superagent', 'src']);
        expect(
          find.byKey(const Key('shell.fileBrowser.parentRow')),
          findsOneWidget,
        );
        expect(find.text('.. 上一级'), findsOneWidget);

        // No out-of-boundary ancestor ever appears in the breadcrumb.
        final breadcrumb = find.byKey(
          const Key('shell.fileBrowser.breadcrumb'),
        );
        for (final ancestor in ['Users', 'alice', 'Documents', 'projects']) {
          expect(
            find.descendant(of: breadcrumb, matching: find.text(ancestor)),
            findsNothing,
            reason:
                'breadcrumb must not expose out-of-boundary ancestor '
                '$ancestor',
          );
        }

        // Climb back with the parent row: at the project root the row is
        // gone — `_effectiveParent` is null because the real parent
        // (/Users/alice/Documents/projects) lies outside the boundary.
        await tester.tap(find.byKey(const Key('shell.fileBrowser.parentRow')));
        await tester.pumpAndSettle();
        expect(breadcrumbLabels(tester), ['superagent']);
        expect(
          find.byKey(const Key('shell.fileBrowser.parentRow')),
          findsNothing,
        );

        // The server was never asked to list anything outside the boundary.
        for (final dir in requestedListings(fake)) {
          expect(
            dir == projPath || dir.startsWith('$projPath/'),
            isTrue,
            reason: 'fs/entries must stay inside the project root, got $dir',
          );
        }
      },
    );

    testWidgets(
      'admin browsing ~ is clamped inside the resolved home directory',
      (tester) async {
        final fake = FakeTransport(initialProjects: const [projView]);
        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        // Switch to the home root through the root selector.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.rootSelector')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.fileBrowser.root.home')));
        await tester.pumpAndSettle();

        // At '~' the parent row must not exist: the real parent /Users lies
        // outside the resolved home boundary. Before the clamp this row let
        // the user climb to /Users and then / — the escape being tested here.
        expect(
          find.byKey(const Key('shell.fileBrowser.parentRow')),
          findsNothing,
        );
        expect(breadcrumbLabels(tester), ['~']);
        expect(
          find.byKey(const Key('shell.fileBrowser.dir.Documents')),
          findsOneWidget,
        );

        // Drill into Documents: breadcrumb is rooted at the home boundary —
        // no '/' root segment, no 'Users' ancestor.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.dir.Documents')),
        );
        await tester.pumpAndSettle();
        expect(breadcrumbLabels(tester), ['alice', 'Documents']);
        expect(
          find.byKey(const Key('shell.fileBrowser.parentRow')),
          findsOneWidget,
        );
        final breadcrumb = find.byKey(
          const Key('shell.fileBrowser.breadcrumb'),
        );
        expect(
          find.descendant(of: breadcrumb, matching: find.text('Users')),
          findsNothing,
        );

        // The parent row leads back to the boundary itself, then disappears.
        await tester.tap(find.byKey(const Key('shell.fileBrowser.parentRow')));
        await tester.pumpAndSettle();
        expect(breadcrumbLabels(tester), ['alice']);
        expect(
          find.byKey(const Key('shell.fileBrowser.parentRow')),
          findsNothing,
        );

        // Neither '/Users' nor '/' was ever listed — navigation above the
        // home boundary is refused client-side before any request is made.
        final listings = requestedListings(fake);
        expect(listings, isNot(contains('/Users')));
        expect(listings, isNot(contains('/')));
      },
    );

    testWidgets(
      'non-admin with a stale out-of-project rootPath is clamped back to the first local project',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'bob', admin: false),
          initialProjects: const [projView],
        );
        final (_, _, dock) = await pumpShell(tester, fake: fake);

        // Dirty tab data: the persisted root points outside every project.
        dock.openFilesTab(rootPath: '/Users');
        await tester.pumpAndSettle();

        // The browser must not reopen outside a member-readable project
        // root: it clamps to the first local project instead.
        expect(find.byKey(const Key('shell.fileBrowser.list')), findsOneWidget);
        expect(breadcrumbLabels(tester), ['superagent']);
        expect(
          find.byKey(const Key('shell.fileBrowser.dir.src')),
          findsOneWidget,
        );
        expect(requestedListings(fake), isNot(contains('/Users')));
        for (final dir in requestedListings(fake)) {
          expect(
            dir == projPath || dir.startsWith('$projPath/'),
            isTrue,
            reason: 'fs/entries must stay inside the project root, got $dir',
          );
        }
      },
    );

    testWidgets(
      'non-admin with a stale rootPath and no local projects gets the empty state and no fs traffic',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'bob', admin: false),
          initialProjects: const [],
        );
        final (_, _, dock) = await pumpShell(tester, fake: fake);

        dock.openFilesTab(rootPath: '/etc');
        await tester.pumpAndSettle();

        expect(find.textContaining('尚未配置本地项目'), findsOneWidget);
        expect(find.byKey(const Key('shell.fileBrowser.list')), findsNothing);
        expect(requestedListings(fake), isEmpty);
      },
    );
  });

  group('file browser context menu', () {
    testWidgets(
      'right-clicking a file row shows 引用到会话/复制路径/复制文件名 and quoting inserts the project mention',
      (tester) async {
        // FContextMenu only arms secondary-button activation on desktop
        // platforms; tests default to Android (touch) without this override.
        // It must be restored before the test body ends because flutter_test
        // verifies debug overrides before running addTearDown callbacks.
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        final fake = FakeTransport(initialProjects: const [projView]);
        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        expect(
          find.byKey(const Key('shell.fileBrowser.file.README.md')),
          findsOneWidget,
        );
        await rightClickOn(
          tester,
          tester.getCenter(
            find.byKey(const Key('shell.fileBrowser.file.README.md')),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(
            const Key('shell.fileBrowser.contextMenu.mention.README.md'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('shell.fileBrowser.contextMenu.copyPath.README.md'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('shell.fileBrowser.contextMenu.copyName.README.md'),
          ),
          findsOneWidget,
        );
        expect(find.text('引用到会话'), findsOneWidget);
        expect(find.text('复制路径'), findsOneWidget);
        expect(find.text('复制文件名'), findsOneWidget);

        // 引用到会话 must hand the entry path plus the owning project name to
        // the shell callback — visible end-to-end as a project-scoped mention
        // with the project-RELATIVE path in the composer draft.
        await tester.tap(
          find.byKey(
            const Key('shell.fileBrowser.contextMenu.mention.README.md'),
          ),
        );
        await tester.pumpAndSettle();
        expect(composerText(tester), contains('@superagent @file:README.md'));

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'right-clicking a file inside src attributes the nested project-relative path',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        final fake = FakeTransport(initialProjects: const [projView]);
        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.src')));
        await tester.pumpAndSettle();
        await rightClickOn(
          tester,
          tester.getCenter(
            find.byKey(const Key('shell.fileBrowser.file.hub.ts')),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.contextMenu.mention.hub.ts')),
        );
        await tester.pumpAndSettle();
        expect(composerText(tester), contains('@superagent @file:src/hub.ts'));

        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'wide tree mode keeps the clamped breadcrumb and the file-row context menu',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        final fake = FakeTransport(initialProjects: const [projView]);
        final (_, layout, _) = await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        // Widen the window so the wide dock crosses the 540px file-browser
        // breakpoint and switches from drill-down to tree+preview.
        tester.view.physicalSize = const Size(2000, 800);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.rightDock.wideToggleButton')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.rightInspectorWide, isTrue);
        expect(find.byKey(const Key('shell.fileBrowser.tree')), findsOneWidget);

        // The navbar breadcrumb is shared by both layouts and stays clamped.
        expect(breadcrumbLabels(tester), ['superagent']);
        expect(
          find.byKey(const Key('shell.fileBrowser.parentRow')),
          findsNothing,
        );

        // Tree file rows are built by a different code path than drill rows
        // (_buildFileRow); the context menu must wrap them as well.
        await rightClickOn(
          tester,
          tester.getCenter(
            find.byKey(const Key('shell.fileBrowser.file.README.md')),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('引用到会话'), findsOneWidget);
        await tester.tap(
          find.byKey(
            const Key('shell.fileBrowser.contextMenu.mention.README.md'),
          ),
        );
        await tester.pumpAndSettle();
        expect(composerText(tester), contains('@superagent @file:README.md'));

        debugDefaultTargetPlatformOverride = null;
      },
    );
  });

  group('file preview quote chain', () {
    testWidgets(
      'quoting selected code text inserts mention line outside the quote block',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        const content =
            'aaaaaaaaaaaaaaaaaaaa bbbbbbbbbbbbbbbbbbbb\n'
            'cccccccccccccccccccc dddddddddddddddddddd\n';
        final fake = FakeTransport(initialProjects: const [projView]);
        fake.onReadFile = (path) {
          if (path == '$projPath/src/hub.ts') {
            return const FsFilePreviewView(
              path: '$projPath/src/hub.ts',
              name: 'hub.ts',
              sizeBytes: 128,
              kind: 'text',
              encoding: 'utf8',
              content: content,
            );
          }
          throw const SuperAgentApiException(400, 'file not found');
        };
        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        // Drill into src/ and open hub.ts: the preview renders the code view
        // (a .ts file is never markdown-rendered).
        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.src')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.file.hub.ts')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.fileBrowser.codeView')),
          findsOneWidget,
        );

        // macOS right-click selects the word under the cursor before opening
        // the selection toolbar. The click lands inside the long leading
        // word of line 1, so the selection is deterministic regardless of
        // test-font glyph metrics.
        final lineText = find.textContaining(
          'aaaaaaaaaaaaaaaaaaaa',
          findRichText: true,
        );
        expect(lineText, findsOneWidget);
        await rightClickOn(
          tester,
          tester.getTopLeft(lineText) + const Offset(6, 4),
        );
        await tester.pumpAndSettle();

        expect(find.text('引用'), findsOneWidget);
        await tester.tap(find.text('引用'));
        await tester.pumpAndSettle();

        // The chain: QuoteIntentScope → onQuoteFromFile → _quoteFromFile →
        // insertFileQuote. Format contract (verified against the extraction
        // logic in src/hub/mentions.ts, which scans every `@` not preceded
        // by a word char with no quote awareness):
        //  - line 0 is the bare mention tokens, project-scoped and
        //    project-relative, WITHOUT a `> ` prefix — it is an attachment
        //    instruction, not quoted evidence;
        //  - the excerpt lines each carry the `> ` markdown quote prefix.
        final text = composerText(tester);
        final lines = text.split('\n');
        expect(lines[0], '@superagent @file:src/hub.ts');
        expect(lines[0].startsWith('>'), isFalse);
        expect(lines[1], isEmpty);
        expect(lines[2], '> aaaaaaaaaaaaaaaaaaaa');
        expect(lines[2].startsWith('> '), isTrue);

        debugDefaultTargetPlatformOverride = null;
      },
    );

    /// Drives the shared cross-line drag scenario in both wrap modes: opens
    /// hub.ts in the code preview, drags from mid line 1 to mid line 3, and
    /// quotes through the floating chip. The composer assertion is exact —
    /// the excerpt must be newline-joined per source line with no line
    /// numbers. Lines are long enough to soft-wrap in the narrow preview in
    /// wrap mode, so the two variants exercise genuinely different row
    /// geometry.
    Future<void> runDragQuoteScenario(
      WidgetTester tester, {
      required bool wrap,
    }) async {
      const line1 = 'aaaaaaaaaaaaaaaaaaaa bbbbbbbbbbbbbbbbbbbb';
      const line2 = 'cccccccccccccccccccc dddddddddddddddddddd';
      const line3 = 'eeeeeeeeeeeeeeeeeeee ffffffffffffffffffff';
      const line4 = 'gggggggggggggggggggg hhhhhhhhhhhhhhhhhhhh';
      const content = '$line1\n$line2\n$line3\n$line4\n';
      final fake = FakeTransport(initialProjects: const [projView]);
      fake.onReadFile = (path) {
        if (path == '$projPath/src/hub.ts') {
          return const FsFilePreviewView(
            path: '$projPath/src/hub.ts',
            name: 'hub.ts',
            sizeBytes: 128,
            kind: 'text',
            encoding: 'utf8',
            content: content,
          );
        }
        throw const SuperAgentApiException(400, 'file not found');
      };
      await pumpShell(tester, fake: fake);
      await openFilesTabViaMenu(tester);

      await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.src')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.fileBrowser.file.hub.ts')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.fileBrowser.codeView')),
        findsOneWidget,
      );
      if (!wrap) {
        // The wrap toggle lives in the header's overflow (⋯) menu.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.moreActions')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.fileBrowser.wrapToggle')));
        await tester.pumpAndSettle();
      }

      // Resolve exact glyph boxes through the RenderParagraph so the drag
      // endpoints land at deterministic caret positions regardless of
      // test-font glyph metrics: the left half of a glyph box snaps the
      // caret before that character, the right half after it. Dragging at
      // the 1/4 point of line1[10] therefore starts the selection exactly
      // before character 10; ending at the 3/4 point of line3[15] ends it
      // exactly after character 15.
      Offset charPoint(Finder finder, int charIndex, double fraction) {
        final paragraph = tester.renderObject<RenderParagraph>(finder);
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: charIndex, extentOffset: charIndex + 1),
        );
        expect(boxes, isNotEmpty);
        final box = boxes.first;
        return paragraph.localToGlobal(
          Offset(
            box.left + (box.right - box.left) * fraction,
            (box.top + box.bottom) / 2,
          ),
        );
      }

      final line1Finder = find.textContaining(line1, findRichText: true);
      final line3Finder = find.textContaining(line3, findRichText: true);
      expect(line1Finder, findsOneWidget);
      expect(line3Finder, findsOneWidget);

      final start = charPoint(line1Finder, 10, 0.25);
      final end = charPoint(line3Finder, 15, 0.75);
      final gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveTo(end);
      await tester.pump();
      await gesture.up();
      await tester.pump();
      await tester.pump();

      // The floating 引用 chip appears above the finalized drag selection.
      expect(find.text('引用'), findsOneWidget);
      await tester.tap(find.text('引用'));
      await tester.pumpAndSettle();

      // Exact contract:
      //  - the mention line stays outside the quote block;
      //  - line numbers never leak into the excerpt (the gutter is not
      //    selectable): no quote line is a bare digit, and no line carries
      //    a glued digit prefix from the gutter of the covered rows;
      //  - the cross-line selection is newline-joined, one visual source
      //    line per quote line, in order — line 1 as the suffix fragment
      //    from character 10, line 2 complete, line 3 as the prefix
      //    fragment up to character 15.
      expect(
        composerText(tester),
        '@superagent @file:src/hub.ts\n'
        '\n'
        '> ${line1.substring(10)}\n'
        '> $line2\n'
        '> ${line3.substring(0, 16)}\n',
      );
    }

    testWidgets(
      'drag-selecting across code lines quotes newline-separated source lines without line numbers',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        await runDragQuoteScenario(tester, wrap: true);
        debugDefaultTargetPlatformOverride = null;
      },
    );

    testWidgets(
      'drag-selecting across code lines in nowrap mode quotes the same newline-separated lines',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        await runDragQuoteScenario(tester, wrap: false);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  });

  group('file browser search', () {
    FakeTransport buildSearchTransport() {
      final fake = FakeTransport(initialProjects: const [projView]);
      fake.onReadFile = (path) {
        if (path == '$projPath/src/hub.ts') {
          return const FsFilePreviewView(
            path: '$projPath/src/hub.ts',
            name: 'hub.ts',
            sizeBytes: 64,
            kind: 'text',
            encoding: 'utf8',
            content: 'export const hubReady = true;\n',
          );
        }
        if (path == '$projPath/README.md') {
          return const FsFilePreviewView(
            path: '$projPath/README.md',
            name: 'README.md',
            sizeBytes: 48,
            kind: 'text',
            encoding: 'utf8',
            content: '# SuperAgent\n\nProject overview.\n',
          );
        }
        throw const SuperAgentApiException(400, 'file not found');
      };
      return fake;
    }

    testWidgets(
      'wide mode search shows results in left pane and clicking a hit opens file preview',
      (tester) async {
        final fake = buildSearchTransport();
        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        tester.view.physicalSize = const Size(2000, 800);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.rightDock.wideToggleButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.fileBrowser.tree')), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('shell.fileBrowser.searchField')),
          'hub',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.searchResults')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.searchHit.src/hub.ts')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.searchHit.src/hub.ts')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.previewPane')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.codeView')),
          findsOneWidget,
        );
        expect(
          find.textContaining('hubReady', findRichText: true),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.searchResults')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.clearSearch')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.fileBrowser.tree')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.fileBrowser.codeView')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'narrow mode search works while previewing a file and re-selecting the cached file reopens preview',
      (tester) async {
        final fake = buildSearchTransport();
        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.file.README.md')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.fileBrowser.previewPane')),
          findsOneWidget,
        );

        // Searching while already previewing a file switches to search results.
        await tester.enterText(
          find.byKey(const Key('shell.fileBrowser.searchField')),
          'hub',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.searchResults')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.searchHit.src/hub.ts')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.searchHit.src/hub.ts')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.codeView')),
          findsOneWidget,
        );
        expect(
          find.textContaining('hubReady', findRichText: true),
          findsOneWidget,
        );

        // Editing search while previewing hub.ts shows results again, and
        // tapping the already-cached hub.ts hit exits search back to preview.
        await tester.enterText(
          find.byKey(const Key('shell.fileBrowser.searchField')),
          'hub.t',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.searchResults')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.searchHit.src/hub.ts')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.codeView')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.fileBrowser.backToList')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.fileBrowser.searchResults')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.clearSearch')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.fileBrowser.list')), findsOneWidget);
      },
    );

    testWidgets(
      'moving caret inside search field while previewing a file in narrow mode keeps preview open and skips redundant search RPCs',
      (tester) async {
        final fake = buildSearchTransport();
        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        // Search and open src/hub.ts preview in narrow single-pane mode.
        await tester.enterText(
          find.byKey(const Key('shell.fileBrowser.searchField')),
          'hub',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.fileBrowser.searchHit.src/hub.ts')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.searchHit.src/hub.ts')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.fileBrowser.codeView')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.searchResults')),
          findsNothing,
        );

        expect(
          fake.calls.where((c) => c.startsWith('searchFiles:')),
          isNotEmpty,
        );
        fake.calls.clear();

        // Click inside the search field and move the caret without changing text.
        final searchField = find.byKey(
          const Key('shell.fileBrowser.searchField'),
        );
        await tester.tap(searchField);
        await tester.pump();
        final editable = tester.widget<EditableText>(
          find.descendant(of: searchField, matching: find.byType(EditableText)),
        );
        editable.controller.selection = const TextSelection.collapsed(
          offset: 1,
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        // Preview must remain visible and no redundant searchFiles RPC should fire.
        expect(
          find.byKey(const Key('shell.fileBrowser.codeView')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.searchResults')),
          findsNothing,
        );
        expect(fake.calls.where((c) => c.startsWith('searchFiles:')), isEmpty);

        // Tapping clearSearch should still clear the query cleanly.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.clearSearch')),
        );
        await tester.pumpAndSettle();
        expect(editable.controller.text, isEmpty);
        expect(
          find.byKey(const Key('shell.fileBrowser.codeView')),
          findsOneWidget,
        );
      },
    );
  });

  group('file browser hidden toggle and inline retry', () {
    testWidgets(
      'tapping toggleHidden immediately reloads currentDir and expanded dirs with updated showHidden',
      (tester) async {
        final fake = FakeTransport(initialProjects: const [projView]);
        fake.onListFsEntries = (path, showHidden) {
          if (path == projPath) {
            return FsListingView(
              path: projPath,
              home: '/Users/alice',
              parent: '/Users/alice/Documents/projects',
              isGit: true,
              entries: [
                if (showHidden)
                  const FsEntryView(
                    name: '.env',
                    path: '$projPath/.env',
                    kind: 'file',
                    sizeBytes: 16,
                  ),
                const FsEntryView(
                  name: 'src',
                  path: '$projPath/src',
                  kind: 'dir',
                ),
                const FsEntryView(
                  name: 'README.md',
                  path: '$projPath/README.md',
                  kind: 'file',
                  sizeBytes: 1024,
                ),
              ],
            );
          }
          if (path == '$projPath/src') {
            return FsListingView(
              path: '$projPath/src',
              home: '/Users/alice',
              parent: projPath,
              entries: [
                if (showHidden)
                  const FsEntryView(
                    name: '.keep',
                    path: '$projPath/src/.keep',
                    kind: 'file',
                    sizeBytes: 0,
                  ),
                const FsEntryView(
                  name: 'hub.ts',
                  path: '$projPath/src/hub.ts',
                  kind: 'file',
                  sizeBytes: 2048,
                ),
              ],
            );
          }
          throw const SuperAgentApiException(400, 'directory not found');
        };

        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        // Switch to wide tree mode and expand src/.
        tester.view.physicalSize = const Size(2000, 800);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.rightDock.wideToggleButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.fileBrowser.tree')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.src')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.fileBrowser.file.hub.ts')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.file..env')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.file..keep')),
          findsNothing,
        );

        fake.calls.clear();

        // Single tap on toggleHidden must immediately reload both currentDir and expanded src/.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.toggleHidden')),
        );
        await tester.pumpAndSettle();

        expect(
          fake.calls,
          containsAll([
            'fsEntries:$projPath:true',
            'fsEntries:$projPath/src:true',
          ]),
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.file..env')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.file..keep')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'search error displays error text and retry button instead of empty label and recovers on retry',
      (tester) async {
        final fake = FakeTransport(initialProjects: const [projView]);
        var failSearch = true;
        fake.onSearchFiles = (project, path, query, limit) {
          if (failSearch) {
            throw const SuperAgentApiException(503, 'search backend offline');
          }
          return const [
            FileSearchMatchView(
              name: 'hub.ts',
              relativePath: 'src/hub.ts',
              path: '$projPath/src/hub.ts',
              project: 'superagent',
              sizeBytes: 2048,
            ),
          ];
        };

        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        await tester.enterText(
          find.byKey(const Key('shell.fileBrowser.searchField')),
          'hub',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(find.text('无匹配文件'), findsNothing);
        expect(find.textContaining('search backend offline'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.fileBrowser.retrySearch')),
          findsOneWidget,
        );

        failSearch = false;
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.retrySearch')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.searchResults')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.searchHit.src/hub.ts')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'narrow and wide directory errors render inline retry and recover on tap',
      (tester) async {
        final fake = FakeTransport(initialProjects: const [projView]);
        var failRoot = true;
        var failSrc = true;
        fake.onListFsEntries = (path, showHidden) {
          if (path == projPath) {
            if (failRoot) {
              throw const SuperAgentApiException(500, 'root listing timeout');
            }
            return const FsListingView(
              path: projPath,
              home: '/Users/alice',
              parent: '/Users/alice/Documents/projects',
              entries: [
                FsEntryView(name: 'src', path: '$projPath/src', kind: 'dir'),
                FsEntryView(
                  name: 'README.md',
                  path: '$projPath/README.md',
                  kind: 'file',
                  sizeBytes: 1024,
                ),
              ],
            );
          }
          if (path == '$projPath/src') {
            if (failSrc) {
              throw const SuperAgentApiException(
                503,
                'src listing temporarily unavailable',
              );
            }
            return const FsListingView(
              path: '$projPath/src',
              home: '/Users/alice',
              parent: projPath,
              entries: [
                FsEntryView(
                  name: 'hub.ts',
                  path: '$projPath/src/hub.ts',
                  kind: 'file',
                  sizeBytes: 2048,
                ),
              ],
            );
          }
          throw const SuperAgentApiException(400, 'directory not found');
        };

        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        // Narrow mode root directory error + retry recovery.
        expect(find.textContaining('root listing timeout'), findsOneWidget);
        final rootRetryKey = Key('shell.fileBrowser.retryDir.$projPath');
        expect(find.byKey(rootRetryKey), findsOneWidget);

        failRoot = false;
        await tester.tap(find.byKey(rootRetryKey));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.fileBrowser.list')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.fileBrowser.dir.src')),
          findsOneWidget,
        );

        // Wide mode expanded subdirectory error + retry recovery.
        tester.view.physicalSize = const Size(2000, 800);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.rightDock.wideToggleButton')),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.src')));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('src listing temporarily unavailable'),
          findsOneWidget,
        );
        final srcRetryKey = Key('shell.fileBrowser.retryDir.$projPath/src');
        expect(find.byKey(srcRetryKey), findsOneWidget);

        failSrc = false;
        await tester.tap(find.byKey(srcRetryKey));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.file.hub.ts')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'preview error renders inline retry button and reloads preview on tap',
      (tester) async {
        final fake = FakeTransport(initialProjects: const [projView]);
        var failRead = true;
        fake.onReadFile = (path) {
          if (failRead) {
            throw const SuperAgentApiException(
              502,
              'preview stream interrupted',
            );
          }
          return const FsFilePreviewView(
            path: '$projPath/README.md',
            name: 'README.md',
            sizeBytes: 32,
            kind: 'text',
            encoding: 'utf8',
            content: '# Recovered Preview\n',
          );
        };

        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.file.README.md')),
        );
        await tester.pumpAndSettle();

        expect(
          find.textContaining('preview stream interrupted'),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.retryPreview')),
          findsOneWidget,
        );

        failRead = false;
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.retryPreview')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.markdownRendered')),
          findsOneWidget,
        );
        expect(find.textContaining('Recovered Preview'), findsOneWidget);
      },
    );

    testWidgets(
      '403 policy block on preview shows localized Chinese copy, omits Retry, and disables insertMention',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'bob', admin: false),
          initialProjects: const [projView],
        );
        fake.onReadFile = (path) {
          throw const SuperAgentApiException(
            403,
            'access to sensitive or credential files is blocked',
            {'code': 'SENSITIVE_FILE_BLOCKED'},
          );
        };

        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.file.README.md')),
        );
        await tester.pumpAndSettle();

        expect(find.text('访问受限'), findsOneWidget);
        expect(find.textContaining('安全策略限制'), findsOneWidget);
        expect(
          find.textContaining(
            'access to sensitive or credential files is blocked',
          ),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.retryPreview')),
          findsNothing,
        );
        expect(find.text('重试'), findsNothing);

        final mentionButton = find.byKey(
          const Key('shell.fileBrowser.insertMention'),
        );
        expect(mentionButton, findsOneWidget);
        expect(tester.widget<AppIconButton>(mentionButton).onPress, isNull);
        await tester.tap(mentionButton);
        await tester.pumpAndSettle();
        expect(composerText(tester), isEmpty);
      },
    );

    testWidgets(
      '403 policy block on directory and search shows localized Chinese copy without Retry button',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'bob', admin: false),
          initialProjects: const [projView],
        );
        fake.onListFsEntries = (path, showHidden) {
          throw const SuperAgentApiException(
            403,
            'admin permission required to browse custom paths',
            {'code': 'CUSTOM_PATH_FORBIDDEN'},
          );
        };
        fake.onSearchFiles = (project, path, query, limit) {
          throw const SuperAgentApiException(
            403,
            'admin permission required to search custom paths',
            {'code': 'CUSTOM_PATH_FORBIDDEN'},
          );
        };

        await pumpShell(tester, fake: fake);
        await openFilesTabViaMenu(tester);

        // Directory 403 shows localized Chinese copy and omits Retry.
        expect(find.text('访问受限'), findsOneWidget);
        expect(find.textContaining('仅管理员可访问'), findsOneWidget);
        expect(
          find.byKey(Key('shell.fileBrowser.retryDir.$projPath')),
          findsNothing,
        );
        expect(find.text('重试'), findsNothing);

        // Search 403 shows localized Chinese copy and omits Retry.
        await tester.enterText(
          find.byKey(const Key('shell.fileBrowser.searchField')),
          'secret',
        );
        await tester.pump(const Duration(milliseconds: 350));
        await tester.pumpAndSettle();

        expect(find.text('访问受限'), findsOneWidget);
        expect(find.textContaining('仅管理员可访问'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.fileBrowser.retrySearch')),
          findsNothing,
        );
        expect(find.text('重试'), findsNothing);
      },
    );
  });

  group('file browser virtualization and rebuild isolation', () {
    Finder mountedFileRowsFinder() => find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_FileBrowserFileRow',
    );

    Future<void> pumpStandaloneFileBrowser(
      WidgetTester tester, {
      required FakeTransport transport,
      required Size viewportSize,
      VoidCallback? onTabBuild,
      VoidCallback? onTreePaneBuild,
      VoidCallback? onDirRowBuild,
    }) async {
      tester.view.physicalSize = viewportSize;
      tester.view.devicePixelRatio = 1.0;

      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
      });

      final connectedFuture = bloc.stream.firstWhere(
        (s) => s.phase == HubConnectionPhase.connected,
      );
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'alice-token',
        ),
      );
      await tester.runAsync(() => connectedFuture);

      final theme = systemCjkLightDesktopTheme;
      await tester.pumpWidget(
        BlocProvider<ConnectionBloc>.value(
          value: bloc,
          child: MaterialApp(
            theme: buildAppMaterialTheme(theme),
            home: MediaQuery(
              data: MediaQueryData(size: viewportSize),
              child: AppTheme(
                data: theme,
                child: Scaffold(
                  body: FileBrowserTab(
                    tab: const RightPanelTab(
                      id: 'files-virt',
                      kind: RightPanelTabKind.files,
                      rootPath: projPath,
                    ),
                    isAdmin: true,
                    isLoopbackHub: true,
                    projects: const [projView],
                    onTabBuild: onTabBuild,
                    onTreePaneBuild: onTreePaneBuild,
                    onDirRowBuild: onDirRowBuild,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets(
      'wide tree with multiple expanded directories (600+ entries) mounts only viewport rows',
      (tester) async {
        final fake = FakeTransport(initialProjects: const [projView]);
        List<FsEntryView> makeFiles(String dir, String prefix, int count) =>
            List.generate(
              count,
              (i) => FsEntryView(
                name: '${prefix}_${i.toString().padLeft(3, '0')}.dart',
                path: '$dir/${prefix}_${i.toString().padLeft(3, '0')}.dart',
                kind: 'file',
                sizeBytes: 128,
              ),
            );

        fake.onListFsEntries = (path, showHidden) {
          if (path == projPath) {
            return const FsListingView(
              path: projPath,
              home: '/Users/alice',
              parent: '/Users/alice/Documents/projects',
              entries: [
                FsEntryView(
                  name: 'dir_a',
                  path: '$projPath/dir_a',
                  kind: 'dir',
                ),
                FsEntryView(
                  name: 'dir_b',
                  path: '$projPath/dir_b',
                  kind: 'dir',
                ),
                FsEntryView(
                  name: 'dir_c',
                  path: '$projPath/dir_c',
                  kind: 'dir',
                ),
              ],
            );
          }
          if (path == '$projPath/dir_a') {
            return FsListingView(
              path: path,
              home: '/Users/alice',
              parent: projPath,
              entries: makeFiles(path, 'a', 200),
            );
          }
          if (path == '$projPath/dir_b') {
            return FsListingView(
              path: path,
              home: '/Users/alice',
              parent: projPath,
              entries: makeFiles(path, 'b', 200),
            );
          }
          if (path == '$projPath/dir_c') {
            return FsListingView(
              path: path,
              home: '/Users/alice',
              parent: projPath,
              entries: makeFiles(path, 'c', 200),
            );
          }
          return FsListingView(
            path: path,
            home: '/Users/alice',
            parent: projPath,
            entries: const [],
          );
        };

        await pumpStandaloneFileBrowser(
          tester,
          transport: fake,
          viewportSize: const Size(760, 600),
        );

        // Expand in reverse order so all three directory headers are visible
        // before their children push lower headers off-screen.
        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.dir_c')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.dir_b')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.dir_a')));
        await tester.pumpAndSettle();

        final treeFinder = find.byKey(const Key('shell.fileBrowser.tree'));
        expect(treeFinder, findsOneWidget);
        final listView = tester.widget<ListView>(treeFinder);
        expect(listView.childrenDelegate.estimatedChildCount, 603);

        // Mounted file rows must stay bounded to the viewport + cacheExtent,
        // never scaling to all 600 expanded file entries.
        final mountedFileRows = mountedFileRowsFinder().evaluate().length;
        expect(mountedFileRows, greaterThan(0));
        expect(mountedFileRows, lessThan(80));
        expect(
          find.byKey(const Key('shell.fileBrowser.file.a_000.dart')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.file.c_199.dart')),
          findsNothing,
        );

        // Scrolling to the end mounts the trailing entry while keeping mounted
        // row count bounded.
        final scrollable = find.descendant(
          of: treeFinder,
          matching: find.byType(Scrollable),
        );
        final scrollState = tester.state<ScrollableState>(scrollable);
        scrollState.position.jumpTo(scrollState.position.maxScrollExtent);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.file.c_199.dart')),
          findsOneWidget,
        );
        expect(mountedFileRowsFinder().evaluate().length, lessThan(80));
      },
    );

    testWidgets(
      'narrow drill-down list with 500 entries mounts only visible rows until scrolled',
      (tester) async {
        final fake = FakeTransport(initialProjects: const [projView]);
        fake.onListFsEntries = (path, showHidden) => FsListingView(
          path: projPath,
          home: '/Users/alice',
          parent: '/Users/alice/Documents/projects',
          entries: List.generate(
            500,
            (i) => FsEntryView(
              name: 'entry_${i.toString().padLeft(3, '0')}.txt',
              path: '$projPath/entry_${i.toString().padLeft(3, '0')}.txt',
              kind: 'file',
              sizeBytes: 64,
            ),
          ),
        );

        await pumpStandaloneFileBrowser(
          tester,
          transport: fake,
          viewportSize: const Size(400, 600),
        );

        final listFinder = find.byKey(const Key('shell.fileBrowser.list'));
        expect(listFinder, findsOneWidget);
        final listView = tester.widget<ListView>(listFinder);
        expect(listView.childrenDelegate.estimatedChildCount, 500);

        final initialMounted = mountedFileRowsFinder().evaluate().length;
        expect(initialMounted, greaterThan(0));
        expect(initialMounted, lessThan(80));
        expect(
          find.byKey(const Key('shell.fileBrowser.file.entry_000.txt')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.file.entry_499.txt')),
          findsNothing,
        );

        final scrollable = find.descendant(
          of: listFinder,
          matching: find.byType(Scrollable),
        );
        final scrollState = tester.state<ScrollableState>(scrollable);
        scrollState.position.jumpTo(scrollState.position.maxScrollExtent);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.file.entry_499.txt')),
          findsOneWidget,
        );
        expect(mountedFileRowsFinder().evaluate().length, lessThan(80));
      },
    );

    testWidgets(
      'selecting files, loading preview, editing, toggling isDirty, and saving cause zero tree pane or dir row rebuilds',
      (tester) async {
        final fake = FakeTransport(initialProjects: const [projView]);
        fake.onListFsEntries = (path, showHidden) {
          if (path == projPath) {
            return const FsListingView(
              path: projPath,
              home: '/Users/alice',
              parent: '/Users/alice/Documents/projects',
              entries: [
                FsEntryView(name: 'src', path: '$projPath/src', kind: 'dir'),
                FsEntryView(
                  name: 'README.md',
                  path: '$projPath/README.md',
                  kind: 'file',
                  sizeBytes: 12,
                ),
                FsEntryView(
                  name: 'notes.txt',
                  path: '$projPath/notes.txt',
                  kind: 'file',
                  sizeBytes: 12,
                ),
              ],
            );
          }
          return FsListingView(
            path: path,
            home: '/Users/alice',
            parent: projPath,
            entries: const [
              FsEntryView(
                name: 'app.dart',
                path: '$projPath/src/app.dart',
                kind: 'file',
                sizeBytes: 32,
              ),
            ],
          );
        };
        fake.filePreviews['$projPath/README.md'] = const FsFilePreviewView(
          path: '$projPath/README.md',
          name: 'README.md',
          kind: 'text',
          encoding: 'utf8',
          sizeBytes: 12,
          mtimeMs: 1000,
          truncated: false,
          content: 'hello\nworld\n',
        );
        fake.filePreviews['$projPath/notes.txt'] = const FsFilePreviewView(
          path: '$projPath/notes.txt',
          name: 'notes.txt',
          kind: 'text',
          encoding: 'utf8',
          sizeBytes: 12,
          mtimeMs: 1000,
          truncated: false,
          content: 'some notes\n',
        );
        var treePaneBuilds = 0;
        var dirRowBuilds = 0;
        await pumpStandaloneFileBrowser(
          tester,
          transport: fake,
          viewportSize: const Size(760, 600),
          onTreePaneBuild: () => treePaneBuilds++,
          onDirRowBuild: () => dirRowBuilds++,
        );

        // Expand src once so directory rows exist in the tree.
        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.src')));
        await tester.pumpAndSettle();
        expect(treePaneBuilds, greaterThan(0));
        expect(dirRowBuilds, greaterThan(0));

        // Reset counters before selection, preview, edit, isDirty, and save.
        treePaneBuilds = 0;
        dirRowBuilds = 0;

        // 1. Select file and load preview.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.file.README.md')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.fileBrowser.editButton')),
          findsOneWidget,
        );
        expect(treePaneBuilds, 0);
        expect(dirRowBuilds, 0);

        // 2. Enter edit mode.
        await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
        await tester.pumpAndSettle();
        final editable = tester.state<EditableTextState>(
          find.byKey(const Key('shell.fileBrowser.codeEditor')),
        );
        expect(treePaneBuilds, 0);
        expect(dirRowBuilds, 0);

        // 3. Toggle isDirty false -> true, type more, revert true -> false,
        //    then make dirty again.
        const original = 'hello\nworld\n';
        editable.updateEditingValue(
          const TextEditingValue(
            text: '${original}1',
            selection: TextSelection.collapsed(offset: original.length + 1),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.fileBrowser.unsavedBadge')),
          findsOneWidget,
        );

        editable.updateEditingValue(
          const TextEditingValue(
            text: original,
            selection: TextSelection.collapsed(offset: original.length),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.fileBrowser.unsavedBadge')),
          findsNothing,
        );

        const updated = 'HELLO\nWORLD\n';
        editable.updateEditingValue(
          const TextEditingValue(
            text: updated,
            selection: TextSelection.collapsed(offset: updated.length),
          ),
        );
        await tester.pump();
        expect(treePaneBuilds, 0);
        expect(dirRowBuilds, 0);

        // 4. Save edited file.
        await tester.tap(find.byKey(const Key('shell.fileBrowser.saveEdit')));
        await tester.pumpAndSettle();
        expect(fake.writeFileCalls, hasLength(1));
        expect(treePaneBuilds, 0);
        expect(dirRowBuilds, 0);

        // 5. Switch selection to another file.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.file.notes.txt')),
        );
        await tester.pumpAndSettle();
        expect(treePaneBuilds, 0);
        expect(dirRowBuilds, 0);
      },
    );

    testWidgets(
      'expanded directories with identical subdirectory basenames do not collide in flattened tree',
      (tester) async {
        final fake = FakeTransport(initialProjects: const [projView]);
        fake.onListFsEntries = (path, showHidden) {
          switch (path) {
            case projPath:
              return const FsListingView(
                path: projPath,
                home: '/Users/alice',
                parent: '/Users/alice/Documents/projects',
                entries: [
                  FsEntryView(
                    name: 'pkg_a',
                    path: '$projPath/pkg_a',
                    kind: 'dir',
                  ),
                  FsEntryView(
                    name: 'pkg_b',
                    path: '$projPath/pkg_b',
                    kind: 'dir',
                  ),
                ],
              );
            case '$projPath/pkg_a':
              return const FsListingView(
                path: '$projPath/pkg_a',
                home: '/Users/alice',
                parent: projPath,
                entries: [
                  FsEntryView(
                    name: 'src',
                    path: '$projPath/pkg_a/src',
                    kind: 'dir',
                  ),
                ],
              );
            case '$projPath/pkg_b':
              return const FsListingView(
                path: '$projPath/pkg_b',
                home: '/Users/alice',
                parent: projPath,
                entries: [
                  FsEntryView(
                    name: 'src',
                    path: '$projPath/pkg_b/src',
                    kind: 'dir',
                  ),
                ],
              );
            case '$projPath/pkg_a/src':
              return const FsListingView(
                path: '$projPath/pkg_a/src',
                home: '/Users/alice',
                parent: '$projPath/pkg_a',
                entries: [
                  FsEntryView(
                    name: 'a.dart',
                    path: '$projPath/pkg_a/src/a.dart',
                    kind: 'file',
                    sizeBytes: 16,
                  ),
                ],
              );
            case '$projPath/pkg_b/src':
              return const FsListingView(
                path: '$projPath/pkg_b/src',
                home: '/Users/alice',
                parent: '$projPath/pkg_b',
                entries: [
                  FsEntryView(
                    name: 'b.dart',
                    path: '$projPath/pkg_b/src/b.dart',
                    kind: 'file',
                    sizeBytes: 16,
                  ),
                ],
              );
            default:
              return FsListingView(
                path: path,
                home: '/Users/alice',
                parent: projPath,
                entries: const [],
              );
          }
        };

        await pumpStandaloneFileBrowser(
          tester,
          transport: fake,
          viewportSize: const Size(760, 600),
        );

        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.pkg_a')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.pkg_b')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        final srcA = find.byKey(
          const ValueKey<String>('tree-row:dir:$projPath/pkg_a/src'),
        );
        final srcB = find.byKey(
          const ValueKey<String>('tree-row:dir:$projPath/pkg_b/src'),
        );
        expect(srcA, findsOneWidget);
        expect(srcB, findsOneWidget);
        expect(
          find.byKey(const Key('shell.fileBrowser.dir.src')),
          findsNWidgets(2),
        );

        // Expand both same-named subdirectories independently.
        await tester.tap(srcA);
        await tester.pumpAndSettle();
        await tester.tap(srcB);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(
          find.byKey(
            const ValueKey<String>('tree-row:file:$projPath/pkg_a/src/a.dart'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const ValueKey<String>('tree-row:file:$projPath/pkg_b/src/b.dart'),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'expanding a directory preserves element identity and keyboard focus on shifted file and dir rows below',
      (tester) async {
        final fake = FakeTransport(initialProjects: const [projView]);
        fake.onListFsEntries = (path, showHidden) {
          if (path == projPath) {
            return const FsListingView(
              path: projPath,
              home: '/Users/alice',
              parent: '/Users/alice/Documents/projects',
              entries: [
                FsEntryView(
                  name: 'alpha',
                  path: '$projPath/alpha',
                  kind: 'dir',
                ),
                FsEntryView(name: 'beta', path: '$projPath/beta', kind: 'dir'),
                FsEntryView(
                  name: 'tail.txt',
                  path: '$projPath/tail.txt',
                  kind: 'file',
                  sizeBytes: 32,
                ),
              ],
            );
          }
          if (path == '$projPath/alpha') {
            return const FsListingView(
              path: '$projPath/alpha',
              home: '/Users/alice',
              parent: projPath,
              entries: [
                FsEntryView(
                  name: 'inserted_0.txt',
                  path: '$projPath/alpha/inserted_0.txt',
                  kind: 'file',
                  sizeBytes: 12,
                ),
                FsEntryView(
                  name: 'inserted_1.txt',
                  path: '$projPath/alpha/inserted_1.txt',
                  kind: 'file',
                  sizeBytes: 12,
                ),
              ],
            );
          }
          return FsListingView(
            path: path,
            home: '/Users/alice',
            parent: projPath,
            entries: const [],
          );
        };

        await pumpStandaloneFileBrowser(
          tester,
          transport: fake,
          viewportSize: const Size(760, 600),
        );

        final tailRowFinder = find.byKey(
          const ValueKey<String>('tree-row:file:$projPath/tail.txt'),
        );
        final betaRowFinder = find.byKey(
          const ValueKey<String>('tree-row:dir:$projPath/beta'),
        );
        final tailElementBefore = tester.element(tailRowFinder);
        final betaElementBefore = tester.element(betaRowFinder);

        // Request primary keyboard focus on the tail file row's FocusableInteractiveControl.
        final tailFocusNode = Focus.of(
          tester.element(
            find.descendant(
              of: find.byKey(const Key('shell.fileBrowser.file.tail.txt')),
              matching: find.text('tail.txt'),
            ),
          ),
        );
        tailFocusNode.requestFocus();
        await tester.pump();
        expect(tailFocusNode.hasPrimaryFocus, isTrue);

        // Expand `alpha` above `beta` and `tail.txt`, shifting both indices down by 2.
        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.alpha')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.fileBrowser.file.inserted_0.txt')),
          findsOneWidget,
        );
        expect(
          identical(tester.element(tailRowFinder), tailElementBefore),
          isTrue,
        );
        expect(
          identical(tester.element(betaRowFinder), betaElementBefore),
          isTrue,
        );
        expect(tailFocusNode.hasPrimaryFocus, isTrue);

        // Collapse `alpha` again and verify identity + focus remain intact.
        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.alpha')));
        await tester.pumpAndSettle();

        expect(
          identical(tester.element(tailRowFinder), tailElementBefore),
          isTrue,
        );
        expect(
          identical(tester.element(betaRowFinder), betaElementBefore),
          isTrue,
        );
        expect(tailFocusNode.hasPrimaryFocus, isTrue);
      },
    );
  });
}
