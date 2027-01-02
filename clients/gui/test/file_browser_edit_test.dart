import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/directory_picker.dart';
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
    String hubUrl = 'http://127.0.0.1:7788',
    VoidCallback? onTabBuild,
    double monoFontSize = defaultMonoFontSize,
    TextScaler textScaler = TextScaler.noScaling,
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
    bloc.add(ConnectionRequested(hubUrl: hubUrl, token: 'alice-token'));
    await tester.runAsync(() => connectedFuture);

    final fTheme = systemCjkLightDesktopTheme;
    const gov = GovernanceState(projects: projects);

    await tester.pumpWidget(
      BlocProvider<ConnectionBloc>.value(
        value: bloc,
        child: MaterialApp(
          theme: buildAppMaterialTheme(fTheme),
          home: MediaQuery(
            data: MediaQueryData(size: viewportSize, textScaler: textScaler),
            child: AppTheme(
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
                    isAdmin: conn.user?.admin == true,
                    isLoopbackHub: NativeDirectoryPicker.isLoopbackHubUrl(
                      conn.hubUrl,
                    ),
                    projects: gov.projects,
                    monoFontSize: monoFontSize,
                    externalEditor: externalEditor,
                    autoSaveDebounceDuration: autoSaveDebounce,
                    onTabBuild: onTabBuild,
                  ),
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
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'desktop Open in Editor header icon and overflow menu Reveal in Finder invoke ExternalEditorPort',
    (tester) async {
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
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'narrow (360px) editing layout, conflict banner, and unsaved dialog render without overflow',
    (tester) async {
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

      // Trigger 409 conflict at 360px width to verify conflict banner wraps without overflow.
      await tester.enterText(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
        'narrow conflict edit',
      );
      await tester.pump();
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
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('shell.fileBrowser.conflictBanner')),
        findsOneWidget,
      );

      // Trigger unsaved changes dialog at 360px width via back button.
      await tester.tap(find.byKey(const Key('shell.fileBrowser.backToList')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedDialog')),
        findsOneWidget,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets('conflictReload discards local draft and reloads disk content', (
    tester,
  ) async {
    final transport = buildTransport();
    final editor = _RecordingExternalEditor();
    await pumpFileBrowser(tester, transport: transport, externalEditor: editor);

    await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('shell.fileBrowser.codeEditor')),
      'local draft to discard',
    );
    await tester.pump();

    transport.filePreviews['/repo/app/README.md'] = const FsFilePreviewView(
      path: '/repo/app/README.md',
      name: 'README.md',
      kind: 'text',
      encoding: 'utf8',
      sizeBytes: 16,
      mtimeMs: 9999,
      truncated: false,
      content: 'reloaded disk v2\n',
    );

    await tester.tap(find.byKey(const Key('shell.fileBrowser.saveEdit')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('shell.fileBrowser.conflictBanner')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const Key('shell.fileBrowser.conflictReload')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('shell.fileBrowser.conflictBanner')),
      findsNothing,
    );
    expect(find.byKey(const Key('shell.fileBrowser.codeEditor')), findsNothing);
    expect(find.textContaining('reloaded disk v2'), findsOneWidget);
  });

  testWidgets('unsaved changes dialog supports Cancel and Save & Continue', (
    tester,
  ) async {
    final transport = buildTransport();
    final editor = _RecordingExternalEditor();
    await pumpFileBrowser(tester, transport: transport, externalEditor: editor);

    await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('shell.fileBrowser.codeEditor')),
      'saved before switch',
    );
    await tester.pump();

    // Attempt to switch file -> Cancel keeps us editing README.md.
    await tester.tap(find.text('notes.txt'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('shell.fileBrowser.unsavedDialog')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const Key('shell.fileBrowser.unsavedDialog.cancel')),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('shell.fileBrowser.codeEditor')),
      findsOneWidget,
    );
    expect(transport.writeFileCalls, isEmpty);

    // Attempt again -> Save persists README.md then switches to notes.txt.
    await tester.tap(find.text('notes.txt'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const Key('shell.fileBrowser.unsavedDialog.save')),
    );
    await tester.pumpAndSettle();

    expect(
      transport.filePreviews['/repo/app/README.md']?.content,
      'saved before switch',
    );
    expect(find.textContaining('hello notes'), findsOneWidget);
  });

  testWidgets(
    'Cmd+S / Ctrl+S saves dirty draft and is suppressed while in conflict',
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
        'shortcut saved\n',
      );
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();

      expect(transport.writeFileCalls.length, 1);
      expect(
        transport.filePreviews['/repo/app/README.md']?.content,
        'shortcut saved\n',
      );

      // Now simulate conflict and verify Ctrl+S does NOT fire a repeated 409 request.
      await tester.enterText(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
        'conflicting shortcut edit\n',
      );
      await tester.pump();
      transport.filePreviews['/repo/app/README.md'] = const FsFilePreviewView(
        path: '/repo/app/README.md',
        name: 'README.md',
        kind: 'text',
        encoding: 'utf8',
        sizeBytes: 12,
        mtimeMs: 9999,
        truncated: false,
        content: 'disk change\n',
      );
      await tester.tap(find.byKey(const Key('shell.fileBrowser.saveEdit')));
      await tester.pumpAndSettle();
      expect(transport.writeFileCalls.length, 2);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(transport.writeFileCalls.length, 2);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'file-tree context menu invokes ExternalEditorPort on loopback Hub',
    (tester) async {
      final transport = buildTransport();
      final editor = _RecordingExternalEditor();
      await pumpFileBrowser(
        tester,
        transport: transport,
        externalEditor: editor,
      );

      // Header reveal button works on local loopback Hub.
      await tester.tap(
        find.byKey(const Key('shell.fileBrowser.revealInFileManager')),
      );
      await tester.pumpAndSettle();
      expect(editor.revealedPaths, ['/repo/app/README.md']);

      // Open file-tree context menu for notes.txt.
      await tester.tap(
        find.byKey(const Key('shell.fileBrowser.fileActions.notes.txt')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          const Key('shell.fileBrowser.contextMenu.openInEditor.notes.txt'),
        ),
      );
      await tester.pumpAndSettle();
      expect(editor.openedPaths, ['/repo/app/notes.txt']);

      // Re-open menu and reveal notes.txt.
      await tester.tap(
        find.byKey(const Key('shell.fileBrowser.fileActions.notes.txt')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.fileBrowser.contextMenu.reveal.notes.txt')),
      );
      await tester.pumpAndSettle();
      expect(editor.revealedPaths, [
        '/repo/app/README.md',
        '/repo/app/notes.txt',
      ]);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'external editor and reveal actions are hidden on remote (non-loopback) Hub',
    (tester) async {
      final transport = buildTransport();
      final editor = _RecordingExternalEditor();
      await pumpFileBrowser(
        tester,
        transport: transport,
        externalEditor: editor,
        hubUrl: 'https://hub.example.com',
      );
      expect(
        find.byKey(const Key('shell.fileBrowser.openInEditor')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.fileBrowser.revealInFileManager')),
        findsNothing,
      );
      await tester.tap(
        find.byKey(const Key('shell.fileBrowser.fileActions.notes.txt')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const Key('shell.fileBrowser.contextMenu.openInEditor.notes.txt'),
        ),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.fileBrowser.contextMenu.reveal.notes.txt')),
        findsNothing,
      );
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'declining didUpdateWidget preview switch keeps edit undisturbed and does not re-prompt on rebuild',
    (tester) async {
      tester.view.physicalSize = const Size(760, 720);
      tester.view.devicePixelRatio = 1.0;

      final transport = buildTransport();
      final editor = _RecordingExternalEditor();
      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        connBloc.close();
      });

      final connectedFuture = connBloc.stream.firstWhere(
        (s) => s.phase == HubConnectionPhase.connected,
      );
      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'alice-token',
        ),
      );
      await tester.runAsync(() => connectedFuture);

      final fTheme = systemCjkLightDesktopTheme;
      const govState = GovernanceState(projects: projects);
      const layoutState = ShellLayoutState();

      Widget buildHost(RightPanelTab tab, int rebuildTick) {
        return BlocProvider<ConnectionBloc>.value(
          value: connBloc,
          child: MaterialApp(
            theme: buildAppMaterialTheme(fTheme),
            home: AppTheme(
              data: fTheme,
              child: Scaffold(
                body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                  builder: (context, conn) => Column(
                    children: [
                      Text('tick:$rebuildTick'),
                      Expanded(
                        child: FileBrowserTab(
                          tab: tab,
                          monoFontFamily: layoutState.monoFontFamily,
                          monoFontSize: layoutState.monoFontSize,
                          isAdmin: conn.user?.admin == true,
                          isLoopbackHub: NativeDirectoryPicker.isLoopbackHubUrl(
                            conn.hubUrl,
                          ),
                          projects: govState.projects,
                          externalEditor: editor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }

      const initialTab = RightPanelTab(
        id: 'files-1',
        kind: RightPanelTabKind.files,
        rootPath: projectPath,
        previewFilePath: '/repo/app/README.md',
        openSeq: 1,
      );

      await tester.pumpWidget(buildHost(initialTab, 0));
      await tester.pumpAndSettle();

      // Enter edit mode and dirty README.md.
      await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
        'unsaved readme edit\n',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedBadge')),
        findsOneWidget,
      );

      // External update requests switching preview to notes.txt.
      const nextTab = RightPanelTab(
        id: 'files-1',
        kind: RightPanelTabKind.files,
        rootPath: projectPath,
        previewFilePath: '/repo/app/notes.txt',
        highlightStartLine: 1,
        openSeq: 2,
      );
      await tester.pumpWidget(buildHost(nextTab, 1));
      await tester.pumpAndSettle();

      // Unsaved-changes dialog appears once.
      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedDialog')),
        findsOneWidget,
      );

      // Rebuild while dialog is open must not stack another dialog.
      await tester.pumpWidget(buildHost(nextTab, 2));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedDialog')),
        findsOneWidget,
      );

      // Decline with "继续编辑".
      await tester.tap(
        find.byKey(const Key('shell.fileBrowser.unsavedDialog.cancel')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedDialog')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedBadge')),
        findsOneWidget,
      );

      // Subsequent rebuild with the same mismatched tab must not re-open dialog.
      await tester.pumpWidget(buildHost(nextTab, 3));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedDialog')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
        findsOneWidget,
      );
    },
  );

  testWidgets('editor line-number gutter syncs scroll with editor content', (
    tester,
  ) async {
    final transport = buildTransport();
    final longText = List.generate(120, (i) => 'line ${i + 1}').join('\n');
    transport.filePreviews['/repo/app/README.md'] = FsFilePreviewView(
      path: '/repo/app/README.md',
      name: 'README.md',
      kind: 'text',
      encoding: 'utf8',
      sizeBytes: longText.length,
      mtimeMs: 1000,
      truncated: false,
      content: longText,
    );
    final editor = _RecordingExternalEditor();
    await pumpFileBrowser(tester, transport: transport, externalEditor: editor);

    await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
    await tester.pumpAndSettle();

    final gutterFinder = find.byKey(
      const Key('shell.fileBrowser.editorGutter'),
    );
    final gutterScroll = tester.widget<ListView>(gutterFinder);
    expect(gutterScroll.controller, isNotNull);
    expect(gutterScroll.controller!.offset, 0.0);

    // Drag the editor upward to scroll down.
    await tester.drag(
      find.byKey(const Key('shell.fileBrowser.codeEditor')),
      const Offset(0, -300),
    );
    await tester.pumpAndSettle();

    expect(gutterScroll.controller!.offset, greaterThan(0.0));
  });

  testWidgets(
    'virtualized editor gutter renders bounded line numbers and updates on newline edits',
    (tester) async {
      final transport = buildTransport();
      final longText = List.generate(2500, (i) => 'line ${i + 1}').join('\n');
      transport.filePreviews['/repo/app/README.md'] = FsFilePreviewView(
        path: '/repo/app/README.md',
        name: 'README.md',
        kind: 'text',
        encoding: 'utf8',
        sizeBytes: longText.length,
        mtimeMs: 1000,
        truncated: false,
        content: longText,
      );
      final editor = _RecordingExternalEditor();
      await pumpFileBrowser(
        tester,
        transport: transport,
        externalEditor: editor,
      );

      await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
      await tester.pumpAndSettle();

      final gutterFinder = find.byKey(
        const Key('shell.fileBrowser.editorGutter'),
      );
      final gutterList = tester.widget<ListView>(gutterFinder);
      expect(gutterList.prototypeItem, isA<Text>());
      expect(gutterList.childrenDelegate.estimatedChildCount, 2500);

      // Only visible viewport + cacheExtent gutter Text widgets are built.
      final renderedTexts = find
          .descendant(of: gutterFinder, matching: find.byType(Text))
          .evaluate()
          .length;
      expect(renderedTexts, greaterThan(0));
      expect(renderedTexts, lessThan(100));
      expect(
        find.descendant(of: gutterFinder, matching: find.text('1')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: gutterFinder, matching: find.text('2500')),
        findsNothing,
      );

      final editable = tester.state<EditableTextState>(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
      );

      // Inserting a newline updates the virtualized item count to 2501.
      final withNewline = '$longText\nextra';
      editable.updateEditingValue(
        TextEditingValue(
          text: withNewline,
          selection: TextSelection.collapsed(offset: withNewline.length),
        ),
      );
      await tester.pump();
      expect(
        tester
            .widget<ListView>(gutterFinder)
            .childrenDelegate
            .estimatedChildCount,
        2501,
      );

      // Removing the newline restores the item count to 2500.
      editable.updateEditingValue(
        TextEditingValue(
          text: longText,
          selection: TextSelection.collapsed(offset: longText.length),
        ),
      );
      await tester.pump();
      expect(
        tester
            .widget<ListView>(gutterFinder)
            .childrenDelegate
            .estimatedChildCount,
        2500,
      );
    },
  );

  testWidgets(
    'subsequent dirty keystrokes do not rebuild FileBrowserTab while state transitions still rebuild',
    (tester) async {
      final transport = buildTransport();
      final editor = _RecordingExternalEditor();
      var tabBuilds = 0;
      await pumpFileBrowser(
        tester,
        transport: transport,
        externalEditor: editor,
        onTabBuild: () => tabBuilds++,
      );

      await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
      await tester.pumpAndSettle();

      final editable = tester.state<EditableTextState>(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
      );
      const originalText = 'line 1\nline 2\n';

      // First dirty edit flips isDirty false -> true and must rebuild once.
      tabBuilds = 0;
      editable.updateEditingValue(
        const TextEditingValue(
          text: '${originalText}a',
          selection: TextSelection.collapsed(offset: originalText.length + 1),
        ),
      );
      await tester.pump();
      expect(tabBuilds, 1);
      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedBadge')),
        findsOneWidget,
      );

      // Subsequent dirty keystrokes and cursor moves must NOT rebuild the tab.
      tabBuilds = 0;
      for (var i = 0; i < 5; i++) {
        final nextText = '${originalText}a${'x' * (i + 1)}';
        editable.updateEditingValue(
          TextEditingValue(
            text: nextText,
            selection: TextSelection.collapsed(offset: nextText.length),
          ),
        );
        await tester.pump();
      }
      // Cursor-only move.
      editable.updateEditingValue(
        editable.textEditingValue.copyWith(
          selection: const TextSelection.collapsed(offset: 0),
        ),
      );
      await tester.pump();
      expect(tabBuilds, 0);

      // Trigger a non-conflict save error, then verify editing clears it and rebuilds.
      transport.onWriteFile = (path, content, expectedMtimeMs, force) async {
        throw const SuperAgentApiException(500, 'disk full');
      };
      await tester.tap(find.byKey(const Key('shell.fileBrowser.saveEdit')));
      await tester.pumpAndSettle();
      expect(find.textContaining('disk full'), findsOneWidget);

      tabBuilds = 0;
      editable.updateEditingValue(
        const TextEditingValue(
          text: '${originalText}after-error',
          selection: TextSelection.collapsed(offset: originalText.length + 11),
        ),
      );
      await tester.pump();
      expect(tabBuilds, 1);
      expect(find.textContaining('disk full'), findsNothing);

      // Reverting text back to original flips isDirty true -> false and rebuilds.
      tabBuilds = 0;
      editable.updateEditingValue(
        const TextEditingValue(
          text: originalText,
          selection: TextSelection.collapsed(offset: originalText.length),
        ),
      );
      await tester.pump();
      expect(tabBuilds, 1);
      expect(
        find.byKey(const Key('shell.fileBrowser.unsavedBadge')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'typing on a 2500-line file keeps gutter bounded and avoids tab rebuilds',
    (tester) async {
      final transport = buildTransport();
      final longText = List.generate(
        2500,
        (i) => 'const line${i + 1} = "sample line content ${i + 1}";',
      ).join('\n');
      transport.filePreviews['/repo/app/README.md'] = FsFilePreviewView(
        path: '/repo/app/README.md',
        name: 'README.md',
        kind: 'text',
        encoding: 'utf8',
        sizeBytes: longText.length,
        mtimeMs: 1000,
        truncated: false,
        content: longText,
      );
      final editor = _RecordingExternalEditor();
      var tabBuilds = 0;
      await pumpFileBrowser(
        tester,
        transport: transport,
        externalEditor: editor,
        onTabBuild: () => tabBuilds++,
      );

      await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
      await tester.pumpAndSettle();

      final editable = tester.state<EditableTextState>(
        find.byKey(const Key('shell.fileBrowser.codeEditor')),
      );

      // Warm-up edit (clean -> dirty).
      var current = '$longText!';
      editable.updateEditingValue(
        TextEditingValue(
          text: current,
          selection: TextSelection.collapsed(offset: current.length),
        ),
      );
      await tester.pump();

      tabBuilds = 0;
      const keystrokes = 10;
      final sw = Stopwatch()..start();
      for (var i = 0; i < keystrokes; i++) {
        current = '$current$i';
        editable.updateEditingValue(
          TextEditingValue(
            text: current,
            selection: TextSelection.collapsed(offset: current.length),
          ),
        );
        await tester.pump();
      }
      sw.stop();

      expect(tabBuilds, 0);
      final gutterFinder = find.byKey(
        const Key('shell.fileBrowser.editorGutter'),
      );
      final renderedGutterTexts = find
          .descendant(of: gutterFinder, matching: find.byType(Text))
          .evaluate()
          .length;
      expect(renderedGutterTexts, lessThan(100));
      // Sanity check that 10 keystrokes finish well below the unvirtualized
      // baseline (~2.3s+); generous threshold avoids CI flakiness.
      expect(sw.elapsedMilliseconds, lessThan(5000));
    },
  );

  testWidgets(
    'editor gutter stays single-line and widens dynamically for 5+ digit line numbers, large monoFontSize, and textScaler',
    (tester) async {
      final transport = buildTransport();
      final manyLines = List.generate(12000, (i) => 'l$i').join('\n');
      transport.filePreviews['/repo/app/README.md'] = FsFilePreviewView(
        path: '/repo/app/README.md',
        name: 'README.md',
        kind: 'text',
        encoding: 'utf8',
        sizeBytes: manyLines.length,
        mtimeMs: 1000,
        truncated: false,
        content: manyLines,
      );
      final editor = _RecordingExternalEditor();
      await pumpFileBrowser(
        tester,
        transport: transport,
        externalEditor: editor,
        monoFontSize: 20.0,
        textScaler: const TextScaler.linear(1.5),
      );

      await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
      await tester.pumpAndSettle();

      final gutterFinder = find.byKey(
        const Key('shell.fileBrowser.editorGutter'),
      );
      final gutterList = tester.widget<ListView>(gutterFinder);
      final prototypeText = gutterList.prototypeItem! as Text;
      expect(prototypeText.maxLines, 1);
      expect(prototypeText.softWrap, isFalse);

      final renderedTexts = tester
          .widgetList<Text>(
            find.descendant(of: gutterFinder, matching: find.byType(Text)),
          )
          .toList();
      expect(renderedTexts, isNotEmpty);
      for (final text in renderedTexts) {
        expect(text.maxLines, 1);
        expect(text.softWrap, isFalse);
      }

      // With 5-digit line numbers (12000), monoFontSize=20, and textScaler=1.5,
      // gutter width must dynamically expand well past the old 68.0 clamp.
      final gutterSize = tester.getSize(gutterFinder);
      expect(gutterSize.width, greaterThan(68.0));

      // Scroll to the bottom so 5-digit line numbers (12000) are rendered
      // without wrapping or clipping inside the prototypeItem line height.
      gutterList.controller!.jumpTo(
        gutterList.controller!.position.maxScrollExtent,
      );
      await tester.pump();

      final lastLineFinder = find.descendant(
        of: gutterFinder,
        matching: find.text('12000'),
      );
      expect(lastLineFinder, findsOneWidget);
      final firstLineHeight = tester
          .getSize(
            find
                .descendant(of: gutterFinder, matching: find.byType(Text))
                .first,
          )
          .height;
      final lastLineSize = tester.getSize(lastLineFinder);
      expect(lastLineSize.height, closeTo(firstLineHeight, 0.5));
    },
  );

  testWidgets(
    'auto-save toggle exposes a single accessible switch label and clickable text',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final transport = buildTransport();
        final editor = _RecordingExternalEditor();
        await pumpFileBrowser(
          tester,
          transport: transport,
          externalEditor: editor,
        );

        await tester.tap(find.byKey(const Key('shell.fileBrowser.editButton')));
        await tester.pumpAndSettle();

        // Only FSwitch exposes the accessible '自动保存' label (no duplicate button).
        expect(find.bySemanticsLabel('自动保存'), findsOneWidget);

        final switchFinder = find.byKey(
          const Key('shell.fileBrowser.autoSaveToggle'),
        );
        expect(tester.widget<SaSwitch>(switchFinder).value, isFalse);

        // Clicking the visible label still toggles the switch.
        await tester.tap(find.text('自动保存'));
        await tester.pumpAndSettle();
        expect(tester.widget<SaSwitch>(switchFinder).value, isTrue);
      } finally {
        semantics.dispose();
      }
    },
  );
}
