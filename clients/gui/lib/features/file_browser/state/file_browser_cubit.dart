import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../data/repositories/workspace_fs_repository.dart';
import '../../../data/sync/connection_session_port.dart';

/// Structured error state for file browser directory, preview, and search calls.
class FileBrowserError extends Equatable {
  final String message;
  final bool retryable;
  final bool isPolicyBlocked;
  final String? code;

  const FileBrowserError({
    required this.message,
    required this.retryable,
    this.isPolicyBlocked = false,
    this.code,
  });

  factory FileBrowserError.fromException(
    Object error, {
    String? fallbackPrefix,
  }) {
    final message = formatHubError(error, fallbackPrefix: fallbackPrefix);
    if (error is SuperAgentApiException) {
      final code = error.details?['code']?.toString();
      if (error.status == 403) {
        return FileBrowserError(
          message: message,
          retryable: false,
          isPolicyBlocked: true,
          code: code,
        );
      }
      if (error.status == 401) {
        return FileBrowserError(
          message: message,
          retryable: false,
          isPolicyBlocked: false,
          code: code,
        );
      }
      return FileBrowserError(
        message: message,
        retryable: true,
        isPolicyBlocked: false,
        code: code,
      );
    }
    return FileBrowserError(
      message: message,
      retryable: true,
      isPolicyBlocked: false,
    );
  }

  @override
  List<Object?> get props => [message, retryable, isPolicyBlocked, code];
}

/// Immutable state for a Right Dock file browser tab.
class FileBrowserState extends Equatable {
  final String? currentDir;
  final Map<String, FsListingView> listings;
  final Set<String> loadingDirs;
  final Map<String, FileBrowserError> dirErrors;
  final Set<String> expanded;
  final bool showHidden;
  final String? rootBoundary;
  final bool browsingHome;

  final String? selectedFilePath;
  final FsFilePreviewView? preview;
  final bool previewLoading;
  final FileBrowserError? previewError;

  final List<FileSearchMatchView> searchResults;
  final bool searching;
  final FileBrowserError? searchError;
  final bool narrowViewingSearch;

  const FileBrowserState({
    this.currentDir,
    this.listings = const {},
    this.loadingDirs = const {},
    this.dirErrors = const {},
    this.expanded = const {},
    this.showHidden = false,
    this.rootBoundary,
    this.browsingHome = false,
    this.selectedFilePath,
    this.preview,
    this.previewLoading = false,
    this.previewError,
    this.searchResults = const [],
    this.searching = false,
    this.searchError,
    this.narrowViewingSearch = false,
  });

  /// The parent directory the user may navigate to, or null when already at
  /// (or the parent lies outside) the root boundary.
  String? get effectiveParent {
    final dir = currentDir;
    if (dir == null) return null;
    if (rootBoundary != null && dir == rootBoundary) return null;
    final parent = listings[dir]?.parent;
    if (parent == null) return null;
    if (!FileBrowserCubit.isPathWithinBoundary(parent, rootBoundary)) {
      return null;
    }
    return parent;
  }

  FileBrowserState copyWith({
    String? currentDir,
    bool clearCurrentDir = false,
    Map<String, FsListingView>? listings,
    Set<String>? loadingDirs,
    Map<String, FileBrowserError>? dirErrors,
    Set<String>? expanded,
    bool? showHidden,
    String? rootBoundary,
    bool clearRootBoundary = false,
    bool? browsingHome,
    String? selectedFilePath,
    bool clearSelectedFilePath = false,
    FsFilePreviewView? preview,
    bool clearPreview = false,
    bool? previewLoading,
    FileBrowserError? previewError,
    bool clearPreviewError = false,
    List<FileSearchMatchView>? searchResults,
    bool? searching,
    FileBrowserError? searchError,
    bool clearSearchError = false,
    bool? narrowViewingSearch,
  }) {
    return FileBrowserState(
      currentDir: clearCurrentDir ? null : (currentDir ?? this.currentDir),
      listings: listings ?? this.listings,
      loadingDirs: loadingDirs ?? this.loadingDirs,
      dirErrors: dirErrors ?? this.dirErrors,
      expanded: expanded ?? this.expanded,
      showHidden: showHidden ?? this.showHidden,
      rootBoundary: clearRootBoundary
          ? null
          : (rootBoundary ?? this.rootBoundary),
      browsingHome: browsingHome ?? this.browsingHome,
      selectedFilePath: clearSelectedFilePath
          ? null
          : (selectedFilePath ?? this.selectedFilePath),
      preview: clearPreview ? null : (preview ?? this.preview),
      previewLoading: previewLoading ?? this.previewLoading,
      previewError: clearPreviewError
          ? null
          : (previewError ?? this.previewError),
      searchResults: searchResults ?? this.searchResults,
      searching: searching ?? this.searching,
      searchError: clearSearchError ? null : (searchError ?? this.searchError),
      narrowViewingSearch: narrowViewingSearch ?? this.narrowViewingSearch,
    );
  }

