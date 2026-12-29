import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../data/repositories/workspace_fs_repository.dart';
import '../../../data/sync/connection_session_port.dart';
import 'diff_parser.dart';
import 'review_comment.dart';

enum GitDiffScope {
  working('working', '工作区变更'),
  base('base', '对比基线分支');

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
  final List<List<SplitDiffRow>> splitRowsByHunk;

  final int? selectionStartIndex;
  final int? selectionEndIndex;

  final List<ReviewCommentDraft> reviewComments;
  final Map<String, List<ReviewCommentDraft>> _commentsByFile;
  final Map<(String, String, int), List<ReviewCommentDraft>> _commentsByLine;
  final bool prLoading;
  final PrStatusView? prStatus;
  final String? prError;

  final bool mutationBusy;
  final String? mutationError;
  final String? mutationNotice;

  const GitDiffState._(
    this._commentsByFile,
    this._commentsByLine, {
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
    this.splitRowsByHunk = const [],
    this.selectionStartIndex,
    this.selectionEndIndex,
    this.reviewComments = const [],
    this.prLoading = false,
    this.prStatus,
    this.prError,
    this.mutationBusy = false,
    this.mutationError,
    this.mutationNotice,
  });

  factory GitDiffState({
    String? rootPath,
    GitDiffScope scope = GitDiffScope.working,
    GitDiffViewMode viewMode = GitDiffViewMode.unified,
    bool statusLoading = false,
    String? statusError,
    GitStatusView? status,
    String? selectedFilePath,
    bool diffLoading = false,
    String? diffError,
    GitFileDiffView? activeDiff,
    List<DiffHunk> hunks = const [],
    List<List<SplitDiffRow>>? splitRowsByHunk,
    int? selectionStartIndex,
    int? selectionEndIndex,
    List<ReviewCommentDraft> reviewComments = const [],
    bool prLoading = false,
    PrStatusView? prStatus,
    String? prError,
    bool mutationBusy = false,
    String? mutationError,
    String? mutationNotice,
  }) {
    final (byFile, byLine) = _indexComments(reviewComments);
    return GitDiffState._(
      byFile,
      byLine,
      rootPath: rootPath,
      scope: scope,
      viewMode: viewMode,
      statusLoading: statusLoading,
      statusError: statusError,
      status: status,
      selectedFilePath: selectedFilePath,
      diffLoading: diffLoading,
      diffError: diffError,
      activeDiff: activeDiff,
      hunks: hunks,
      splitRowsByHunk: splitRowsByHunk ?? _buildSplitRowsByHunk(hunks),
      selectionStartIndex: selectionStartIndex,
      selectionEndIndex: selectionEndIndex,
      reviewComments: reviewComments,
      prLoading: prLoading,
      prStatus: prStatus,
      prError: prError,
      mutationBusy: mutationBusy,
      mutationError: mutationError,
      mutationNotice: mutationNotice,
    );
  }

  static (
    Map<String, List<ReviewCommentDraft>>,
    Map<(String, String, int), List<ReviewCommentDraft>>,
  )
  _indexComments(List<ReviewCommentDraft> comments) {
    if (comments.isEmpty) {
      return (const {}, const {});
    }
    final byFile = <String, List<ReviewCommentDraft>>{};
    final byLine = <(String, String, int), List<ReviewCommentDraft>>{};
    for (final comment in comments) {
      (byFile[comment.filePath] ??= <ReviewCommentDraft>[]).add(comment);
      (byLine[(comment.filePath, comment.side, comment.endLine)] ??=
              <ReviewCommentDraft>[])
          .add(comment);
    }
    return (
      Map<String, List<ReviewCommentDraft>>.unmodifiable({
        for (final entry in byFile.entries)
          entry.key: List<ReviewCommentDraft>.unmodifiable(entry.value),
      }),
      Map<(String, String, int), List<ReviewCommentDraft>>.unmodifiable({
        for (final entry in byLine.entries)
          entry.key: List<ReviewCommentDraft>.unmodifiable(entry.value),
      }),
    );
  }

  static List<List<SplitDiffRow>> _buildSplitRowsByHunk(List<DiffHunk> hunks) {
    if (hunks.isEmpty) return const [];
    return List<List<SplitDiffRow>>.unmodifiable([
      for (final hunk in hunks)
        List<SplitDiffRow>.unmodifiable(buildSplitDiffRows(hunk)),
    ]);
  }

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

  int get selectedLineCount {
    final start = selectionStartIndex;
    final end = selectionEndIndex;
    if (start == null || end == null) return 0;
    return (end - start).abs() + 1;
  }

