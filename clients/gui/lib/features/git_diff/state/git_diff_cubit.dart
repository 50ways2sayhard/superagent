import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../data/repositories/workspace_fs_repository.dart';
import '../../../data/sync/connection_session_port.dart';
import 'diff_parser.dart';

enum GitDiffScope {
  working('working', 'Working Tree'),
  base('base', 'Base Branch');

  final String wireValue;
  final String label;

  const GitDiffScope(this.wireValue, this.label);
}

enum GitDiffViewMode { unified, split }

class GitDiffState extends Equatable {
  final String? rootPath;
  final GitDiffScope scope;
  final GitDiffViewMode viewMode;
  final bool statusLoading;
  final String? statusError;
  final GitStatusView? status;

  final String? selectedFilePath;
  final bool diffLoading;
  final String? diffError;
  final GitFileDiffView? activeDiff;
  final List<DiffHunk> hunks;

  final int? selectionStartIndex;
  final int? selectionEndIndex;

  const GitDiffState({
    this.rootPath,
    this.scope = GitDiffScope.working,
    this.viewMode = GitDiffViewMode.unified,
    this.statusLoading = false,
    this.statusError,
    this.status,
    this.selectedFilePath,
    this.diffLoading = false,
    this.diffError,
    this.activeDiff,
    this.hunks = const [],
    this.selectionStartIndex,
    this.selectionEndIndex,
  });

  GitChangedFileView? get selectedFile {
    final files = status?.files;
    final target = selectedFilePath;
    if (files == null || target == null) return null;
    for (final f in files) {
      if (f.path == target) return f;
    }
    return null;
  }

  bool get hasLineSelection =>
      selectionStartIndex != null && selectionEndIndex != null;

  bool isLineSelected(int flatIndex) {
    final start = selectionStartIndex;
    final end = selectionEndIndex;
    if (start == null || end == null) return false;
    final lo = start <= end ? start : end;
    final hi = start <= end ? end : start;
    return flatIndex >= lo && flatIndex <= hi;
  }

  List<DiffLine> get selectedLines {
    final start = selectionStartIndex;
    final end = selectionEndIndex;
    if (start == null || end == null) return const [];
    final lo = start <= end ? start : end;
    final hi = start <= end ? end : start;
    final out = <DiffLine>[];
    for (final hunk in hunks) {
      for (final line in hunk.lines) {
        if (line.flatIndex >= lo && line.flatIndex <= hi) {
          out.add(line);
        }
      }
    }
    return out;
  }

  GitDiffState copyWith({
    String? rootPath,
    bool clearRootPath = false,
    GitDiffScope? scope,
    GitDiffViewMode? viewMode,
    bool? statusLoading,
    String? statusError,
    bool clearStatusError = false,
    GitStatusView? status,
    bool clearStatus = false,
    String? selectedFilePath,
    bool clearSelectedFilePath = false,
    bool? diffLoading,
    String? diffError,
    bool clearDiffError = false,
    GitFileDiffView? activeDiff,
    bool clearActiveDiff = false,
    List<DiffHunk>? hunks,
    int? selectionStartIndex,
    int? selectionEndIndex,
    bool clearSelection = false,
  }) {
    return GitDiffState(
      rootPath: clearRootPath ? null : (rootPath ?? this.rootPath),
      scope: scope ?? this.scope,
      viewMode: viewMode ?? this.viewMode,
      statusLoading: statusLoading ?? this.statusLoading,
      statusError: clearStatusError ? null : (statusError ?? this.statusError),
      status: clearStatus ? null : (status ?? this.status),
      selectedFilePath: clearSelectedFilePath
          ? null
          : (selectedFilePath ?? this.selectedFilePath),
      diffLoading: diffLoading ?? this.diffLoading,
      diffError: clearDiffError ? null : (diffError ?? this.diffError),
      activeDiff: clearActiveDiff ? null : (activeDiff ?? this.activeDiff),
      hunks: hunks ?? this.hunks,
      selectionStartIndex: clearSelection
          ? null
          : (selectionStartIndex ?? this.selectionStartIndex),
      selectionEndIndex: clearSelection
          ? null
          : (selectionEndIndex ?? this.selectionEndIndex),
    );
  }

  @override
  List<Object?> get props => [
    rootPath,
    scope,
    viewMode,
    statusLoading,
    statusError,
    status,
    selectedFilePath,
    diffLoading,
    diffError,
    activeDiff,
    hunks,
    selectionStartIndex,
    selectionEndIndex,
  ];
}

/// Manages read-only git status and single-file diff loading for a Right Dock
/// Git Diff tab. Depends only on [WorkspaceFsRepository] via
/// [ConnectionSessionPort].
class GitDiffCubit extends Cubit<GitDiffState> {
  final ConnectionSessionPort sessionPort;
  final WorkspaceFsRepository? fsRepository;
  int _statusRequestId = 0;
  int _diffRequestId = 0;

  GitDiffCubit({required this.sessionPort, this.fsRepository})
    : super(const GitDiffState());