  @override
  List<Object?> get props => [
    currentDir,
    listings,
    loadingDirs,
    dirErrors,
    expanded,
    showHidden,
    rootBoundary,
    browsingHome,
    selectedFilePath,
    preview,
    previewLoading,
    previewError,
    searchResults,
    searching,
    searchError,
    narrowViewingSearch,
  ];
}

/// Owns directory listings, file preview loading, root boundary clamping, and
/// debounced workspace search for a single File Browser tab.
class FileBrowserCubit extends Cubit<FileBrowserState> {
  final ConnectionSessionPort? _sessionPort;
  final WorkspaceFsRepository? _explicitRepo;
  final Duration searchDebounceDuration;

  Timer? _searchDebounce;
  int _searchSeq = 0;
  String _lastSearchQuery = '';

  FileBrowserCubit({
    ConnectionSessionPort? sessionPort,
    WorkspaceFsRepository? fsRepository,
    this.searchDebounceDuration = const Duration(milliseconds: 300),
  }) : assert(
         sessionPort != null || fsRepository != null,
         'Either sessionPort or fsRepository must be provided',
       ),
       _sessionPort = sessionPort,
       _explicitRepo = fsRepository,
       super(const FileBrowserState());

  WorkspaceFsRepository? get _repo =>
      _explicitRepo ?? _sessionPort?.currentSession.repositories?.workspaceFs;

  /// Pure boundary check: true when [path] is equal to or strictly inside [boundary].
  static bool isPathWithinBoundary(String path, String? boundary) {
    if (boundary == null || boundary.isEmpty) return true;
    final norm = path.endsWith('/') && path.length > 1
        ? path.substring(0, path.length - 1)
        : path;
    final bNorm = boundary.endsWith('/') && boundary.length > 1
        ? boundary.substring(0, boundary.length - 1)
        : boundary;
    return norm == bNorm || norm.startsWith('$bNorm/');
  }

  /// Resolves the longest local project root containing [path].
  static ProjectView? projectForPath(
    String path,
    Iterable<ProjectView> localProjects,
  ) {
    ProjectView? best;
    var bestLen = -1;
    for (final p in localProjects) {
      final root = p.path?.trim() ?? '';
      if (root.isEmpty) continue;
      if ((path == root || path.startsWith('$root/')) &&
          root.length > bestLen) {
        best = p;
        bestLen = root.length;
      }
    }
    return best;
  }

  /// Computes the navigation boundary for [dir]: the owning project root when
  /// browsing inside a project, or the resolved home directory when an admin
  /// browses '~'. Falls back to [dir] itself so navigation can never climb
  /// above the directory the user explicitly chose as root.
  String _computeBoundary(
    String dir, {
    required bool browsingHome,
    required Iterable<ProjectView> localProjects,
  }) {
    if (browsingHome) {
      final home =
          state.listings[dir]?.home ?? state.listings[state.currentDir]?.home;
      if (home != null && home.trim().isNotEmpty) return home.trim();
      return '~';
    }
    return projectForPath(dir, localProjects)?.path?.trim() ?? dir;
  }