  String? get effectiveBranch {
    final b = status?.branch?.trim();
    if (b != null && b.isNotEmpty) return b;
    final pb = prStatus?.branch?.trim();
    if (pb != null && pb.isNotEmpty) return pb;
    return null;
  }

  bool get isDetachedHead {
    final b = effectiveBranch;
    return b == null || b == 'HEAD' || b.startsWith('HEAD (');
  }

  int get reviewCommentFileCount => _commentsByFile.length;

  List<ReviewCommentDraft> commentsForFile(String filePath) =>
      _commentsByFile[filePath] ?? const [];

  List<ReviewCommentDraft> commentsForLine(
    String filePath, {
    required int lineNumber,
    required String side,
  }) => _commentsByLine[(filePath, side, lineNumber)] ?? const [];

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
    List<List<SplitDiffRow>>? splitRowsByHunk,
    int? selectionStartIndex,
    int? selectionEndIndex,
    bool clearSelection = false,
    List<ReviewCommentDraft>? reviewComments,
    bool? prLoading,
    PrStatusView? prStatus,
    bool clearPrStatus = false,
    String? prError,
    bool clearPrError = false,
    bool? mutationBusy,
    String? mutationError,
    bool clearMutationError = false,
    String? mutationNotice,
    bool clearMutationNotice = false,
  }) {
    final nextComments = reviewComments ?? this.reviewComments;
    final (nextCommentsByFile, nextCommentsByLine) = reviewComments != null
        ? _indexComments(reviewComments)
        : (_commentsByFile, _commentsByLine);
    final nextHunks = hunks ?? this.hunks;
    final nextSplitRows =
        splitRowsByHunk ??
        (hunks != null ? _buildSplitRowsByHunk(hunks) : this.splitRowsByHunk);
    return GitDiffState._(
      nextCommentsByFile,
      nextCommentsByLine,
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
      hunks: nextHunks,
      splitRowsByHunk: nextSplitRows,
      selectionStartIndex: clearSelection
          ? null
          : (selectionStartIndex ?? this.selectionStartIndex),
      selectionEndIndex: clearSelection
          ? null
          : (selectionEndIndex ?? this.selectionEndIndex),
      reviewComments: nextComments,
      prLoading: prLoading ?? this.prLoading,
      prStatus: clearPrStatus ? null : (prStatus ?? this.prStatus),
      prError: clearPrError ? null : (prError ?? this.prError),
      mutationBusy: mutationBusy ?? this.mutationBusy,
      mutationError: clearMutationError
          ? null
          : (mutationError ?? this.mutationError),
      mutationNotice: clearMutationNotice
          ? null
          : (mutationNotice ?? this.mutationNotice),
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
    reviewComments,
    prLoading,
    prStatus,
    prError,
    mutationBusy,
    mutationError,
    mutationNotice,
  ];
}

/// Manages git status, single-file diffs, batched inline review comments,
/// guarded git write actions, and `gh` PR status/actions for a Right Dock
/// Git Diff tab. Depends only on [WorkspaceFsRepository] via
/// [ConnectionSessionPort].
class GitDiffCubit extends Cubit<GitDiffState> {
  final ConnectionSessionPort sessionPort;
  final WorkspaceFsRepository? fsRepository;
  int _statusRequestId = 0;
  int _diffRequestId = 0;
  int _prRequestId = 0;
  int _nextCommentSeq = 0;

  GitDiffCubit({required this.sessionPort, this.fsRepository})
    : super(const GitDiffState._({}, {}));

  WorkspaceFsRepository? get _fs =>
      fsRepository ?? sessionPort.currentSession.repositories?.workspaceFs;

