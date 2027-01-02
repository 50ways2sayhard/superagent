import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/external_editor_io.dart';
import 'package:superagent_gui/data/repositories/preview_repository.dart';
import 'package:superagent_gui/features/file_browser/state/file_browser_cubit.dart';

import 'support/fake_repositories.dart';
import 'support/fake_transport.dart';

void main() {
  test(
    'FileBrowserCubit clamps navigation inside project root boundary',
    () async {
      final fs = FakeWorkspaceFsRepository();
      fs.fsListings['/repo/app'] = const FsListingView(
        path: '/repo/app',
        home: '/Users/alice',
        parent: '/repo',
        entries: [
          FsEntryView(name: 'lib', path: '/repo/app/lib', kind: 'dir'),
          FsEntryView(
            name: 'README.md',
            path: '/repo/app/README.md',
            kind: 'file',
          ),
        ],
      );
      fs.fsListings['/repo/app/lib'] = const FsListingView(
        path: '/repo/app/lib',
        home: '/Users/alice',
        parent: '/repo/app',
        entries: [],
      );

      final cubit = FileBrowserCubit(
        fsRepository: fs,
        searchDebounceDuration: const Duration(milliseconds: 10),
      );
      addTearDown(cubit.close);

      cubit.initialize(
        initialRoot: '/repo/app',
        isAdmin: false,
        localProjects: const [
          ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
        ],
      );
      await pumpEventQueue();

      expect(cubit.state.currentDir, '/repo/app');
      expect(cubit.state.rootBoundary, '/repo/app');
      expect(cubit.state.listings['/repo/app']?.entries.length, 2);

      // Navigating above boundary is rejected.
      cubit.navigateTo('/repo');
      await pumpEventQueue();
      expect(cubit.state.currentDir, '/repo/app');

      // Navigating inside boundary succeeds.
      cubit.navigateTo('/repo/app/lib');
      await pumpEventQueue();
      expect(cubit.state.currentDir, '/repo/app/lib');
      expect(cubit.state.listings.containsKey('/repo/app/lib'), isTrue);
    },
  );

  test(
    'FileBrowserCubit loads file preview and runs debounced search cleanly',
    () async {
      final fs = FakeWorkspaceFsRepository();
      fs.fsListings['/repo/app'] = const FsListingView(
        path: '/repo/app',
        home: '/Users/alice',
        parent: '/repo',
        entries: [],
      );
      fs.filePreviews['/repo/app/main.dart'] = const FsFilePreviewView(
        name: 'main.dart',
        path: '/repo/app/main.dart',
        sizeBytes: 18,
        truncated: false,
        content: 'void main() {}\n',
      );
      fs.searchMatches = const [
        FileSearchMatchView(
          name: 'main.dart',
          path: '/repo/app/main.dart',
          relativePath: 'main.dart',
          project: 'app',
        ),
      ];

      final cubit = FileBrowserCubit(
        fsRepository: fs,
        searchDebounceDuration: const Duration(milliseconds: 15),
      );
      addTearDown(cubit.close);

      cubit.initialize(
        initialRoot: '/repo/app',
        isAdmin: true,
        localProjects: const [
          ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
        ],
        initialPreviewPath: '/repo/app/main.dart',
      );
      await pumpEventQueue();

      expect(cubit.state.selectedFilePath, '/repo/app/main.dart');
      expect(cubit.state.preview?.content, 'void main() {}\n');

      cubit.setSearchQuery('main');
      expect(cubit.state.searching, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(cubit.state.searching, isFalse);
      expect(cubit.state.searchResults.map((e) => e.relativePath), [
        'main.dart',
      ]);

      // Closing while a debounce timer is pending leaves no hanging timers.
      cubit.setSearchQuery('pending');
      await cubit.close();
    },
  );

  test('setShowHidden clears cached listings and dirErrors and reloads currentDir plus expanded dirs', () async {
    final fs = FakeWorkspaceFsRepository();
    fs.fsListings['/repo/app'] = const FsListingView(
      path: '/repo/app',
      home: '/Users/alice',
      parent: '/repo',
      entries: [FsEntryView(name: 'src', path: '/repo/app/src', kind: 'dir')],
    );
    fs.fsListings['/repo/app/src'] = const FsListingView(
      path: '/repo/app/src',
      home: '/Users/alice',
      parent: '/repo/app',
      entries: [
        FsEntryView(
          name: 'main.dart',
          path: '/repo/app/src/main.dart',
          kind: 'file',
        ),
      ],
    );

    final cubit = FileBrowserCubit(
      fsRepository: fs,
      searchDebounceDuration: const Duration(milliseconds: 10),
    );
    addTearDown(cubit.close);

    cubit.initialize(
      initialRoot: '/repo/app',
      isAdmin: false,
      localProjects: const [
        ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
      ],
    );
    await pumpEventQueue();

    cubit.toggleExpand('/repo/app/src');
    await pumpEventQueue();
    expect(cubit.state.expanded, contains('/repo/app/src'));

    // Seed a stale error on a subdirectory to confirm setShowHidden clears dirErrors.
    fs.nextError = const SuperAgentApiException(500, 'transient');
    cubit.toggleExpand('/repo/app/broken');
    await pumpEventQueue();
    expect(cubit.state.dirErrors['/repo/app/broken'], isNotNull);

    fs.nextError = null;
    fs.listFsEntriesCalls.clear();

    await cubit.setShowHidden(true);

    expect(cubit.state.showHidden, isTrue);
    expect(cubit.state.dirErrors, isEmpty);
    expect(
      fs.listFsEntriesCalls,
      containsAll([
        (path: '/repo/app', showHidden: true),
        (path: '/repo/app/src', showHidden: true),
        (path: '/repo/app/broken', showHidden: true),
      ]),
    );
  });

  test('setSearchQuery emits searchError on failure and retrySearch reruns last query', () async {
    final fs = FakeWorkspaceFsRepository();
    fs.fsListings['/repo/app'] = const FsListingView(
      path: '/repo/app',
      home: '/Users/alice',
      parent: '/repo',
      entries: [],
    );
    fs.searchMatches = const [
      FileSearchMatchView(
        name: 'hub.ts',
        path: '/repo/app/src/hub.ts',
        relativePath: 'src/hub.ts',
        project: 'app',
      ),
    ];

    final cubit = FileBrowserCubit(
      fsRepository: fs,
      searchDebounceDuration: const Duration(milliseconds: 10),
    );
    addTearDown(cubit.close);

    cubit.initialize(
      initialRoot: '/repo/app',
      isAdmin: true,
      localProjects: const [
        ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
      ],
    );
    await pumpEventQueue();

    fs.nextError = const SuperAgentApiException(503, 'hub unavailable');
    cubit.setSearchQuery('hub');
    expect(cubit.state.searching, isTrue);
    expect(cubit.state.searchError, isNull);

    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(cubit.state.searching, isFalse);
    expect(cubit.state.searchResults, isEmpty);
    expect(cubit.state.searchError?.message, contains('hub unavailable'));
    expect(cubit.state.searchError?.retryable, isTrue);
    expect(cubit.state.searchError?.isPolicyBlocked, isFalse);

    // Recover on retry without re-typing the query.
    fs.nextError = null;
    await cubit.retrySearch();
    expect(cubit.state.searching, isFalse);
    expect(cubit.state.searchError, isNull);
    expect(cubit.state.searchResults.map((e) => e.relativePath), [
      'src/hub.ts',
    ]);

    // Clearing the query clears search results and error.
    cubit.setSearchQuery('');
    expect(cubit.state.searchResults, isEmpty);
    expect(cubit.state.searchError, isNull);
    expect(cubit.state.narrowViewingSearch, isFalse);
  });

  test('reloadAll refreshes directories and selected preview and closePreview clears selection', () async {
    final fs = FakeWorkspaceFsRepository();
    fs.fsListings['/repo/app'] = const FsListingView(
      path: '/repo/app',
      home: '/Users/alice',
      parent: '/repo',
      entries: [],
    );
    fs.filePreviews['/repo/app/README.md'] = const FsFilePreviewView(
      name: 'README.md',
      path: '/repo/app/README.md',
      sizeBytes: 12,
      truncated: false,
      content: '# Hello\n',
    );

    final cubit = FileBrowserCubit(
      fsRepository: fs,
      searchDebounceDuration: const Duration(milliseconds: 10),
    );
    addTearDown(cubit.close);

    cubit.initialize(
      initialRoot: '/repo/app',
      isAdmin: false,
      localProjects: const [
        ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
      ],
      initialPreviewPath: '/repo/app/README.md',
    );
    await pumpEventQueue();

    fs.listFsEntriesCalls.clear();
    fs.readFileCalls.clear();
    await cubit.reloadAll();
    expect(fs.listFsEntriesCalls, [(path: '/repo/app', showHidden: false)]);
    expect(fs.readFileCalls.map((c) => c.path), ['/repo/app/README.md']);

    cubit.closePreview();
    expect(cubit.state.selectedFilePath, isNull);
    expect(cubit.state.preview, isNull);
    expect(cubit.state.previewError, isNull);
  });

  test('403 responses produce non-retryable policy-blocked FileBrowserError with Chinese copy', () async {
    final fs = FakeWorkspaceFsRepository();
    fs.fsListings['/repo/app'] = const FsListingView(
      path: '/repo/app',
      home: '/Users/alice',
      parent: '/repo',
      entries: [],
    );

    final cubit = FileBrowserCubit(
      fsRepository: fs,
      searchDebounceDuration: const Duration(milliseconds: 10),
    );
    addTearDown(cubit.close);

    cubit.initialize(
      initialRoot: '/repo/app',
      isAdmin: false,
      localProjects: const [
        ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
      ],
    );
    await pumpEventQueue();

    fs.nextError = const SuperAgentApiException(
      403,
      'access to sensitive or credential files is blocked',
      {'code': 'SENSITIVE_FILE_BLOCKED'},
    );
    await cubit.loadPreview('/repo/app/.env');
    expect(cubit.state.previewError, isNotNull);
    expect(cubit.state.previewError!.retryable, isFalse);
    expect(cubit.state.previewError!.isPolicyBlocked, isTrue);
    expect(cubit.state.previewError!.code, 'SENSITIVE_FILE_BLOCKED');
    expect(cubit.state.previewError!.message, contains('安全策略限制'));

    fs.nextError = const SuperAgentApiException(
      403,
      'admin permission required to browse custom paths',
      {'code': 'CUSTOM_PATH_FORBIDDEN'},
    );
    await cubit.loadDir('/repo/app/restricted', force: true);
    final dirErr = cubit.state.dirErrors['/repo/app/restricted'];
    expect(dirErr, isNotNull);
    expect(dirErr!.retryable, isFalse);
    expect(dirErr.isPolicyBlocked, isTrue);
    expect(dirErr.message, contains('仅管理员可访问'));

    fs.nextError = const SuperAgentApiException(
      403,
      'admin permission required to search custom paths',
      {'code': 'CUSTOM_PATH_FORBIDDEN'},
    );
    cubit.setSearchQuery('secret');
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(cubit.state.searchError, isNotNull);
    expect(cubit.state.searchError!.retryable, isFalse);
    expect(cubit.state.searchError!.isPolicyBlocked, isTrue);
    expect(cubit.state.searchError!.message, contains('仅管理员可访问'));
  });

  group('inline file editing', () {
    FakeWorkspaceFsRepository buildFs() {
      final fs = FakeWorkspaceFsRepository();
      fs.fsListings['/repo/app'] = const FsListingView(
        path: '/repo/app',
        home: '/repo',
        parent: '/repo',
        entries: [
          FsEntryView(
            name: 'README.md',
            path: '/repo/app/README.md',
            kind: 'file',
            sizeBytes: 12,
          ),
        ],
      );
      fs.filePreviews['/repo/app/README.md'] = const FsFilePreviewView(
        path: '/repo/app/README.md',
        name: 'README.md',
        sizeBytes: 12,
        mtimeMs: 1000,
        kind: 'text',
        encoding: 'utf8',
        content: '# Original\n',
        truncated: false,
      );
      return fs;
    }

    test('enterEditMode, updateDraft, saveDraft updates preview metadata and clears dirty', () async {
      final fs = buildFs();
      final cubit = FileBrowserCubit(
        fsRepository: fs,
        autoSaveDebounceDuration: const Duration(milliseconds: 20),
      );
      addTearDown(cubit.close);

      cubit.initialize(
        initialRoot: '/repo/app',
        isAdmin: false,
        localProjects: const [
          ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
        ],
      );
      await pumpEventQueue();
      await cubit.loadPreview('/repo/app/README.md');

      expect(cubit.state.canEdit, isTrue);
      expect(cubit.state.isEditing, isFalse);
      expect(cubit.state.isDirty, isFalse);

      cubit.enterEditMode();
      expect(cubit.state.isEditing, isTrue);
      expect(cubit.state.isDirty, isFalse);

      cubit.updateDraft('# Updated README\n');
      expect(cubit.state.isDirty, isTrue);
      expect(cubit.state.draftContent, '# Updated README\n');

      final ok = await cubit.saveDraft();
      expect(ok, isTrue);
      expect(cubit.state.isDirty, isFalse);
      expect(cubit.state.hasConflict, isFalse);
      expect(cubit.state.saveError, isNull);
      expect(cubit.state.preview?.content, '# Updated README\n');
      expect(fs.writeFileCalls.single.content, '# Updated README\n');
      expect(fs.writeFileCalls.single.expectedMtimeMs, 1000);
      expect(fs.writeFileCalls.single.force, isFalse);
    });

    test('setAutoSave(true) debounces writes automatically', () async {
      final fs = buildFs();
      final cubit = FileBrowserCubit(
        fsRepository: fs,
        autoSaveDebounceDuration: Duration.zero,
      );
      addTearDown(cubit.close);

      cubit.initialize(
        initialRoot: '/repo/app',
        isAdmin: false,
        localProjects: const [
          ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
        ],
      );
      await pumpEventQueue();
      await cubit.loadPreview('/repo/app/README.md');

      cubit.enterEditMode();
      cubit.setAutoSave(true);
      cubit.updateDraft('auto-saved draft');
      expect(cubit.state.isDirty, isTrue);

      await pumpEventQueue();
      expect(cubit.state.isDirty, isFalse);
      expect(fs.writeFileCalls.last.content, 'auto-saved draft');
    });

    test('saveDraft clears saving and handles errors when preview.path is canonicalized (symlink / macOS /private/var)', () async {
      final fs = FakeWorkspaceFsRepository();
      fs.fsListings['/var/app'] = const FsListingView(
        path: '/var/app',
        home: '/var',
        parent: '/var',
        entries: [
          FsEntryView(
            name: 'README.md',
            path: '/var/app/README.md',
            kind: 'file',
            sizeBytes: 8,
          ),
        ],
      );
      // Server returns canonicalized realpath (/private/var/...) while UI selected /var/...
      fs.filePreviews['/var/app/README.md'] = const FsFilePreviewView(
        path: '/private/var/app/README.md',
        name: 'README.md',
        sizeBytes: 8,
        mtimeMs: 1000,
        kind: 'text',
        encoding: 'utf8',
        content: '# Hello\n',
        truncated: false,
      );
      fs.filePreviews['/private/var/app/README.md'] =
          fs.filePreviews['/var/app/README.md']!;

      final cubit = FileBrowserCubit(fsRepository: fs);
      addTearDown(cubit.close);

      cubit.initialize(
        initialRoot: '/var/app',
        isAdmin: false,
        localProjects: const [
          ProjectView(name: 'app', kind: 'local', path: '/var/app'),
        ],
      );
      await pumpEventQueue();
      await cubit.loadPreview('/var/app/README.md');

      expect(cubit.state.selectedFilePath, '/var/app/README.md');
      expect(cubit.state.preview?.path, '/private/var/app/README.md');

      cubit.enterEditMode();
      cubit.updateDraft('# Canonicalized save\n');
      final ok = await cubit.saveDraft();

      expect(ok, isTrue);
      expect(cubit.state.saving, isFalse);
      expect(cubit.state.isDirty, isFalse);
      expect(cubit.state.preview?.content, '# Canonicalized save\n');
      expect(
        cubit.state.listings['/var/app']?.entries.single.sizeBytes,
        '# Canonicalized save\n'.length,
      );

      // Error path (409 conflict) must also clear saving and surface conflict.
      cubit.updateDraft('# Another edit\n');
      fs.filePreviews['/private/var/app/README.md'] = const FsFilePreviewView(
        path: '/private/var/app/README.md',
        name: 'README.md',
        sizeBytes: 10,
        mtimeMs: 9999,
        kind: 'text',
        encoding: 'utf8',
        content: 'external!\n',
        truncated: false,
      );
      final conflictOk = await cubit.saveDraft();
      expect(conflictOk, isFalse);
      expect(cubit.state.saving, isFalse);
      expect(cubit.state.hasConflict, isTrue);
    });

    test('409 FILE_CONFLICT sets hasConflict and supports force overwrite or reloadFromDisk', () async {
      final fs = buildFs();
      final cubit = FileBrowserCubit(
        fsRepository: fs,
        autoSaveDebounceDuration: const Duration(milliseconds: 20),
      );
      addTearDown(cubit.close);

      cubit.initialize(
        initialRoot: '/repo/app',
        isAdmin: false,
        localProjects: const [
          ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
        ],
      );
      await pumpEventQueue();
      await cubit.loadPreview('/repo/app/README.md');

      cubit.enterEditMode();
      cubit.updateDraft('local conflicting change');

      // Simulate external disk modification by updating stored mtime.
      fs.filePreviews['/repo/app/README.md'] = const FsFilePreviewView(
        path: '/repo/app/README.md',
        name: 'README.md',
        sizeBytes: 15,
        mtimeMs: 9999,
        kind: 'text',
        encoding: 'utf8',
        content: 'disk version\n',
        truncated: false,
      );

      final firstSave = await cubit.saveDraft();
      expect(firstSave, isFalse);
      expect(cubit.state.hasConflict, isTrue);
      expect(cubit.state.isDirty, isTrue);

      // Force overwrite resolves conflict.
      final forcedSave = await cubit.saveDraft(force: true);
      expect(forcedSave, isTrue);
      expect(cubit.state.hasConflict, isFalse);
      expect(cubit.state.isDirty, isFalse);
      expect(fs.writeFileCalls.last.force, isTrue);
      expect(fs.writeFileCalls.last.content, 'local conflicting change');

      // Reload from disk discards local edits and restores newer disk content.
      cubit.updateDraft('discardable local edit');
      fs.filePreviews['/repo/app/README.md'] = const FsFilePreviewView(
        path: '/repo/app/README.md',
        name: 'README.md',
        sizeBytes: 24,
        mtimeMs: 12000,
        kind: 'text',
        encoding: 'utf8',
        content: 'newer disk content v2\n',
        truncated: false,
      );
      final reloaded = await cubit.reloadFromDisk();
      expect(reloaded, isNotNull);
      expect(cubit.state.hasConflict, isFalse);
      expect(cubit.state.isDirty, isFalse);
      expect(cubit.state.isEditing, isFalse);
      expect(cubit.state.preview?.content, 'newer disk content v2\n');
    });

    test(
      '403 SENSITIVE_FILE_BLOCKED surfaces saveError and keeps draft',
      () async {
        final fs = buildFs();
        final cubit = FileBrowserCubit(fsRepository: fs);
        addTearDown(cubit.close);

        cubit.initialize(
          initialRoot: '/repo/app',
          isAdmin: false,
          localProjects: const [
            ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
          ],
        );
        await pumpEventQueue();
        await cubit.loadPreview('/repo/app/README.md');

        cubit.enterEditMode();
        cubit.updateDraft('secret change');
        fs.nextError = const SuperAgentApiException(
          403,
          'writing to sensitive or credential files is blocked',
          {'code': 'SENSITIVE_FILE_BLOCKED'},
        );

        final ok = await cubit.saveDraft();
        expect(ok, isFalse);
        expect(cubit.state.hasConflict, isFalse);
        expect(cubit.state.saveError, isNotNull);
        expect(cubit.state.saveError!.code, 'SENSITIVE_FILE_BLOCKED');
        expect(cubit.state.saveError!.message, contains('敏感'));
        expect(cubit.state.isDirty, isTrue);
      },
    );

    test(
      'canEdit is false for truncated, binary, and image previews',
      () async {
        final fs = buildFs();
        fs.filePreviews['/repo/app/big.txt'] = const FsFilePreviewView(
          path: '/repo/app/big.txt',
          name: 'big.txt',
          kind: 'text',
          encoding: 'utf8',
          sizeBytes: 600000,
          mtimeMs: 1000,
          truncated: true,
          content: 'partial',
        );
        fs.filePreviews['/repo/app/bin.dat'] = const FsFilePreviewView(
          path: '/repo/app/bin.dat',
          name: 'bin.dat',
          kind: 'binary',
          sizeBytes: 128,
          mtimeMs: 1000,
          truncated: false,
        );
        fs.filePreviews['/repo/app/pic.png'] = const FsFilePreviewView(
          path: '/repo/app/pic.png',
          name: 'pic.png',
          kind: 'image',
          sizeBytes: 1024,
          mtimeMs: 1000,
          truncated: false,
          mime: 'image/png',
        );
        final cubit = FileBrowserCubit(fsRepository: fs);
        addTearDown(cubit.close);

        cubit.initialize(
          initialRoot: '/repo/app',
          isAdmin: false,
          localProjects: const [
            ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
          ],
        );
        await pumpEventQueue();

        await cubit.loadPreview('/repo/app/big.txt');
        expect(cubit.state.canEdit, isFalse);
        cubit.enterEditMode();
        expect(cubit.state.isEditing, isFalse);

        await cubit.loadPreview('/repo/app/bin.dat');
        expect(cubit.state.canEdit, isFalse);

        await cubit.loadPreview('/repo/app/pic.png');
        expect(cubit.state.canEdit, isFalse);
      },
    );

    test('loadPreview does not return stale preview while another file is still loading', () async {
      final fs = buildFs();
      final secondCompleter = Completer<FsFilePreviewView>();
      final cubit = FileBrowserCubit(fsRepository: fs);
      addTearDown(cubit.close);

      cubit.initialize(
        initialRoot: '/repo/app',
        isAdmin: false,
        localProjects: const [
          ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
        ],
      );
      await pumpEventQueue();
      await cubit.loadPreview('/repo/app/README.md');
      expect(cubit.state.preview?.path, '/repo/app/README.md');

      fs.onReadFile = (path, {maxBytes}) {
        if (path == '/repo/app/other.txt') {
          return secondCompleter.future;
        }
        return Future.value(fs.filePreviews[path]!);
      };

      // Start loading other.txt; previewLoading is now true while state.preview
      // still holds README.md.
      final firstLoad = cubit.loadPreview('/repo/app/other.txt');
      expect(cubit.state.previewLoading, isTrue);
      expect(cubit.state.selectedFilePath, '/repo/app/other.txt');

      // Requesting other.txt again while still loading must NOT return
      // README.md's stale preview.
      final secondLoad = cubit.loadPreview('/repo/app/other.txt');
      secondCompleter.complete(
        const FsFilePreviewView(
          path: '/repo/app/other.txt',
          name: 'other.txt',
          sizeBytes: 5,
          mtimeMs: 2000,
          kind: 'text',
          encoding: 'utf8',
          content: 'other',
          truncated: false,
        ),
      );

      final results = await Future.wait([firstLoad, secondLoad]);
      expect(results[0]?.path, '/repo/app/other.txt');
      expect(results[1]?.path, '/repo/app/other.txt');
    });

    test(
      'buildLinuxRevealDbusArgs uses --print-reply and percent-encodes commas',
      () {
        final args = buildLinuxRevealDbusArgs('/tmp/dir,with/file,name.txt');
        expect(args, contains('--print-reply'));
        final uriArg = args.firstWhere((a) => a.startsWith('array:string:'));
        expect(uriArg, isNot(contains(',')));
        expect(uriArg, contains('%2C'));
      },
    );

    test('launchConfigWorkspaceRoot matches only workspace launch.json', () {
      expect(
        FileBrowserCubit.launchConfigWorkspaceRoot(
          '/repo/app/.superagent/launch.json',
        ),
        '/repo/app',
      );
      expect(
        FileBrowserCubit.launchConfigWorkspaceRoot(
          '/repo/app/.SUPERAGENT/LAUNCH.JSON',
        ),
        isNull,
      );
      expect(
        FileBrowserCubit.launchConfigWorkspaceRoot(
          r'C:\repo\app\.SUPERAGENT\LAUNCH.JSON',
        ),
        'C:/repo/app',
      );
      expect(
        FileBrowserCubit.launchConfigWorkspaceRoot('/.superagent/launch.json'),
        isNull,
      );
      expect(
        FileBrowserCubit.launchConfigWorkspaceRoot(
          '/repo/app/.superagent/plans/p1.md',
        ),
        isNull,
      );
      expect(
        FileBrowserCubit.launchConfigWorkspaceRoot('/repo/app/launch.json'),
        isNull,
      );
    });

    test('saveDraft routes .superagent/launch.json to preview/save-config instead of fs/write', () async {
      const launchPath = '/repo/app/.superagent/launch.json';
      final fs = FakeWorkspaceFsRepository();
      fs.fsListings['/repo/app'] = const FsListingView(
        path: '/repo/app',
        home: '/Users/alice',
        parent: '/repo',
        entries: [
          FsEntryView(
            name: '.superagent',
            path: '/repo/app/.superagent',
            kind: 'dir',
          ),
        ],
      );
      fs.filePreviews[launchPath] = const FsFilePreviewView(
        name: 'launch.json',
        path: launchPath,
        sizeBytes: 56,
        mtimeMs: 1000,
        kind: 'text',
        encoding: 'utf8',
        truncated: false,
        content: '{"version":1,"autoVerify":true,"servers":[]}\n',
      );
      var fsWriteCalled = false;
      fs.onWriteFile = (path, content, expectedMtimeMs, force) async {
        fsWriteCalled = true;
        throw const SuperAgentApiException(
          403,
          'access to sensitive or credential files is blocked',
          {'code': 'SENSITIVE_FILE_BLOCKED'},
        );
      };

      final transport = FakeTransport();
      final previewRepo = TransportPreviewRepository(transport);

      final cubit = FileBrowserCubit(
        fsRepository: fs,
        previewRepository: previewRepo,
        autoSaveDebounceDuration: const Duration(milliseconds: 10),
      );
      addTearDown(cubit.close);

      cubit.initialize(
        initialRoot: '/repo/app',
        isAdmin: true,
        localProjects: const [
          ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
        ],
        initialPreviewPath: launchPath,
      );
      await pumpEventQueue();

      cubit.enterEditMode();
      cubit.setAutoSave(true);

      const updatedJson =
          '{"version":1,"autoVerify":true,"servers":[{"name":"web","command":"npm run dev","cwd":".","port":3000,"url":"http://localhost:3000"}]}';
      final canonicalFormatted =
          '${const JsonEncoder.withIndent('  ').convert(jsonDecode(updatedJson))}\n';
      fs.onReadFile = (path, {maxBytes}) async {
        if (path == launchPath && transport.calls.isNotEmpty) {
          return FsFilePreviewView(
            name: 'launch.json',
            path: launchPath,
            sizeBytes: utf8.encode(canonicalFormatted).length,
            mtimeMs: 2000,
            kind: 'text',
            encoding: 'utf8',
            truncated: false,
            content: canonicalFormatted,
          );
        }
        return fs.filePreviews[path]!;
      };

      cubit.updateDraft(updatedJson);
      // Auto-save must NOT fire for .superagent/launch.json.
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(transport.calls, isEmpty);
      expect(fsWriteCalled, isFalse);

      // Explicit save routes through preview/save-config with confirmed: true.
      final saved = await cubit.saveDraft();
      expect(saved, isTrue);
      expect(fsWriteCalled, isFalse);
      expect(transport.calls, ['preview/save-config:true']);
      expect(transport.currentPreviewState?.workspaceRoot, '/repo/app');
      expect(transport.currentPreviewState?.servers.length, 1);
      expect(transport.currentPreviewState?.servers.first.name, 'web');
      expect(cubit.state.isDirty, isFalse);
      expect(cubit.state.preview?.content, canonicalFormatted);
      expect(cubit.state.draftContent, canonicalFormatted);
      expect(cubit.state.saveError, isNull);
    });

    test('saveDraft detects external mtime conflict on .superagent/launch.json and honors force', () async {
      const launchPath = '/repo/app/.superagent/launch.json';
      final fs = FakeWorkspaceFsRepository();
      fs.fsListings['/repo/app'] = const FsListingView(
        path: '/repo/app',
        home: '/Users/alice',
        parent: '/repo',
        entries: [],
      );
      fs.filePreviews[launchPath] = const FsFilePreviewView(
        name: 'launch.json',
        path: launchPath,
        sizeBytes: 44,
        mtimeMs: 1000,
        kind: 'text',
        encoding: 'utf8',
        truncated: false,
        content: '{"version":1,"autoVerify":true,"servers":[]}\n',
      );
      final transport = FakeTransport();
      final cubit = FileBrowserCubit(
        fsRepository: fs,
        previewRepository: TransportPreviewRepository(transport),
      );
      addTearDown(cubit.close);

      cubit.initialize(
        initialRoot: '/repo/app',
        isAdmin: true,
        localProjects: const [
          ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
        ],
        initialPreviewPath: launchPath,
      );
      await pumpEventQueue();

      cubit.enterEditMode();
      const updatedJson =
          '{"version":1,"autoVerify":false,"servers":[{"name":"web","command":"npm run dev","port":3000}]}';
      cubit.updateDraft(updatedJson);

      // Simulate external disk edit before save.
      fs.filePreviews[launchPath] = const FsFilePreviewView(
        name: 'launch.json',
        path: launchPath,
        sizeBytes: 45,
        mtimeMs: 9999,
        kind: 'text',
        encoding: 'utf8',
        truncated: false,
        content: '{"version":1,"autoVerify":false,"servers":[]}\n',
      );

      final blocked = await cubit.saveDraft();
      expect(blocked, isFalse);
      expect(cubit.state.hasConflict, isTrue);
      expect(cubit.state.saveError?.code, 'FILE_CONFLICT');
      expect(transport.calls, isEmpty);

      // Force overwrite bypasses the mtime check.
      final forced = await cubit.saveDraft(force: true);
      expect(forced, isTrue);
      expect(cubit.state.hasConflict, isFalse);
      expect(cubit.state.saveError, isNull);
      expect(transport.calls, ['preview/save-config:true']);
    });

    test('saveDraft rejects invalid .superagent/launch.json before calling preview/save-config or fs/write', () async {
      const launchPath = '/repo/app/.superagent/launch.json';
      final fs = FakeWorkspaceFsRepository();
      fs.fsListings['/repo/app'] = const FsListingView(
        path: '/repo/app',
        home: '/Users/alice',
        parent: '/repo',
        entries: [],
      );
      fs.filePreviews[launchPath] = const FsFilePreviewView(
        name: 'launch.json',
        path: launchPath,
        sizeBytes: 44,
        mtimeMs: 1000,
        kind: 'text',
        encoding: 'utf8',
        truncated: false,
        content: '{"version":1,"autoVerify":true,"servers":[]}\n',
      );
      final transport = FakeTransport();
      final cubit = FileBrowserCubit(
        fsRepository: fs,
        previewRepository: TransportPreviewRepository(transport),
      );
      addTearDown(cubit.close);

      cubit.initialize(
        initialRoot: '/repo/app',
        isAdmin: true,
        localProjects: const [
          ProjectView(name: 'app', kind: 'local', path: '/repo/app'),
        ],
        initialPreviewPath: launchPath,
      );
      await pumpEventQueue();

      cubit.enterEditMode();
      final invalidDrafts = [
        '{not valid json',
        '{"version":2,"servers":[]}',
        '{"version":1,"servers":[],"unknownRoot":true}',
        '{"version":1,"servers":[{"name":"web","command":"npm run dev","port":3000,"readyTimeoutMs":"5000"}]}',
        '{"version":1,"servers":[{"name":"web","command":"npm run dev","port":3000,"cwd":123}]}',
        '{"version":1,"servers":[{"name":"web","command":"npm run dev","port":3000,"url":123}]}',
        '{"version":1,"servers":[{"name":"web","command":"npm run dev","port":3000,"framework":123}]}',
        '{"version":1,"servers":[{"name":"web","command":"npm run dev","port":3000,"readyPath":false}]}',
        '{"version":1,"servers":[{"name":"web","command":"npm run dev","port":3000,"autoVerify":"yes"}]}',
        '{"version":1,"servers":[{"name":"web","command":"npm run dev","port":3000,"env":{"PORT":3000}}]}',
        '{"version":1,"servers":[{"name":"web","command":"npm run dev","port":3000,"env":"invalid"}]}',
        '{"version":1,"servers":[{"name":"web","command":"npm run dev","port":3000,"extraField":"keep"}]}',
      ];
      for (final draft in invalidDrafts) {
        cubit.updateDraft(draft);
        expect(
          await cubit.saveDraft(),
          isFalse,
          reason: 'should reject: $draft',
        );
        expect(
          cubit.state.saveError?.code,
          'INVALID_LAUNCH_CONFIG',
          reason: 'expected INVALID_LAUNCH_CONFIG for: $draft',
        );
        expect(
          transport.calls,
          isEmpty,
          reason: 'must not call backend: $draft',
        );
      }
    });
  });
}
