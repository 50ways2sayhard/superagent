import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/file_browser/state/file_browser_cubit.dart';

import 'support/fake_repositories.dart';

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
}