  /// Initializes root directory, boundary, and optional initial file preview.
  void initialize({
    required String? initialRoot,
    required bool isAdmin,
    required List<ProjectView> localProjects,
    String? initialPreviewPath,
  }) {
    var root = initialRoot?.trim();
    if (!isAdmin &&
        root != null &&
        root.isNotEmpty &&
        projectForPath(root, localProjects) == null) {
      root = localProjects.firstOrNull?.path?.trim();
    }
    var browsingHome = root == '~';
    if (root == null || root.isEmpty) {
      root = localProjects.firstOrNull?.path?.trim();
      if (root == null && isAdmin) {
        root = '~';
        browsingHome = true;
      }
    }
    final boundary = root == null
        ? null
        : _computeBoundary(
            root,
            browsingHome: browsingHome,
            localProjects: localProjects,
          );
    emit(
      state.copyWith(
        currentDir: root,
        clearCurrentDir: root == null,
        rootBoundary: boundary,
        clearRootBoundary: boundary == null,
        browsingHome: browsingHome,
      ),
    );
    if (root != null) {
      unawaited(loadDir(root));
    }
    final previewPath = initialPreviewPath?.trim();
    if (previewPath != null && previewPath.isNotEmpty) {
      unawaited(loadPreview(previewPath));
    }
  }

  Future<FsListingView?> loadDir(String dir, {bool force = false}) async {
    final repo = _repo;
    if (repo == null) return null;
    if (!force && state.listings.containsKey(dir)) return state.listings[dir];
    if (state.loadingDirs.contains(dir)) return null;

    final nextLoading = {...state.loadingDirs, dir};
    final nextErrors = Map<String, FileBrowserError>.from(state.dirErrors)
      ..remove(dir);
    emit(state.copyWith(loadingDirs: nextLoading, dirErrors: nextErrors));
    try {
      final listing = await repo.listFsEntries(
        path: dir,
        showHidden: state.showHidden,
      );
      if (isClosed) return null;
      final updatedListings = Map<String, FsListingView>.from(state.listings)
        ..[dir] = listing;
      final updatedLoading = Set<String>.from(state.loadingDirs)..remove(dir);
      var nextBoundary = state.rootBoundary;
      if (state.browsingHome &&
          (nextBoundary == null || nextBoundary == '~') &&
          listing.home.trim().isNotEmpty) {
        nextBoundary = listing.home.trim();
      }
      emit(
        state.copyWith(
          listings: updatedListings,
          loadingDirs: updatedLoading,
          rootBoundary: nextBoundary,
        ),
      );
      return listing;
    } catch (e) {
      if (isClosed) return null;
      final updatedLoading = Set<String>.from(state.loadingDirs)..remove(dir);
      final updatedErrors = Map<String, FileBrowserError>.from(state.dirErrors)
        ..[dir] = FileBrowserError.fromException(e, fallbackPrefix: '加载目录失败');
      emit(
        state.copyWith(loadingDirs: updatedLoading, dirErrors: updatedErrors),
      );
      return null;
    }
  }

  Future<FsFilePreviewView?> loadPreview(
    String path, {
    bool force = false,
  }) async {
    if (state.narrowViewingSearch) {
      emit(state.copyWith(narrowViewingSearch: false));
    }
    final repo = _repo;
    if (repo == null) return null;
    if (!force &&
        state.selectedFilePath == path &&
        state.preview?.path == path) {
      return state.preview;
    }
    emit(
      state.copyWith(
        selectedFilePath: path,
        previewLoading: true,
        clearPreviewError: true,
        narrowViewingSearch: false,
      ),
    );
    try {
      final preview = await repo.readFile(path: path);
      if (isClosed || state.selectedFilePath != path) return null;
      emit(state.copyWith(preview: preview, previewLoading: false));
      return preview;
    } catch (e) {
      if (isClosed || state.selectedFilePath != path) return null;
      emit(
        state.copyWith(
          clearPreview: true,
          previewLoading: false,
          previewError: FileBrowserError.fromException(
            e,
            fallbackPrefix: '读取文件失败',
          ),
        ),
      );
      return null;
    }
  }

  Future<List<FileSearchMatchView>> searchFilesNow({
    required String path,
    required String query,
    int limit = 20,
  }) async {
    final repo = _repo;
    if (repo == null) return const [];
    return repo.searchFiles(path: path, query: query, limit: limit);
  }

