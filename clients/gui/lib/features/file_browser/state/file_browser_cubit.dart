import 'dart:async';
import 'dart:convert';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../data/repositories/preview_repository.dart';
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

  final bool isEditing;
  final String? draftContent;
  final bool autoSaveEnabled;
  final bool saving;
  final bool hasConflict;
  final FileBrowserError? saveError;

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
    this.isEditing = false,
    this.draftContent,
    this.autoSaveEnabled = false,
    this.saving = false,
    this.hasConflict = false,
    this.saveError,
  });

  /// Whether the currently previewed file supports inline UTF-8 editing.
  bool get canEdit =>
      preview != null &&
      preview!.isText &&
      !preview!.truncated &&
      preview!.content != null &&
      previewError == null;

  /// Whether the active editor draft differs from the last loaded/saved content.
  bool get isDirty =>
      isEditing &&
      draftContent != null &&
      draftContent != (preview?.content ?? '');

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
    bool? isEditing,
    String? draftContent,
    bool clearDraftContent = false,
    bool? autoSaveEnabled,
    bool? saving,
    bool? hasConflict,
    FileBrowserError? saveError,
    bool clearSaveError = false,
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
      isEditing: isEditing ?? this.isEditing,
      draftContent: clearDraftContent
          ? null
          : (draftContent ?? this.draftContent),
      autoSaveEnabled: autoSaveEnabled ?? this.autoSaveEnabled,
      saving: saving ?? this.saving,
      hasConflict: hasConflict ?? this.hasConflict,
      saveError: clearSaveError ? null : (saveError ?? this.saveError),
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
    isEditing,
    draftContent,
    autoSaveEnabled,
    saving,
    hasConflict,
    saveError,
  ];
}

/// Owns directory listings, file preview loading, inline text editing, root
/// boundary clamping, and debounced workspace search for a single File Browser
/// tab.
class FileBrowserCubit extends Cubit<FileBrowserState> {
  final ConnectionSessionPort? _sessionPort;
  final WorkspaceFsRepository? _explicitRepo;
  final PreviewRepository? _explicitPreviewRepo;
  final Duration searchDebounceDuration;
  final Duration autoSaveDebounceDuration;

  Timer? _searchDebounce;
  Timer? _autoSaveDebounce;
  int _searchSeq = 0;
  String _lastSearchQuery = '';

  FileBrowserCubit({
    ConnectionSessionPort? sessionPort,
    WorkspaceFsRepository? fsRepository,
    PreviewRepository? previewRepository,
    this.searchDebounceDuration = const Duration(milliseconds: 300),
    this.autoSaveDebounceDuration = const Duration(milliseconds: 1200),
  }) : assert(
         sessionPort != null || fsRepository != null,
         'Either sessionPort or fsRepository must be provided',
       ),
       _sessionPort = sessionPort,
       _explicitRepo = fsRepository,
       _explicitPreviewRepo = previewRepository,
       super(const FileBrowserState());

  WorkspaceFsRepository? get _repo =>
      _explicitRepo ?? _sessionPort?.currentSession.repositories?.workspaceFs;

  PreviewRepository? get _previewRepo =>
      _explicitPreviewRepo ??
      _sessionPort?.currentSession.repositories?.preview;

  static const Set<String> _allowedLaunchConfigRootKeys = {
    'version',
    'autoVerify',
    'servers',
  };

  static const Set<String> _allowedLaunchServerKeys = {
    'name',
    'framework',
    'command',
    'cwd',
    'port',
    'url',
    'env',
    'readyPath',
    'readyTimeoutMs',
    'autoVerify',
  };

