import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/external_editor.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_material_theme.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/file_browser/ui/file_browser_tab.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';

import 'support/fake_transport.dart';

class _RecordingExternalEditor implements ExternalEditorPort {
  final List<String> openedPaths = [];
  final List<String> revealedPaths = [];
  bool nextOpenResult = true;
  bool nextRevealResult = true;

  @override
  bool get isSupported => true;

  @override
  Future<bool> openInIde(String path) async {
    openedPaths.add(path);
    return nextOpenResult;
  }

  @override
  Future<bool> revealInFileManager(String path) async {
    revealedPaths.add(path);
    return nextRevealResult;
  }
}

void main() {
  const projectPath = '/repo/app';
  const projects = [ProjectView(name: 'app', kind: 'local', path: projectPath)];

  FakeTransport buildTransport() {
    final transport = FakeTransport(initialProjects: projects);
    transport.onListFsEntries = (path, showHidden) => const FsListingView(
      path: projectPath,
      home: '/repo',
      parent: '/repo',
      entries: [
        FsEntryView(
          name: 'README.md',
          path: '/repo/app/README.md',
          kind: 'file',
          sizeBytes: 24,
        ),
        FsEntryView(
          name: 'notes.txt',
          path: '/repo/app/notes.txt',
          kind: 'file',
          sizeBytes: 12,
        ),
        FsEntryView(
          name: 'huge.log',
          path: '/repo/app/huge.log',
          kind: 'file',
          sizeBytes: 700000,
        ),
        FsEntryView(
          name: 'archive.bin',
          path: '/repo/app/archive.bin',
          kind: 'file',
          sizeBytes: 64,
        ),
      ],
    );
    transport.filePreviews['/repo/app/README.md'] = const FsFilePreviewView(
      path: '/repo/app/README.md',
      name: 'README.md',
      kind: 'text',
      encoding: 'utf8',
      sizeBytes: 24,
      mtimeMs: 1000,
      truncated: false,
      content: 'line 1\nline 2\n',
    );
    transport.filePreviews['/repo/app/notes.txt'] = const FsFilePreviewView(
      path: '/repo/app/notes.txt',
      name: 'notes.txt',
      kind: 'text',
      encoding: 'utf8',
      sizeBytes: 12,
      mtimeMs: 1000,
      truncated: false,
      content: 'hello notes\n',
    );
    transport.filePreviews['/repo/app/huge.log'] = const FsFilePreviewView(
      path: '/repo/app/huge.log',
      name: 'huge.log',
      kind: 'text',
      encoding: 'utf8',
      sizeBytes: 700000,
      mtimeMs: 1000,
      truncated: true,
      content: 'truncated preview',
    );
    transport.filePreviews['/repo/app/archive.bin'] = const FsFilePreviewView(
      path: '/repo/app/archive.bin',
      name: 'archive.bin',
      kind: 'binary',
      sizeBytes: 64,
      mtimeMs: 1000,
      truncated: false,
    );
    return transport;
  }

  Future<void> pumpFileBrowser(
    WidgetTester tester, {
    required FakeTransport transport,
    required _RecordingExternalEditor externalEditor,
    Size viewportSize = const Size(760, 720),
    String? initialFilePath = '/repo/app/README.md',
    Duration autoSaveDebounce = const Duration(milliseconds: 50),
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

    final fTheme = systemCjkLightDesktopTheme;
    const gov = GovernanceState(projects: projects);

    await tester.pumpWidget(
      BlocProvider<ConnectionBloc>.value(
        value: bloc,
        child: MaterialApp(
          theme: buildAppMaterialTheme(fTheme),
          home: FTheme(
            data: fTheme,
            child: Scaffold(
              body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (context, conn) => FileBrowserTab(
                  tab: RightPanelTab(
                    id: 'files-1',
                    kind: RightPanelTabKind.files,
                    rootPath: projectPath,
                    previewFilePath: initialFilePath,
                  ),
                  conn: conn,
                  gov: gov,
                  layout: const ShellLayoutState(),
                  externalEditor: externalEditor,
                  autoSaveDebounceDuration: autoSaveDebounce,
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
    'inline edit flow: Edit -> type -> Unsaved badge -> Save persists and clears badge',
    (tester) async {
      final transport = buildTransport();
      final editor = _RecordingExternalEditor();
      await pumpFileBrowser(
        tester,
        transport: transport,
        externalEditor: editor,
      );

      expect(
        find.byKey(const Key('shell.fileBrowser.editButton')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedBadge')),
        findsNothing,
      );

      await tester.enterText(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
        'line 1\nline 2 edited\n',
      );
      await tester.pump();

      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedBadge')),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const Key('shell.fileBrowser.saveEdit')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedBadge')),
        findsNothing,
      );
      expect(
        transport.filePreviews['/repo/app/README.md']?.content,
        'line 1\nline 2 edited\n',
      );
    },
  );

  testWidgets('Auto save toggle triggers debounced save after editing', (
    tester,
  ) async {
    final transport = buildTransport();
    final editor = _RecordingExternalEditor();
    await pumpFileBrowser(
      tester,
      transport: transport,
      externalEditor: editor,
      autoSaveDebounce: const Duration(milliseconds: 30),
    );

    await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('shell.fileBrowser.autoSaveToggle')));
    await tester.pump();

    await tester.enterText(
      find.byKey(const Key('shell.fileBrowser.codeEditor')),
      'auto saved text\n',
    );
    await tester.pump(const Duration(milliseconds: 80));
    await tester.pumpAndSettle();

    expect(
      transport.filePreviews['/repo/app/README.md']?.content,
      'auto saved text\n',
    );
    expect(
      find.byKey(const Key('shell.fileBrowser.unsavedBadge')),
      findsNothing,
    );
  });

  testWidgets(
    '409 conflict shows banner with Reload from disk and Overwrite actions',
    (tester) async {
      final transport = buildTransport();
      final editor = _RecordingExternalEditor();
      await pumpFileBrowser(
        tester,
        transport: transport,
        externalEditor: editor,
      );

      await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
        'conflicting edit',
      );
      await tester.pump();

      // Simulate external disk edit by bumping mtimeMs on the stored preview.
      transport.filePreviews['/repo/app/README.md'] = const FsFilePreviewView(
        path: '/repo/app/README.md',
        name: 'README.md',
        kind: 'text',
        encoding: 'utf8',
        sizeBytes: 12,
        mtimeMs: 9999,
        truncated: false,
        content: 'disk edit\n',
      );

      await tester.tap(find.byKey(const Key('shell.fileBrowser.saveEdit')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.fileBrowser.conflictBanner')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.fileBrowser.conflictReload')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.fileBrowser.conflictOverwrite')),
        findsOneWidget,
      );

      // Tap Overwrite to force save.
      await tester.tap(
        find.byKey(const Key('shell.fileBrowser.conflictOverwrite')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.fileBrowser.conflictBanner')),
        findsNothing,
      );
      expect(
        transport.filePreviews['/repo/app/README.md']?.content,
        'conflicting edit',
      );
    },
  );

  testWidgets(
    'unsaved changes prompt guards switching files and supports Discard',
    (tester) async {
      final transport = buildTransport();
      final editor = _RecordingExternalEditor();
      await pumpFileBrowser(
        tester,
        transport: transport,
        externalEditor: editor,
      );

      await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
        'dirty text',
      );
      await tester.pump();

      // Click another file in the tree.
      await tester.tap(find.text('notes.txt'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedDialog')),
        findsOneWidget,
      );

      // Choose Discard -> switches to notes.txt and exits edit mode.
      await tester.tap(
        find.byKey(const Key('shell.fileBrowser.unsavedDialog.discard')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedDialog')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
        findsNothing,
      );
      expect(find.textContaining('hello notes'), findsOneWidget);
    },
  );

  testWidgets(
    'truncated and binary files disable inline edit and offer Open in Editor on desktop',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final transport = buildTransport();
      final editor = _RecordingExternalEditor();
      await pumpFileBrowser(
        tester,
        transport: transport,
        externalEditor: editor,
        initialFilePath: '/repo/app/huge.log',
      );

      // Truncated file disables inline edit button (tapping does not enter edit mode).
      final editBtnFinder = find.byKey(
        const Key('shell.fileBrowser.editButton'),
      );
      expect(editBtnFinder, findsOneWidget);
      await tester.tap(editBtnFinder, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
        findsNothing,
      );

      // Switch to binary file.
      await tester.tap(find.text('archive.bin'));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.fileBrowser.editButton')),
        findsNothing,
      );
      final binOpenBtn = find.byKey(
        const Key('shell.fileBrowser.binaryOpenInEditor'),
      );
      expect(binOpenBtn, findsOneWidget);
      await tester.tap(binOpenBtn);
      await tester.pumpAndSettle();
      expect(editor.openedPaths, ['/repo/app/archive.bin']);
    },
  );

  testWidgets(
    'desktop Open in Editor header icon and overflow menu Reveal in Finder invoke ExternalEditorPort',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final transport = buildTransport();
      final editor = _RecordingExternalEditor();
      await pumpFileBrowser(
        tester,
        transport: transport,
        externalEditor: editor,
      );

      // Header icon launches external editor directly.
      await tester.tap(find.byKey(const Key('shell.fileBrowser.openInEditor')));
      await tester.pumpAndSettle();
      expect(editor.openedPaths, ['/repo/app/README.md']);

      // Overflow menu has Reveal in Finder.
      await tester.tap(find.byKey(const Key('shell.fileBrowser.moreActions')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.fileBrowser.menu.revealInFileManager')),
      );
      await tester.pumpAndSettle();
      expect(editor.revealedPaths, ['/repo/app/README.md']);
    },
  );

  testWidgets('narrow (360px) editing layout renders without overflow', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    final transport = buildTransport();
    final editor = _RecordingExternalEditor();
    await pumpFileBrowser(
      tester,
      transport: transport,
      externalEditor: editor,
      viewportSize: const Size(360, 720),
    );

    await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const Key('shell.fileBrowser.codeEditor')),
      findsOneWidget,
    );
  });
}