  Future<void> _executeSearch({required String query, required int seq}) async {
    final repo = _repo;
    final dir = state.currentDir;
    if (isClosed || seq != _searchSeq) return;
    if (repo == null || dir == null) {
      emit(state.copyWith(searching: false));
      return;
    }
    try {
      final results = await repo.searchFiles(
        path: dir,
        query: query,
        limit: 20,
      );
      if (isClosed || seq != _searchSeq) return;
      emit(
        state.copyWith(
          searchResults: results,
          searching: false,
          clearSearchError: true,
        ),
      );
    } catch (e) {
      if (isClosed || seq != _searchSeq) return;
      emit(
        state.copyWith(
          searchResults: const [],
          searching: false,
          searchError: FileBrowserError.fromException(
            e,
            fallbackPrefix: '搜索文件失败',
          ),
        ),
      );
    }
  }

  void setSearchQuery(String rawQuery) {
    _searchDebounce?.cancel();
    final seq = ++_searchSeq;
    final query = rawQuery.trim();
    _lastSearchQuery = query;
    if (query.isEmpty) {
      emit(
        state.copyWith(
          searchResults: const [],
          searching: false,
          clearSearchError: true,
          narrowViewingSearch: false,
        ),
      );
      return;
    }
    emit(
      state.copyWith(
        searching: true,
        clearSearchError: true,
        narrowViewingSearch: true,
      ),
    );
    _searchDebounce = Timer(searchDebounceDuration, () {
      unawaited(_executeSearch(query: query, seq: seq));
    });
  }

  Future<void> retrySearch() async {
    final query = _lastSearchQuery.trim();
    if (query.isEmpty) return;
    _searchDebounce?.cancel();
    final seq = ++_searchSeq;
    emit(
      state.copyWith(
        searching: true,
        clearSearchError: true,
        narrowViewingSearch: true,
      ),
    );
    await _executeSearch(query: query, seq: seq);
  }

  void exitNarrowSearch() {
    if (!state.narrowViewingSearch) return;
    emit(state.copyWith(narrowViewingSearch: false));
  }

  void toggleExpand(String dir) {
    final next = Set<String>.from(state.expanded);
    if (next.contains(dir)) {
      next.remove(dir);
    } else {
      next.add(dir);
      unawaited(loadDir(dir));
    }
    emit(state.copyWith(expanded: next));
  }

  Future<void> setShowHidden(bool showHidden) async {
    final dirsToReload = <String>{
      if (state.currentDir != null) state.currentDir!,
      ...state.expanded,
    };
    emit(
      state.copyWith(
        showHidden: showHidden,
        listings: const {},
        dirErrors: const {},
      ),
    );
    await Future.wait(dirsToReload.map((d) => loadDir(d, force: true)));
  }

  Future<void> reloadAll() async {
    final dirsToReload = <String>{
      if (state.currentDir != null) state.currentDir!,
      ...state.listings.keys,
      ...state.expanded,
    };
    final selectedFile = state.selectedFilePath;
    emit(state.copyWith(listings: const {}, dirErrors: const {}));
    await Future.wait(dirsToReload.map((d) => loadDir(d, force: true)));
    if (selectedFile != null && !isClosed) {
      await loadPreview(selectedFile, force: true);
    }
  }

  void closePreview() {
    emit(
      state.copyWith(
        clearSelectedFilePath: true,
        clearPreview: true,
        previewLoading: false,
        clearPreviewError: true,
      ),
    );
  }

  void navigateTo(
    String dir, {
    bool fromRootSelector = false,
    List<ProjectView> localProjects = const [],
  }) {
    if (!fromRootSelector && !isPathWithinBoundary(dir, state.rootBoundary)) {
      return;
    }
    final nextBrowsingHome = fromRootSelector ? dir == '~' : state.browsingHome;
    final nextBoundary = fromRootSelector
        ? _computeBoundary(
            dir,
            browsingHome: nextBrowsingHome,
            localProjects: localProjects,
          )
        : state.rootBoundary;
    _searchDebounce?.cancel();
    _searchSeq++;
    _lastSearchQuery = '';
    emit(
      state.copyWith(
        currentDir: dir,
        browsingHome: nextBrowsingHome,
        rootBoundary: nextBoundary,
        clearSelectedFilePath: true,
        clearPreview: true,
        previewLoading: false,
        clearPreviewError: true,
        searchResults: const [],
        searching: false,
        clearSearchError: true,
        narrowViewingSearch: false,
      ),
    );
    unawaited(loadDir(dir));
  }

  @override
  Future<void> close() async {
    _searchDebounce?.cancel();
    _searchDebounce = null;
    return super.close();
  }
}