  String? get _effectiveRepoPath => state.status?.repoRoot.isNotEmpty == true
      ? state.status!.repoRoot
      : state.rootPath;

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
      await Future.wait([loadStatus(), loadPrStatus()]);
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
        splitRowsByHunk: const [],
        clearSelection: true,
        clearStatusError: true,
        clearDiffError: true,
        reviewComments: const [],
        clearPrStatus: true,
        clearPrError: true,
        clearMutationError: true,
        clearMutationNotice: true,
      ),
    );
    await Future.wait([loadStatus(), loadPrStatus()]);
  }

  Future<void> setScope(GitDiffScope scope) async {
    if (state.scope == scope) return;
    emit(
      state.copyWith(
        scope: scope,
        clearActiveDiff: true,
        hunks: const [],
        splitRowsByHunk: const [],
        clearSelection: true,
        clearDiffError: true,
        reviewComments: const [],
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

  void addReviewComment({
    required String filePath,
    required int startLine,
    int? endLine,
    String side = 'new',
    String hunkHeader = '',
    String codeSnippet = '',
    required String body,
  }) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) return;
    final id = 'rc_${++_nextCommentSeq}';
    final lo = endLine != null && endLine < startLine ? endLine : startLine;
    final hi = endLine != null && endLine > startLine ? endLine : startLine;
    final draft = ReviewCommentDraft(
      id: id,
      filePath: filePath,
      startLine: lo,
      endLine: hi,
      side: side,
      hunkHeader: hunkHeader,
      codeSnippet: codeSnippet,
      body: trimmed,
    );
    emit(state.copyWith(reviewComments: [...state.reviewComments, draft]));
  }

  void updateReviewComment(String id, String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) return;
    final updated = [
      for (final c in state.reviewComments)
        if (c.id == id) c.copyWith(body: trimmed) else c,
    ];
    emit(state.copyWith(reviewComments: updated));
  }

  void deleteReviewComment(String id) {
    final updated = state.reviewComments.where((c) => c.id != id).toList();
    emit(state.copyWith(reviewComments: updated));
  }

  void clearReviewComments() {
    if (state.reviewComments.isEmpty) return;
    emit(state.copyWith(reviewComments: const []));
  }

  void pruneCommentsForFile(String filePath) {
    if (state.reviewComments.isEmpty) return;
    final next = state.reviewComments
        .where((c) => c.filePath != filePath)
        .toList();
    if (next.length == state.reviewComments.length) return;
    emit(state.copyWith(reviewComments: next));
  }

  /// Formats all pending drafts into one structured message without clearing
  /// them, allowing callers to clear only after delivery succeeds.
  String formatReviewBatch() {
    if (state.reviewComments.isEmpty) return '';
    return formatReviewBatchMessage(state.reviewComments);
  }

  /// Formats all pending drafts into one structured message and clears the
  /// draft queue. Returns the formatted message, or `''` if no drafts exist.
  String takeReviewBatchMessage() {
    if (state.reviewComments.isEmpty) return '';
    final formatted = formatReviewBatchMessage(state.reviewComments);
    emit(state.copyWith(reviewComments: const []));
    return formatted;
  }

  void dismissMutationFeedback() {
    if (state.mutationError == null && state.mutationNotice == null) return;
    emit(state.copyWith(clearMutationError: true, clearMutationNotice: true));
  }

  Future<void> refreshAll() async {
    await Future.wait([loadStatus(), loadPrStatus()]);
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
          splitRowsByHunk: nextSelected == null
              ? const []
              : state.splitRowsByHunk,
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

  Future<void> loadPrStatus() async {
    final fs = _fs;
    final root = _effectiveRepoPath;
    if (fs == null || root == null || root.isEmpty) return;

    final reqId = ++_prRequestId;
    emit(state.copyWith(prLoading: true, clearPrError: true));
    try {
      final result = await fs.prStatus(path: root);
      if (isClosed || reqId != _prRequestId) return;
      emit(state.copyWith(prLoading: false, prStatus: result));
    } catch (e) {
      if (isClosed || reqId != _prRequestId) return;
      emit(
        state.copyWith(
          prLoading: false,
          prError: formatHubError(e, fallbackPrefix: '加载 PR 状态失败'),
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
        splitRowsByHunk: const [],
        clearSelection: true,
        clearDiffError: true,
      ),
    );
    await loadDiff(filePath);
  }

  Future<void> loadDiff(String filePath) async {
    final fs = _fs;
    final root = _effectiveRepoPath;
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
      final splitRows = parsed.isEmpty
          ? const <List<SplitDiffRow>>[]
          : List<List<SplitDiffRow>>.unmodifiable([
              for (final hunk in parsed)
                List<SplitDiffRow>.unmodifiable(buildSplitDiffRows(hunk)),
            ]);
      emit(
        state.copyWith(
          diffLoading: false,
          activeDiff: result,
          hunks: parsed,
          splitRowsByHunk: splitRows,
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

  Future<bool> _runMutation(
    Future<String?> Function(WorkspaceFsRepository fs, String repoPath)
    action, {
    required String Function() fallbackErrorPrefix,
    void Function()? onSuccessBeforeRefresh,
    bool refreshOnError = false,
  }) async {
    final fs = _fs;
    final root = _effectiveRepoPath;
    if (fs == null || root == null || root.isEmpty || state.mutationBusy) {
      return false;
    }
    emit(
      state.copyWith(
        mutationBusy: true,
        clearMutationError: true,
        clearMutationNotice: true,
      ),
    );
    var succeeded = false;
    String? notice;
    String? errorMessage;
    try {
      notice = await action(fs, root);
      succeeded = true;
      if (!isClosed) {
        onSuccessBeforeRefresh?.call();
        await Future.wait([loadStatus(), loadPrStatus()]);
      }
    } catch (e) {
      errorMessage = formatHubError(e, fallbackPrefix: fallbackErrorPrefix());
      if (refreshOnError && !isClosed) {
        await Future.wait([loadStatus(), loadPrStatus()]);
      }
    } finally {
      if (!isClosed) {
        emit(
          state.copyWith(
            mutationBusy: false,
            mutationNotice: succeeded ? notice : null,
            clearMutationNotice: !succeeded || notice == null || notice.isEmpty,
            mutationError: succeeded ? null : errorMessage,
            clearMutationError: succeeded,
          ),
        );
      }
    }
    return succeeded;
  }

  Future<bool> stageFiles({List<String>? filePaths, bool all = false}) =>
      _runMutation((fs, root) async {
        final res = await fs.gitStage(
          path: root,
          filePaths: filePaths,
          all: all,
        );
        return res.summary ?? '已暂存变更';
      }, fallbackErrorPrefix: () => '暂存变更失败');

  Future<bool> unstageFiles({List<String>? filePaths, bool all = false}) =>
      _runMutation((fs, root) async {
        final res = await fs.gitUnstage(
          path: root,
          filePaths: filePaths,
          all: all,
        );
        return res.summary ?? '已取消暂存';
      }, fallbackErrorPrefix: () => '取消暂存失败');

  Future<bool> revertFile(String filePath) => _runMutation(
    (fs, root) async {
      final res = await fs.gitRevert(path: root, filePath: filePath);
      return res.summary ?? '已还原 $filePath';
    },
    fallbackErrorPrefix: () => '还原文件失败',
    onSuccessBeforeRefresh: () => pruneCommentsForFile(filePath),
  );

  Future<bool> commitChanges({
    required String message,
    bool stageAll = false,
  }) => _runMutation(
    (fs, root) async {
      final res = await fs.gitCommit(
        path: root,
        message: message,
        stageAll: stageAll,
      );
      return res.commitSha != null
          ? '已提交 ${res.commitSha}'
          : (res.summary ?? '已提交变更');
    },
    fallbackErrorPrefix: () => '提交变更失败',
    onSuccessBeforeRefresh: clearReviewComments,
  );

  Future<bool> pushBranch({
    String? remote,
    String? branch,
    bool setUpstream = true,
  }) => _runMutation((fs, root) async {
    final res = await fs.gitPush(
      path: root,
      remote: remote,
      branch: branch,
      setUpstream: setUpstream,
    );
    return res.summary ?? '已推送分支';
  }, fallbackErrorPrefix: () => '推送分支失败');

  Future<bool> commitAndPush({
    required String message,
    bool stageAll = true,
    bool push = true,
  }) async {
    var committed = false;
    return _runMutation(
      (fs, root) async {
        final commitRes = await fs.gitCommit(
          path: root,
          message: message,
          stageAll: stageAll,
        );
        committed = true;
        if (!isClosed) {
          clearReviewComments();
        }
        if (!push) {
          return commitRes.commitSha != null
              ? '已提交 ${commitRes.commitSha}'
              : (commitRes.summary ?? '已提交变更');
        }
        await fs.gitPush(path: root, setUpstream: true);
        return commitRes.commitSha != null
            ? '已提交 ${commitRes.commitSha} 并推送'
            : '已提交并推送';
      },
      fallbackErrorPrefix: () => committed ? '已提交本地变更，但推送失败' : '提交并推送失败',
      refreshOnError: true,
    );
  }

  Future<bool> createPr({
    required String title,
    String body = '',
    String? baseRef,
    bool draft = false,
  }) => _runMutation((fs, root) async {
    final res = await fs.prCreate(
      path: root,
      title: title,
      body: body,
      baseRef: baseRef,
      draft: draft,
    );
    return res.number != null ? '已创建 PR #${res.number}' : '已创建 PR';
  }, fallbackErrorPrefix: () => '创建 PR 失败');

  Future<bool> mergePr({
    int? prNumber,
    String method = 'squash',
    bool deleteBranch = false,
  }) => _runMutation((fs, root) async {
    final res = await fs.prMerge(
      path: root,
      prNumber: prNumber,
      method: method,
      deleteBranch: deleteBranch,
    );
    return res.message.isNotEmpty ? res.message : '已合并 PR';
  }, fallbackErrorPrefix: () => '合并 PR 失败');
}