  WorkspaceFsRepository? get _fs =>
      fsRepository ?? sessionPort.currentSession.repositories?.workspaceFs;

  Future<void> initialize({
    String? initialRoot,
    required List<ProjectView> localProjects,
  }) async {
    final trimmed = initialRoot?.trim();
    String? resolved = trimmed != null && trimmed.isNotEmpty ? trimmed : null;
    if (resolved == null && localProjects.isNotEmpty) {
      resolved = localProjects.first.path?.trim();
    }
    emit(state.copyWith(rootPath: resolved, clearRootPath: resolved == null));
    if (resolved != null && resolved.isNotEmpty) {
      await loadStatus();
    }
  }

  Future<void> setRootPath(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty || trimmed == state.rootPath) return;
    emit(
      state.copyWith(
        rootPath: trimmed,
        clearSelectedFilePath: true,
        clearActiveDiff: true,
        hunks: const [],
        clearSelection: true,
        clearStatusError: true,
        clearDiffError: true,
      ),
    );
    await loadStatus();
  }

  Future<void> setScope(GitDiffScope scope) async {
    if (state.scope == scope) return;
    emit(
      state.copyWith(
        scope: scope,
        clearActiveDiff: true,
        hunks: const [],
        clearSelection: true,
        clearDiffError: true,
      ),
    );
    await loadStatus();
  }

  void setViewMode(GitDiffViewMode mode) {
    if (state.viewMode == mode) return;
    emit(state.copyWith(viewMode: mode));
  }

  void toggleLineSelection(int flatIndex, {bool extendRange = false}) {
    if (extendRange && state.selectionStartIndex != null) {
      emit(state.copyWith(selectionEndIndex: flatIndex));
      return;
    }
    if (state.selectionStartIndex == flatIndex &&
        state.selectionEndIndex == flatIndex) {
      emit(state.copyWith(clearSelection: true));
      return;
    }
    emit(
      state.copyWith(
        selectionStartIndex: flatIndex,
        selectionEndIndex: flatIndex,
      ),
    );
  }

  void clearSelection() {
    if (!state.hasLineSelection) return;
    emit(state.copyWith(clearSelection: true));
  }

  Future<void> loadStatus() async {
    final fs = _fs;
    final root = state.rootPath;
    if (fs == null || root == null || root.isEmpty) return;

    final reqId = ++_statusRequestId;
    emit(state.copyWith(statusLoading: true, clearStatusError: true));
    try {
      final result = await fs.gitStatus(
        path: root,
        scope: state.scope.wireValue,
      );
      if (isClosed || reqId != _statusRequestId) return;

      String? nextSelected = state.selectedFilePath;
      final stillPresent =
          nextSelected != null &&
          result.files.any((f) => f.path == nextSelected);
      if (!stillPresent) {
        nextSelected = result.files.isNotEmpty ? result.files.first.path : null;
      }

      emit(
        state.copyWith(
          statusLoading: false,
          status: result,
          selectedFilePath: nextSelected,
          clearSelectedFilePath: nextSelected == null,
          clearActiveDiff: nextSelected == null,
          hunks: nextSelected == null ? const [] : state.hunks,
          clearSelection: nextSelected != state.selectedFilePath,
        ),
      );

      if (result.isGitRepo && nextSelected != null) {
        await loadDiff(nextSelected);
      }
    } catch (e) {
      if (isClosed || reqId != _statusRequestId) return;
      emit(
        state.copyWith(
          statusLoading: false,
          statusError: formatHubError(
            e,
            fallbackPrefix: 'Failed to load git status',
          ),
        ),
      );
    }
  }

  Future<void> selectFile(String filePath) async {
    if (state.selectedFilePath == filePath && state.activeDiff != null) return;
    emit(
      state.copyWith(
        selectedFilePath: filePath,
        clearActiveDiff: true,
        hunks: const [],
        clearSelection: true,
        clearDiffError: true,
      ),
    );
    await loadDiff(filePath);
  }

  Future<void> loadDiff(String filePath) async {
    final fs = _fs;
    final root = state.status?.repoRoot.isNotEmpty == true
        ? state.status!.repoRoot
        : state.rootPath;
    if (fs == null || root == null || root.isEmpty) return;

    final reqId = ++_diffRequestId;
    emit(
      state.copyWith(
        selectedFilePath: filePath,
        diffLoading: true,
        clearDiffError: true,
      ),
    );
    try {
      final result = await fs.gitDiff(
        path: root,
        filePath: filePath,
        scope: state.scope.wireValue,
      );
      if (isClosed || reqId != _diffRequestId) return;
      final parsed = result.binary
          ? const <DiffHunk>[]
          : parseUnifiedDiff(result.diff);
      emit(
        state.copyWith(
          diffLoading: false,
          activeDiff: result,
          hunks: parsed,
          clearSelection: true,
        ),
      );
    } catch (e) {
      if (isClosed || reqId != _diffRequestId) return;
      emit(
        state.copyWith(
          diffLoading: false,
          diffError: formatHubError(
            e,
            fallbackPrefix: 'Failed to load file diff',
          ),
        ),
      );
    }
  }
}