  /// Returns the owning workspace root when [filePath] targets
  /// `<workspaceRoot>/.superagent/launch.json`, or `null` otherwise.
  ///
  /// Uses exact lowercase matching on POSIX paths so distinct filenames on
  /// case-sensitive filesystems (e.g. `.SUPERAGENT/LAUNCH.JSON` on Linux) are
  /// not redirected to `.superagent/launch.json`.
  static String? launchConfigWorkspaceRoot(String filePath) {
    final isWindowsPath =
        filePath.contains('\\') ||
        (filePath.length >= 3 &&
            filePath[1] == ':' &&
            (filePath[2] == '/' || filePath[2] == '\\'));
    final normalized = filePath.replaceAll('\\', '/');
    const suffix = '/.superagent/launch.json';
    if (normalized.length <= suffix.length) return null;
    final matches = isWindowsPath
        ? normalized.toLowerCase().endsWith(suffix)
        : normalized.endsWith(suffix);
    if (!matches) return null;
    return normalized.substring(0, normalized.length - suffix.length);
  }

  static ({LaunchConfigView? config, String? error}) _parseLaunchConfigDraft(
    String draft,
  ) {
    try {
      final Object? decoded = jsonDecode(draft);
      if (decoded is! Map<String, dynamic>) {
        return (config: null, error: 'launch.json 格式无效：根节点必须是 JSON 对象');
      }
      for (final key in decoded.keys) {
        if (!_allowedLaunchConfigRootKeys.contains(key)) {
          return (config: null, error: 'launch.json 格式无效：包含不支持的字段 "$key"');
        }
      }
      final version = decoded['version'];
      if (version != null && (version is! int || version != 1)) {
        return (config: null, error: 'launch.json 格式无效：version 必须为 1');
      }
      final autoVerify = decoded['autoVerify'];
      if (autoVerify != null && autoVerify is! bool) {
        return (config: null, error: 'launch.json 格式无效：autoVerify 必须为布尔值');
      }
      final rawServers = decoded['servers'];
      if (rawServers is! List) {
        return (config: null, error: 'launch.json 格式无效：servers 必须为数组');
      }
      for (var i = 0; i < rawServers.length; i++) {
        final item = rawServers[i];
        if (item is! Map<String, dynamic>) {
          return (config: null, error: 'launch.json 格式无效：servers[$i] 必须是对象');
        }
        for (final key in item.keys) {
          if (!_allowedLaunchServerKeys.contains(key)) {
            return (
              config: null,
              error: 'launch.json 格式无效：servers[$i] 包含不支持的字段 "$key"',
            );
          }
        }
        final name = item['name'];
        if (name is! String || name.trim().isEmpty) {
          return (
            config: null,
            error: 'launch.json 格式无效：servers[$i].name 必须为非空字符串',
          );
        }
        final command = item['command'];
        if (command is! String || command.trim().isEmpty) {
          return (
            config: null,
            error: 'launch.json 格式无效：servers[$i].command 必须为非空字符串',
          );
        }
        final port = item['port'];
        if (port is! int || port < 1 || port > 65535) {
          return (
            config: null,
            error: 'launch.json 格式无效：servers[$i].port 必须为 1-65535 的整数',
          );
        }
        final cwd = item['cwd'];
        if (cwd != null && cwd is! String) {
          return (
            config: null,
            error: 'launch.json 格式无效：servers[$i].cwd 必须为字符串',
          );
        }
        final url = item['url'];
        if (url != null && url is! String) {
          return (
            config: null,
            error: 'launch.json 格式无效：servers[$i].url 必须为字符串',
          );
        }
        final framework = item['framework'];
        if (framework != null && framework is! String) {
          return (
            config: null,
            error: 'launch.json 格式无效：servers[$i].framework 必须为字符串',
          );
        }
        final readyPath = item['readyPath'];
        if (readyPath != null && readyPath is! String) {
          return (
            config: null,
            error: 'launch.json 格式无效：servers[$i].readyPath 必须为字符串',
          );
        }
        final readyTimeoutMs = item['readyTimeoutMs'];
        if (readyTimeoutMs != null &&
            (readyTimeoutMs is! int || readyTimeoutMs < 1)) {
          return (
            config: null,
            error: 'launch.json 格式无效：servers[$i].readyTimeoutMs 必须为正整数',
          );
        }
        final serverAutoVerify = item['autoVerify'];
        if (serverAutoVerify != null && serverAutoVerify is! bool) {
          return (
            config: null,
            error: 'launch.json 格式无效：servers[$i].autoVerify 必须为布尔值',
          );
        }
        final rawEnv = item['env'];
        if (rawEnv != null) {
          if (rawEnv is! Map<String, dynamic>) {
            return (
              config: null,
              error: 'launch.json 格式无效：servers[$i].env 必须为字符串键值对象',
            );
          }
          for (final entry in rawEnv.entries) {
            if (entry.value is! String) {
              return (
                config: null,
                error: 'launch.json 格式无效：servers[$i].env.${entry.key} 必须为字符串',
              );
            }
          }
        }
      }
      return (config: LaunchConfigView.fromJson(decoded), error: null);
    } on FormatException catch (e) {
      return (config: null, error: 'launch.json 格式无效：${e.message}');
    } catch (e) {
      return (config: null, error: 'launch.json 格式无效：$e');
    }
  }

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
        !state.previewLoading &&
        state.selectedFilePath == path &&
        state.preview != null &&
        state.previewError == null) {
      return state.preview;
    }
    _autoSaveDebounce?.cancel();
    _autoSaveDebounce = null;
    emit(
      state.copyWith(
        selectedFilePath: path,
        previewLoading: true,
        clearPreviewError: true,
        narrowViewingSearch: false,
        isEditing: false,
        clearDraftContent: true,
        saving: false,
        hasConflict: false,
        clearSaveError: true,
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
    _autoSaveDebounce?.cancel();
    _autoSaveDebounce = null;
    emit(
      state.copyWith(
        clearSelectedFilePath: true,
        clearPreview: true,
        previewLoading: false,
        clearPreviewError: true,
        isEditing: false,
        clearDraftContent: true,
        saving: false,
        hasConflict: false,
        clearSaveError: true,
      ),
    );
  }

  /// Enters inline edit mode for the currently loaded non-truncated text file.
  void enterEditMode() {
    if (!state.canEdit) return;
    _autoSaveDebounce?.cancel();
    _autoSaveDebounce = null;
    emit(
      state.copyWith(
        isEditing: true,
        draftContent: state.preview!.content!,
        saving: false,
        hasConflict: false,
        clearSaveError: true,
      ),
    );
  }

  /// Updates the active editor draft and schedules debounced Auto save when
  /// enabled.
  void updateDraft(String content) {
    if (!state.isEditing) return;
    if (content == state.draftContent) return;
    emit(
      state.copyWith(draftContent: content, clearSaveError: !state.hasConflict),
    );
    if (state.autoSaveEnabled &&
        !state.hasConflict &&
        content != (state.preview?.content ?? '')) {
      _scheduleAutoSave();
    } else {
      _autoSaveDebounce?.cancel();
      _autoSaveDebounce = null;
    }
  }

  void _scheduleAutoSave() {
    final previewPath = state.preview?.path;
    if (previewPath != null && launchConfigWorkspaceRoot(previewPath) != null) {
      _autoSaveDebounce?.cancel();
      _autoSaveDebounce = null;
      return;
    }
    _autoSaveDebounce?.cancel();
    _autoSaveDebounce = Timer(autoSaveDebounceDuration, () {
      if (isClosed || !state.isEditing || !state.autoSaveEnabled) return;
      if (!state.isDirty || state.saving || state.hasConflict) return;
      unawaited(saveDraft());
    });
  }

  /// Toggles debounced Auto save. Turning it on while dirty schedules a save.
  void setAutoSave(bool enabled) {
    if (state.autoSaveEnabled == enabled) return;
    emit(state.copyWith(autoSaveEnabled: enabled));
    if (enabled && state.isDirty && !state.saving && !state.hasConflict) {
      _scheduleAutoSave();
    } else if (!enabled) {
      _autoSaveDebounce?.cancel();
      _autoSaveDebounce = null;
    }
  }

  /// Cancels inline edit mode and discards any unsaved draft.
  void cancelEdit() {
    _autoSaveDebounce?.cancel();
    _autoSaveDebounce = null;
    emit(
      state.copyWith(
        isEditing: false,
        clearDraftContent: true,
        saving: false,
        hasConflict: false,
        clearSaveError: true,
      ),
    );
  }

  void clearSaveError() {
    if (state.saveError == null) return;
    emit(state.copyWith(clearSaveError: true));
  }

  /// Reloads the active file from disk, clearing edit/conflict state.
  Future<FsFilePreviewView?> reloadFromDisk() async {
    final path = state.selectedFilePath;
    if (path == null) return null;
    return loadPreview(path, force: true);
  }

  /// Persists the current draft to disk via `fs/write`, guarding against
  /// concurrent modifications with `expectedMtimeMs` unless [force] is true.
  Future<bool> saveDraft({bool force = false}) async {
    final repo = _repo;
    final selectedPath = state.selectedFilePath;
    final preview = state.preview;
    final draft = state.draftContent;
    if (repo == null ||
        !state.isEditing ||
        selectedPath == null ||
        preview == null ||
        draft == null ||
        state.saving) {
      return false;
    }
    final previewPath = preview.path;
    _autoSaveDebounce?.cancel();
    _autoSaveDebounce = null;
    final launchWorkspaceRoot = launchConfigWorkspaceRoot(previewPath);
    final previewRepo = _previewRepo;
    if (launchWorkspaceRoot != null && previewRepo != null) {
      return _saveLaunchConfigDraft(
        repo: repo,
        previewRepo: previewRepo,
        workspaceRoot: launchWorkspaceRoot,
        selectedPath: selectedPath,
        preview: preview,
        draft: draft,
        force: force,
      );
    }
    emit(state.copyWith(saving: true, clearSaveError: true));
    try {
      final result = await repo.writeFile(
        path: previewPath,
        content: draft,
        expectedMtimeMs: preview.mtimeMs,
        force: force,
      );
      if (isClosed ||
          state.selectedFilePath != selectedPath ||
          state.preview?.path != previewPath) {
        return false;
      }
      final updatedPreview = FsFilePreviewView(
        path: result.path.isNotEmpty ? result.path : previewPath,
        name: result.name.isNotEmpty ? result.name : preview.name,
        sizeBytes: result.sizeBytes,
        mtimeMs: result.mtimeMs,
        kind: preview.kind,
        encoding: preview.encoding,
        mime: preview.mime,
        content: draft,
        truncated: false,
      );
      final updatedListings = _updateListingEntrySize(state.listings, {
        updatedPreview.path,
        selectedPath,
      }, result.sizeBytes);
      emit(
        state.copyWith(
          preview: updatedPreview,
          listings: updatedListings,
          saving: false,
          hasConflict: false,
          clearSaveError: true,
        ),
      );
      if (state.autoSaveEnabled && state.isDirty) {
        _scheduleAutoSave();
      }
      return true;
    } catch (e) {
      if (isClosed ||
          state.selectedFilePath != selectedPath ||
          state.preview?.path != previewPath) {
        return false;
      }
      if (e is SuperAgentApiException &&
          (e.status == 409 || e.details?['code'] == 'FILE_CONFLICT')) {
        emit(
          state.copyWith(
            saving: false,
            hasConflict: true,
            saveError: const FileBrowserError(
              message: '文件已在外部被修改，请重新加载或强制覆盖',
              retryable: false,
              code: 'FILE_CONFLICT',
            ),
          ),
        );
        return false;
      }
      emit(
        state.copyWith(
          saving: false,
          saveError: FileBrowserError.fromException(
            e,
            fallbackPrefix: '保存文件失败',
          ),
        ),
      );
      return false;
    }
  }

  Future<bool> _saveLaunchConfigDraft({
    required WorkspaceFsRepository repo,
    required PreviewRepository previewRepo,
    required String workspaceRoot,
    required String selectedPath,
    required FsFilePreviewView preview,
    required String draft,
    required bool force,
  }) async {
    final previewPath = preview.path;
    final parsed = _parseLaunchConfigDraft(draft);
    if (parsed.error != null || parsed.config == null) {
      emit(
        state.copyWith(
          saving: false,
          saveError: FileBrowserError(
            message: parsed.error ?? 'launch.json 格式无效',
            retryable: false,
            code: 'INVALID_LAUNCH_CONFIG',
          ),
        ),
      );
      return false;
    }

    emit(state.copyWith(saving: true, clearSaveError: true));
    try {
      if (!force) {
        FsFilePreviewView? current;
        try {
          current = await repo.readFile(path: previewPath);
        } on SuperAgentApiException catch (e) {
          if (e.status != 404) rethrow;
        }
        if (isClosed ||
            state.selectedFilePath != selectedPath ||
            state.preview?.path != previewPath) {
          return false;
        }
        if (current != null && current.mtimeMs != preview.mtimeMs) {
          emit(
            state.copyWith(
              saving: false,
              hasConflict: true,
              saveError: const FileBrowserError(
                message: '文件已在外部被修改，请重新加载或强制覆盖',
                retryable: false,
                code: 'FILE_CONFLICT',
              ),
            ),
          );
          return false;
        }
      }
      await previewRepo.saveConfig(
        path: workspaceRoot,
        config: parsed.config!,
        confirmed: true,
      );
      if (isClosed ||
          state.selectedFilePath != selectedPath ||
          state.preview?.path != previewPath) {
        return false;
      }
      FsFilePreviewView updatedPreview;
      try {
        updatedPreview = await repo.readFile(path: previewPath);
      } catch (_) {
        updatedPreview = FsFilePreviewView(
          path: previewPath,
          name: preview.name,
          sizeBytes: utf8.encode(draft).length,
          mtimeMs: DateTime.now().millisecondsSinceEpoch,
          kind: preview.kind,
          encoding: preview.encoding,
          mime: preview.mime,
          content: draft,
          truncated: false,
        );
      }
      if (isClosed ||
          state.selectedFilePath != selectedPath ||
          state.preview?.path != previewPath) {
        return false;
      }
      final updatedListings = _updateListingEntrySize(state.listings, {
        updatedPreview.path,
        selectedPath,
      }, updatedPreview.sizeBytes);
      final syncedDraft = state.draftContent == draft
          ? (updatedPreview.content ?? draft)
          : state.draftContent;
      emit(
        state.copyWith(
          preview: updatedPreview,
          draftContent: syncedDraft,
          listings: updatedListings,
          saving: false,
          hasConflict: false,
          clearSaveError: true,
        ),
      );
      return true;
    } catch (e) {
      if (isClosed ||
          state.selectedFilePath != selectedPath ||
          state.preview?.path != previewPath) {
        return false;
      }
      emit(
        state.copyWith(
          saving: false,
          saveError: FileBrowserError.fromException(
            e,
            fallbackPrefix: '保存 launch.json 失败',
          ),
        ),
      );
      return false;
    }
  }

  Map<String, FsListingView> _updateListingEntrySize(
    Map<String, FsListingView> listings,
    Set<String> filePaths,
    int sizeBytes,
  ) {
    var changed = false;
    final next = <String, FsListingView>{};
    for (final entry in listings.entries) {
      final listing = entry.value;
      var listingChanged = false;
      final updatedEntries = <FsEntryView>[];
      for (final item in listing.entries) {
        if (filePaths.contains(item.path) && item.sizeBytes != sizeBytes) {
          listingChanged = true;
          changed = true;
          updatedEntries.add(
            FsEntryView(
              name: item.name,
              path: item.path,
              kind: item.kind,
              isGit: item.isGit,
              sizeBytes: sizeBytes,
            ),
          );
        } else {
          updatedEntries.add(item);
        }
      }
      next[entry.key] = listingChanged
          ? FsListingView(
              path: listing.path,
              home: listing.home,
              parent: listing.parent,
              isGit: listing.isGit,
              entries: updatedEntries,
              truncated: listing.truncated,
            )
          : listing;
    }
    return changed ? next : listings;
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
    _autoSaveDebounce?.cancel();
    _autoSaveDebounce = null;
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
        isEditing: false,
        clearDraftContent: true,
        saving: false,
        hasConflict: false,
        clearSaveError: true,
      ),
    );
    unawaited(loadDir(dir));
  }

  @override
  Future<void> close() async {
    _searchDebounce?.cancel();
    _searchDebounce = null;
    _autoSaveDebounce?.cancel();
    _autoSaveDebounce = null;
    return super.close();
  }
}
