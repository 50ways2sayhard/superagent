import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../data/repositories/workspace_fs_repository.dart';
import '../../../data/sync/connection_session_port.dart';
import 'auto_fix_dispatch_store.dart';
import 'diff_parser.dart';
import 'review_comment.dart';

export 'auto_fix_dispatch_store.dart';

/// GitHub `authorAssociation` values trusted to trigger automated PR Auto-fix
/// without manual per-thread confirmation. Public/external reviewers (`NONE`,
/// `CONTRIBUTOR`, `FIRST_TIME_CONTRIBUTOR`, etc.) are excluded to prevent
/// indirect prompt injection.
const Set<String> kTrustedAutoFixAuthorAssociations = {
  'OWNER',
  'MEMBER',
  'COLLABORATOR',
};

enum GitDiffScope {
  working('working', '工作区变更'),
  base('base', '对比基线分支'),
  compare('compare', '指定分支对比');

  final String wireValue;
  final String label;

  const GitDiffScope(this.wireValue, this.label);

  static GitDiffScope fromWire(String? raw) {
    for (final v in GitDiffScope.values) {
      if (v.wireValue == raw) return v;
    }
    return GitDiffScope.working;
  }
}

enum GitCompareMode {
  threeDot('three-dot', '... 三点'),
  twoDot('two-dot', '.. 两点');

  final String wireValue;
  final String label;

  const GitCompareMode(this.wireValue, this.label);

  static GitCompareMode fromWire(String? raw) =>
      raw == 'two-dot' ? GitCompareMode.twoDot : GitCompareMode.threeDot;
}

enum GitDiffViewMode { unified, split }

typedef ViewedScopeKey = (
  String,
  GitDiffScope,
  String,
  String,
  String,
  String,
  String,
);

enum PrReviewFilter { unresolved, outdated, resolved }

typedef AutoFixDispatchCallback = void Function(
  List<PrReviewThreadView> threads, {
  required String prompt,
  int? prNumber,
  String? repoPath,
});

/// Live loaded state for one repository/branch-compare target inside [GitDiffState].
class GitDiffTargetEntry extends Equatable {
  final String id;
  final GitDiffTarget target;
  final bool statusLoading;
  final String? statusError;
  final GitStatusView? status;
  final bool prLoading;
  final PrStatusView? prStatus;
  final String? prError;
  final bool reviewThreadsLoading;
  final PrReviewThreadsView? reviewThreads;
  final String? reviewThreadsError;
  final bool autoFixEnabled;
  final int? autoFixPrNumber;
  final bool refsLoading;
  final GitRefsView? refs;
  final bool commitsLoading;
  final GitCommitsView? commits;
  final String? commitsError;
  final String? activeCommitSha;
  final bool collapsed;

  const GitDiffTargetEntry({
    required this.id,
    required this.target,
    this.statusLoading = false,
    this.statusError,
    this.status,
    this.prLoading = false,
    this.prStatus,
    this.prError,
    this.reviewThreadsLoading = false,
    this.reviewThreads,
    this.reviewThreadsError,
    this.autoFixEnabled = false,
    this.autoFixPrNumber,
    this.refsLoading = false,
    this.refs,
    this.commitsLoading = false,
    this.commits,
    this.commitsError,
    this.activeCommitSha,
    this.collapsed = false,
  });

  int get unresolvedReviewCount => reviewThreads?.unresolvedCount ?? 0;
  int get outdatedReviewCount => reviewThreads?.outdatedCount ?? 0;
  int get resolvedReviewCount => reviewThreads?.resolvedCount ?? 0;

  GitDiffScope get scope => GitDiffScope.fromWire(target.scope);
  GitCompareMode get compareMode => GitCompareMode.fromWire(target.compareMode);
  bool get isCommitFilterActive =>
      activeCommitSha != null && activeCommitSha!.trim().isNotEmpty;

  bool get _statusHasCommitOverride =>
      isCommitFilterActive ||
      (status?.commitSha != null && status!.commitSha!.trim().isNotEmpty);

  String? get effectiveBaseRef {
    final targetRef = target.targetRef?.trim();
    if (targetRef != null && targetRef.isNotEmpty) return targetRef;
    if (_statusHasCommitOverride) {
      final def = refs?.defaultBaseRef?.trim();
      return (def != null && def.isNotEmpty) ? def : null;
    }
    final s = status?.baseRef?.trim();
    return (s != null && s.isNotEmpty) ? s : null;
  }

  String? get effectiveSourceRef {
    final src = target.sourceRef?.trim();
    if (src != null && src.isNotEmpty) return src;
    if (_statusHasCommitOverride) return null;
    final s = status?.sourceRef?.trim();
    return (s != null && s.isNotEmpty) ? s : null;
  }

  String? get effectiveTargetRef {
    final dst = target.targetRef?.trim();
    if (dst != null && dst.isNotEmpty) return dst;
    if (_statusHasCommitOverride) {
      final def = refs?.defaultBaseRef?.trim();
      return (def != null && def.isNotEmpty) ? def : null;
    }
    final s = status?.targetRef?.trim();
    return (s != null && s.isNotEmpty) ? s : null;
  }

  GitCommitInfoView? get activeCommit {
    final sha = activeCommitSha?.trim();
    if (sha == null || sha.isEmpty) return null;
    final list = commits?.commits;
    if (list == null) return null;
    for (final c in list) {
      if (c.sha == sha || c.shortSha == sha) return c;
    }
    return null;
  }

  String get effectiveRepoPath {
    final repoRoot = status?.repoRoot.trim();
    if (repoRoot != null && repoRoot.isNotEmpty) return repoRoot;
    return target.repoPath.trim();
  }

  String? get effectiveBranch {
    final checked = status?.checkedOutBranch?.trim();
    if (checked != null && checked.isNotEmpty) return checked;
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

  /// True when viewing a single filtered commit or comparing explicit refs
  /// where `sourceRef` is not the currently checked-out branch, so mutating
  /// working-tree/PR actions must stay disabled.
  bool get isCrossBranchReadOnly {
    if (isCommitFilterActive) return true;
    if (scope != GitDiffScope.compare) return false;
    final src = target.sourceRef?.trim();
    final checkedOut = status?.checkedOutBranch?.trim() ?? effectiveBranch;
    if (src == null || src.isEmpty || src == 'HEAD') return false;
    if (checkedOut == null || checkedOut.isEmpty) return true;
    return src != checkedOut;
  }

  String get diffContextLabel {
    if (isCommitFilterActive) {
      final matched = activeCommit;
      if (matched != null) return matched.shortSha;
      final sha = activeCommitSha!.trim();
      return sha.length > 7 ? sha.substring(0, 7) : sha;
    }
    if (scope == GitDiffScope.compare) {
      final dst = status?.targetRef ?? target.targetRef ?? '';
      final src = status?.sourceRef ?? target.sourceRef ?? 'HEAD';
      final sep = compareMode == GitCompareMode.twoDot ? '..' : '...';
      return dst.isNotEmpty ? '$dst$sep$src' : src;
    }
    if (scope == GitDiffScope.base) {
      final b = status?.baseRef ?? target.targetRef;
      return (b != null && b.isNotEmpty) ? '$b...HEAD' : 'base...HEAD';
    }
    final br = effectiveBranch;
    return (br != null && br.isNotEmpty) ? 'working ($br)' : 'working';
  }

  GitDiffTargetEntry copyWith({
    GitDiffTarget? target,
    bool? statusLoading,
    String? statusError,
    bool clearStatusError = false,
    GitStatusView? status,
    bool clearStatus = false,
    bool? prLoading,
    PrStatusView? prStatus,
    bool clearPrStatus = false,
    String? prError,
    bool clearPrError = false,
    bool? reviewThreadsLoading,
    PrReviewThreadsView? reviewThreads,
    bool clearReviewThreads = false,
    String? reviewThreadsError,
    bool clearReviewThreadsError = false,
    bool? autoFixEnabled,
    int? autoFixPrNumber,
    bool clearAutoFixPrNumber = false,
    bool? refsLoading,
    GitRefsView? refs,
    bool clearRefs = false,
    bool? commitsLoading,
    GitCommitsView? commits,
    bool clearCommits = false,
    String? commitsError,
    bool clearCommitsError = false,
    String? activeCommitSha,
    bool clearActiveCommitSha = false,
    bool? collapsed,
  }) {
    return GitDiffTargetEntry(
      id: id,
      target: target ?? this.target,
      statusLoading: statusLoading ?? this.statusLoading,
      statusError: clearStatusError ? null : (statusError ?? this.statusError),
      status: clearStatus ? null : (status ?? this.status),
      prLoading: prLoading ?? this.prLoading,
      prStatus: clearPrStatus ? null : (prStatus ?? this.prStatus),
      prError: clearPrError ? null : (prError ?? this.prError),
      reviewThreadsLoading: reviewThreadsLoading ?? this.reviewThreadsLoading,
      reviewThreads: clearReviewThreads
          ? null
          : (reviewThreads ?? this.reviewThreads),
      reviewThreadsError: clearReviewThreadsError
          ? null
          : (reviewThreadsError ?? this.reviewThreadsError),
      autoFixEnabled: autoFixEnabled ?? this.autoFixEnabled,
      autoFixPrNumber: clearAutoFixPrNumber
          ? null
          : (autoFixPrNumber ?? this.autoFixPrNumber),
      refsLoading: refsLoading ?? this.refsLoading,
      refs: clearRefs ? null : (refs ?? this.refs),
      commitsLoading: commitsLoading ?? this.commitsLoading,
      commits: clearCommits ? null : (commits ?? this.commits),
      commitsError: clearCommitsError
          ? null
          : (commitsError ?? this.commitsError),
      activeCommitSha: clearActiveCommitSha
          ? null
          : (activeCommitSha ?? this.activeCommitSha),
      collapsed: collapsed ?? this.collapsed,
    );
  }

  @override
  List<Object?> get props => [
    id,
    target,
    statusLoading,
    statusError,
    status,
    prLoading,
    prStatus,
    prError,
    reviewThreadsLoading,
    reviewThreads,
    reviewThreadsError,
    autoFixEnabled,
    autoFixPrNumber,
    refsLoading,
    refs,
    commitsLoading,
    commits,
    commitsError,
    activeCommitSha,
    collapsed,
  ];
}

class GitDiffState extends Equatable {
  final List<GitDiffTargetEntry> entries;
  final String? activeTargetId;
  final int? planId;
  final String? ticketId;
  final GitDiffViewMode viewMode;

  final String? selectedFilePath;
  final bool diffLoading;
  final String? diffError;
  final GitFileDiffView? activeDiff;
  final List<DiffHunk> hunks;
  final List<List<SplitDiffRow>> splitRowsByHunk;

  final int? selectionStartIndex;
  final int? selectionEndIndex;
  final String? highlightedFilePath;
  final int? highlightedStartLine;
  final int? highlightedEndLine;

  final List<ReviewCommentDraft> reviewComments;
  final Map<(String, String), List<ReviewCommentDraft>> _commentsByFile;
  final Map<(String, String, String, int), List<ReviewCommentDraft>>
  _commentsByLine;
  final int _reviewCommentRepoCount;
  final int _reviewCommentFileCount;

  final bool reviewDrawerOpen;
  final PrReviewFilter reviewFilter;
  final String? selectedReviewThreadId;
  final Set<String> pendingThreadIds;
  final Set<String> autoFixDispatchedThreadIds;
  final Map<String, String> threadErrors;
  final Map<String, List<PrReviewThreadView>> _threadsByFile;
  final Map<(String, String, int), List<PrReviewThreadView>> _threadsByLine;

  final bool mutationBusy;
  final String? mutationError;
  final String? mutationNotice;
  final Map<ViewedScopeKey, Set<String>> viewedFilesByScope;

  const GitDiffState._(
    this._commentsByFile,
    this._commentsByLine,
    this._reviewCommentRepoCount,
    this._reviewCommentFileCount,
    this._threadsByFile,
    this._threadsByLine, {
    this.entries = const [],
    this.activeTargetId,
    this.planId,
    this.ticketId,
    this.viewMode = GitDiffViewMode.unified,
    this.selectedFilePath,
    this.diffLoading = false,
    this.diffError,
    this.activeDiff,
    this.hunks = const [],
    this.splitRowsByHunk = const [],
    this.selectionStartIndex,
    this.selectionEndIndex,
    this.highlightedFilePath,
    this.highlightedStartLine,
    this.highlightedEndLine,
    this.reviewComments = const [],
    this.reviewDrawerOpen = false,
    this.reviewFilter = PrReviewFilter.unresolved,
    this.selectedReviewThreadId,
    this.pendingThreadIds = const {},
    this.autoFixDispatchedThreadIds = const {},
    this.threadErrors = const {},
    this.mutationBusy = false,
    this.mutationError,
    this.mutationNotice,
    this.viewedFilesByScope = const {},
  });

  factory GitDiffState({
    List<GitDiffTargetEntry> entries = const [],
    String? activeTargetId,
    int? planId,
    String? ticketId,
    GitDiffViewMode viewMode = GitDiffViewMode.unified,
    String? selectedFilePath,
    bool diffLoading = false,
    String? diffError,
    GitFileDiffView? activeDiff,
    List<DiffHunk> hunks = const [],
    int? selectionStartIndex,
    int? selectionEndIndex,
    String? highlightedFilePath,
    int? highlightedStartLine,
    int? highlightedEndLine,
    List<ReviewCommentDraft> reviewComments = const [],
    bool reviewDrawerOpen = false,
    PrReviewFilter reviewFilter = PrReviewFilter.unresolved,
    String? selectedReviewThreadId,
    Set<String> pendingThreadIds = const {},
    Set<String> autoFixDispatchedThreadIds = const {},
    Map<String, String> threadErrors = const {},
    bool mutationBusy = false,
    String? mutationError,
    String? mutationNotice,
    Map<ViewedScopeKey, Set<String>> viewedFilesByScope = const {},
  }) {
    final (byFile, byLine, repoCount, fileCount) = _indexComments(
      reviewComments,
    );
    final (threadsByFile, threadsByLine) = _indexReviewThreads(
      entries,
      activeTargetId,
    );
    return GitDiffState._(
      byFile,
      byLine,
      repoCount,
      fileCount,
      threadsByFile,
      threadsByLine,
      entries: entries,
      activeTargetId: activeTargetId,
      planId: planId,
      ticketId: ticketId,
      viewMode: viewMode,
      selectedFilePath: selectedFilePath,
      diffLoading: diffLoading,
      diffError: diffError,
      activeDiff: activeDiff,
      hunks: hunks,
      splitRowsByHunk: _buildSplitRowsByHunk(hunks),
      selectionStartIndex: selectionStartIndex,
      selectionEndIndex: selectionEndIndex,
      highlightedFilePath: highlightedFilePath,
      highlightedStartLine: highlightedStartLine,
      highlightedEndLine: highlightedEndLine,
      reviewComments: reviewComments,
      reviewDrawerOpen: reviewDrawerOpen,
      reviewFilter: reviewFilter,
      selectedReviewThreadId: selectedReviewThreadId,
      pendingThreadIds: Set<String>.unmodifiable(pendingThreadIds),
      autoFixDispatchedThreadIds: Set<String>.unmodifiable(
        autoFixDispatchedThreadIds,
      ),
      threadErrors: Map<String, String>.unmodifiable(threadErrors),
      mutationBusy: mutationBusy,
      mutationError: mutationError,
      mutationNotice: mutationNotice,
      viewedFilesByScope: viewedFilesByScope,
    );
  }

  static String _normalizeThreadPath(String raw) =>
      raw.trim().replaceAll('\\', '/').replaceFirst(RegExp(r'^\./'), '');

  static (
    Map<String, List<PrReviewThreadView>>,
    Map<(String, String, int), List<PrReviewThreadView>>,
  )
  _indexReviewThreads(
    List<GitDiffTargetEntry> entries,
    String? activeTargetId,
  ) {
    if (entries.isEmpty) return (const {}, const {});
    GitDiffTargetEntry? active;
    if (activeTargetId != null) {
      for (final e in entries) {
        if (e.id == activeTargetId) {
          active = e;
          break;
        }
      }
    }
    active ??= entries.first;
    final threads = active.reviewThreads?.threads ?? const [];
    if (threads.isEmpty) return (const {}, const {});
    final byFile = <String, List<PrReviewThreadView>>{};
    final byLine = <(String, String, int), List<PrReviewThreadView>>{};
    for (final thread in threads) {
      final path = _normalizeThreadPath(thread.path);
      if (path.isEmpty) continue;
      (byFile[path] ??= <PrReviewThreadView>[]).add(thread);
      final line = thread.effectiveLine;
      if (line != null && line > 0) {
        (byLine[(path, thread.side, line)] ??= <PrReviewThreadView>[]).add(
          thread,
        );
      }
    }
    return (
      Map<String, List<PrReviewThreadView>>.unmodifiable({
        for (final entry in byFile.entries)
          entry.key: List<PrReviewThreadView>.unmodifiable(entry.value),
      }),
      Map<(String, String, int), List<PrReviewThreadView>>.unmodifiable({
        for (final entry in byLine.entries)
          entry.key: List<PrReviewThreadView>.unmodifiable(entry.value),
      }),
    );
  }

  static (
    Map<(String, String), List<ReviewCommentDraft>>,
    Map<(String, String, String, int), List<ReviewCommentDraft>>,
    int,
    int,
  )
  _indexComments(List<ReviewCommentDraft> comments) {
    if (comments.isEmpty) {
      return (const {}, const {}, 0, 0);
    }
    final byFile = <(String, String), List<ReviewCommentDraft>>{};
    final byLine = <(String, String, String, int), List<ReviewCommentDraft>>{};
    final repos = <String>{};
    final repoFiles = <(String, String)>{};
    for (final comment in comments) {
      (byFile[(comment.targetKey, comment.filePath)] ??= <ReviewCommentDraft>[])
          .add(comment);
      (byLine[(
                comment.targetKey,
                comment.filePath,
                comment.side,
                comment.endLine,
              )] ??=
              <ReviewCommentDraft>[])
          .add(comment);
      final repoKey = comment.effectiveRepoGroupKey;
      repos.add(repoKey);
      repoFiles.add((repoKey, comment.filePath));
    }
    return (
      Map<(String, String), List<ReviewCommentDraft>>.unmodifiable({
        for (final entry in byFile.entries)
          entry.key: List<ReviewCommentDraft>.unmodifiable(entry.value),
      }),
      Map<(String, String, String, int), List<ReviewCommentDraft>>.unmodifiable(
        {
          for (final entry in byLine.entries)
            entry.key: List<ReviewCommentDraft>.unmodifiable(entry.value),
        },
      ),
      repos.length,
      repoFiles.length,
    );
  }

  static List<List<SplitDiffRow>> _buildSplitRowsByHunk(List<DiffHunk> hunks) {
    if (hunks.isEmpty) return const [];
    return List<List<SplitDiffRow>>.unmodifiable([
      for (final hunk in hunks)
        List<SplitDiffRow>.unmodifiable(buildSplitDiffRows(hunk)),
    ]);
  }

  GitDiffTargetEntry? get activeEntry {
    if (entries.isEmpty) return null;
    final targetId = activeTargetId;
    if (targetId != null) {
      for (final e in entries) {
        if (e.id == targetId) return e;
      }
    }
    return entries.first;
  }

  GitDiffTargetEntry? entryById(String id) {
    for (final e in entries) {
      if (e.id == id) return e;
    }
    return null;
  }

  bool get isMultiRepo => entries.length > 1;
  GitDiffTarget? get activeTarget => activeEntry?.target;
  String? get rootPath => activeEntry?.target.repoPath;
  GitDiffScope get scope => activeEntry?.scope ?? GitDiffScope.working;
  GitCompareMode get compareMode =>
      activeEntry?.compareMode ?? GitCompareMode.threeDot;
  bool get statusLoading => activeEntry?.statusLoading ?? false;
  String? get statusError => activeEntry?.statusError;
  GitStatusView? get status => activeEntry?.status;
  bool get prLoading => activeEntry?.prLoading ?? false;
  PrStatusView? get prStatus => activeEntry?.prStatus;
  String? get prError => activeEntry?.prError;
  bool get reviewThreadsLoading => activeEntry?.reviewThreadsLoading ?? false;
  PrReviewThreadsView? get reviewThreads => activeEntry?.reviewThreads;
  String? get reviewThreadsError => activeEntry?.reviewThreadsError;
  int get unresolvedReviewCount => activeEntry?.unresolvedReviewCount ?? 0;
  int get outdatedReviewCount => activeEntry?.outdatedReviewCount ?? 0;
  int get resolvedReviewCount => activeEntry?.resolvedReviewCount ?? 0;
  bool get autoFixEnabled => activeEntry?.autoFixEnabled ?? false;
  GitRefsView? get refs => activeEntry?.refs;
  bool get refsLoading => activeEntry?.refsLoading ?? false;
  GitCommitsView? get commits => activeEntry?.commits;
  bool get commitsLoading => activeEntry?.commitsLoading ?? false;
  String? get commitsError => activeEntry?.commitsError;
  String? get activeCommitSha => activeEntry?.activeCommitSha;
  GitCommitInfoView? get activeCommit => activeEntry?.activeCommit;
  bool get isCommitFilterActive => activeEntry?.isCommitFilterActive ?? false;
  bool get isCrossBranchReadOnly => activeEntry?.isCrossBranchReadOnly ?? false;

  static ViewedScopeKey viewedScopeKey(GitDiffTargetEntry entry) => (
    entry.id,
    entry.scope,
    entry.activeCommitSha?.trim() ?? '',
    entry.scope == GitDiffScope.base ? (entry.effectiveBaseRef ?? '') : '',
    entry.scope == GitDiffScope.compare ? (entry.effectiveSourceRef ?? '') : '',
    entry.scope == GitDiffScope.compare ? (entry.effectiveTargetRef ?? '') : '',
    entry.scope == GitDiffScope.compare ? entry.compareMode.wireValue : '',
  );

  Set<String> viewedFilesForEntry(String targetId) {
    final entry = entryById(targetId);
    if (entry == null) return const {};
    return viewedFilesByScope[viewedScopeKey(entry)] ?? const {};
  }

  bool isFileViewed(String filePath, {String? targetId}) {
    final entry = targetId != null ? entryById(targetId) : activeEntry;
    if (entry == null) return false;
    final set = viewedFilesByScope[viewedScopeKey(entry)];
    return set != null && set.contains(filePath);
  }

  int viewedFileCountForEntry(String targetId) {
    final entry = entryById(targetId);
    final files = entry?.status?.files;
    if (entry == null || files == null || files.isEmpty) return 0;
    final set = viewedFilesByScope[viewedScopeKey(entry)];
    if (set == null || set.isEmpty) return 0;
    var count = 0;
    for (final f in files) {
      if (set.contains(f.path)) count++;
    }
    return count;
  }

  List<PrReviewThreadView> reviewThreadsForFile(String filePath) =>
      _threadsByFile[_normalizeThreadPath(filePath)] ?? const [];

  int unresolvedReviewCountForFile(String filePath) =>
      reviewThreadsForFile(filePath).where((t) => !t.isResolved).length;

  List<PrReviewThreadView> reviewThreadsForLine(
    String filePath, {
    required int lineNumber,
    required String side,
  }) =>
      _threadsByLine[(_normalizeThreadPath(filePath), side, lineNumber)] ??
      const [];

  List<PrReviewThreadView> get filteredReviewThreads {
    final all = reviewThreads?.threads ?? const <PrReviewThreadView>[];
    return switch (reviewFilter) {
      PrReviewFilter.unresolved =>
        all.where((t) => t.isUnresolvedActive).toList(),
      PrReviewFilter.outdated =>
        all.where((t) => !t.isResolved && t.isOutdated).toList(),
      PrReviewFilter.resolved => all.where((t) => t.isResolved).toList(),
    };
  }

  bool isThreadPending(String threadId) => pendingThreadIds.contains(threadId);

  bool isThreadAutoFixDispatched(String threadId) =>
      autoFixDispatchedThreadIds.contains(threadId);

  String? threadErrorFor(String threadId) => threadErrors[threadId];

  GitChangedFileView? get selectedFile {
    final files = activeEntry?.status?.files;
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
    if (hunks.isEmpty) return 0;
    final start = selectionStartIndex;
    final end = selectionEndIndex;
    if (start == null || end == null) return 0;
    return (end - start).abs() + 1;
  }

  String? get effectiveBranch => activeEntry?.effectiveBranch;
  bool get isDetachedHead => activeEntry?.isDetachedHead ?? true;

  int get reviewCommentRepoCount => _reviewCommentRepoCount;

  int get reviewCommentFileCount => _reviewCommentFileCount;

  List<ReviewCommentDraft> commentsForFile(
    String filePath, {
    String? targetKey,
  }) {
    final key = targetKey ?? activeEntry?.id ?? '';
    if (targetKey != null || key.isEmpty) {
      return _commentsByFile[(key, filePath)] ?? const [];
    }
    final exact = _commentsByFile[(key, filePath)];
    final unscoped = _commentsByFile[('', filePath)];
    if (unscoped == null || unscoped.isEmpty) return exact ?? const [];
    if (exact == null || exact.isEmpty) return unscoped;
    return reviewComments
        .where(
          (c) =>
              c.filePath == filePath &&
              (c.targetKey == key || c.targetKey.isEmpty),
        )
        .toList();
  }

  List<ReviewCommentDraft> commentsForLine(
    String filePath, {
    required int lineNumber,
    required String side,
    String? targetKey,
  }) {
    final key = targetKey ?? activeEntry?.id ?? '';
    if (targetKey != null || key.isEmpty) {
      return _commentsByLine[(key, filePath, side, lineNumber)] ?? const [];
    }
    final exact = _commentsByLine[(key, filePath, side, lineNumber)];
    final unscoped = _commentsByLine[('', filePath, side, lineNumber)];
    if (unscoped == null || unscoped.isEmpty) return exact ?? const [];
    if (exact == null || exact.isEmpty) return unscoped;
    return reviewComments
        .where(
          (c) =>
              c.filePath == filePath &&
              c.side == side &&
              c.endLine == lineNumber &&
              (c.targetKey == key || c.targetKey.isEmpty),
        )
        .toList();
  }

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

  bool isLineHighlighted(DiffLine line) {
    final start = highlightedStartLine;
    final targetFile = highlightedFilePath;
    if (start == null || targetFile == null || selectedFilePath != targetFile) {
      return false;
    }
    final end = highlightedEndLine ?? start;
    final newLine = line.newLine;
    if (newLine != null && newLine >= start && newLine <= end) return true;
    final oldLine = line.oldLine;
    if (line.kind == DiffLineKind.removed &&
        oldLine != null &&
        oldLine >= start &&
        oldLine <= end) {
      return true;
    }
    return false;
  }

  GitDiffState copyWith({
    List<GitDiffTargetEntry>? entries,
    String? activeTargetId,
    bool clearActiveTargetId = false,
    int? planId,
    bool clearPlanId = false,
    String? ticketId,
    bool clearTicketId = false,
    GitDiffViewMode? viewMode,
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
    String? highlightedFilePath,
    int? highlightedStartLine,
    int? highlightedEndLine,
    bool clearHighlightedLines = false,
    List<ReviewCommentDraft>? reviewComments,
    bool? reviewDrawerOpen,
    PrReviewFilter? reviewFilter,
    String? selectedReviewThreadId,
    bool clearSelectedReviewThreadId = false,
    Set<String>? pendingThreadIds,
    Set<String>? autoFixDispatchedThreadIds,
    Map<String, String>? threadErrors,
    bool? mutationBusy,
    String? mutationError,
    bool clearMutationError = false,
    String? mutationNotice,
    bool clearMutationNotice = false,
    Map<ViewedScopeKey, Set<String>>? viewedFilesByScope,
  }) {
    final nextComments = reviewComments ?? this.reviewComments;
    final (
      nextCommentsByFile,
      nextCommentsByLine,
      nextRepoCount,
      nextFileCount,
    ) = reviewComments != null
        ? _indexComments(reviewComments)
        : (
            _commentsByFile,
            _commentsByLine,
            _reviewCommentRepoCount,
            _reviewCommentFileCount,
          );
    final nextEntries = entries ?? this.entries;
    final nextActiveTargetId = clearActiveTargetId
        ? null
        : (activeTargetId ?? this.activeTargetId);
    final (
      nextThreadsByFile,
      nextThreadsByLine,
    ) = (entries != null || activeTargetId != null || clearActiveTargetId)
        ? _indexReviewThreads(nextEntries, nextActiveTargetId)
        : (_threadsByFile, _threadsByLine);
    final nextHunks = hunks ?? this.hunks;
    final nextSplitRows = hunks != null && !identical(hunks, this.hunks)
        ? _buildSplitRowsByHunk(hunks)
        : splitRowsByHunk;
    return GitDiffState._(
      nextCommentsByFile,
      nextCommentsByLine,
      nextRepoCount,
      nextFileCount,
      nextThreadsByFile,
      nextThreadsByLine,
      entries: nextEntries,
      activeTargetId: nextActiveTargetId,
      planId: clearPlanId ? null : (planId ?? this.planId),
      ticketId: clearTicketId ? null : (ticketId ?? this.ticketId),
      viewMode: viewMode ?? this.viewMode,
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
      highlightedFilePath: clearHighlightedLines
          ? null
          : (highlightedFilePath ?? this.highlightedFilePath),
      highlightedStartLine: clearHighlightedLines
          ? null
          : (highlightedStartLine ?? this.highlightedStartLine),
      highlightedEndLine: clearHighlightedLines
          ? null
          : (highlightedEndLine ?? this.highlightedEndLine),
      reviewComments: nextComments,
      reviewDrawerOpen: reviewDrawerOpen ?? this.reviewDrawerOpen,
      reviewFilter: reviewFilter ?? this.reviewFilter,
      selectedReviewThreadId: clearSelectedReviewThreadId
          ? null
          : (selectedReviewThreadId ?? this.selectedReviewThreadId),
      pendingThreadIds: pendingThreadIds != null
          ? Set<String>.unmodifiable(pendingThreadIds)
          : this.pendingThreadIds,
      autoFixDispatchedThreadIds: autoFixDispatchedThreadIds != null
          ? Set<String>.unmodifiable(autoFixDispatchedThreadIds)
          : this.autoFixDispatchedThreadIds,
      threadErrors: threadErrors != null
          ? Map<String, String>.unmodifiable(threadErrors)
          : this.threadErrors,
      mutationBusy: mutationBusy ?? this.mutationBusy,
      mutationError: clearMutationError
          ? null
          : (mutationError ?? this.mutationError),
      mutationNotice: clearMutationNotice
          ? null
          : (mutationNotice ?? this.mutationNotice),
      viewedFilesByScope: viewedFilesByScope ?? this.viewedFilesByScope,
    );
  }

  @override
  List<Object?> get props => [
    entries,
    activeTargetId,
    planId,
    ticketId,
    viewMode,
    selectedFilePath,
    diffLoading,
    diffError,
    activeDiff,
    hunks,
    selectionStartIndex,
    selectionEndIndex,
    highlightedFilePath,
    highlightedStartLine,
    highlightedEndLine,
    reviewComments,
    reviewDrawerOpen,
    reviewFilter,
    selectedReviewThreadId,
    pendingThreadIds,
    autoFixDispatchedThreadIds,
    threadErrors,
    mutationBusy,
    mutationError,
    mutationNotice,
    viewedFilesByScope,
  ];
}

const int _kMaxParallelStatusLoads = 4;

/// Manages single- or multi-repo git status, branch comparisons (`working`,
/// `base`, `compare`), single-file diffs, cross-repo batched inline review
/// comments, guarded git write actions, and `gh` PR status/actions for a
/// Right Dock Git Diff tab.
class GitDiffCubit extends Cubit<GitDiffState> {
  static const int defaultAutoFixMaxDispatchesPerPr = 5;
  static const Duration defaultAutoFixCooldown = Duration(seconds: 60);

  final ConnectionSessionPort sessionPort;
  final WorkspaceFsRepository? fsRepository;
  final Duration? autoFixPollInterval;
  final AutoFixDispatchStore _autoFixStore;
  final DateTime Function() _clock;
  final int autoFixMaxDispatchesPerPr;
  final Duration autoFixCooldown;
  AutoFixDispatchCallback? _autoFixDispatcher;
  StreamSubscription<HubConnectionSession>? _sessionSub;
  Timer? _autoFixTimer;
  bool _wasSessionPollable = false;
  bool _closing = false;
  bool _autoFixPollInFlight = false;
  bool _autoFixPollQueued = false;
  final Map<String, Completer<void>> _autoFixDispatchInFlight = {};
  final Map<String, (String entryId, PrReviewThreadsView view)>
  _autoFixDispatchPending = {};
  final Map<String, int> _statusReqIds = {};
  final Map<String, int> _prReqIds = {};
  final Map<String, int> _reviewThreadsReqIds = {};
  final Map<String, int> _refsReqIds = {};
  final Map<String, int> _commitsReqIds = {};
  final Map<String, AutoFixDispatchRecord> _autoFixRecordsByPr = {};
  final Set<String> _hydratedAutoFixPrKeys = {};
  final Map<(String, GitDiffScope), List<ReviewCommentDraft>> _draftBuckets =
      {};
  int _diffRequestId = 0;
  int _focusRequestId = 0;
  int _nextTargetSeq = 1;
  int _nextCommentSeq = 0;

  GitDiffCubit({
    required this.sessionPort,
    this.fsRepository,
    this.autoFixPollInterval,
    AutoFixDispatchStore? autoFixStore,
    DateTime Function()? clock,
    this.autoFixMaxDispatchesPerPr = defaultAutoFixMaxDispatchesPerPr,
    this.autoFixCooldown = defaultAutoFixCooldown,
    AutoFixDispatchCallback? onAutoFixDispatch,
  }) : _autoFixStore = autoFixStore ?? MemoryAutoFixDispatchStore(),
       _clock = clock ?? DateTime.now,
       _autoFixDispatcher = onAutoFixDispatch,
       super(const GitDiffState._({}, {}, 0, 0, {}, {})) {
    _wasSessionPollable = _isSessionPollable(sessionPort.currentSession);
    _sessionSub = sessionPort.sessionStream.listen(_handleSessionChange);
  }

  void setAutoFixDispatcher(AutoFixDispatchCallback? callback) {
    _autoFixDispatcher = callback;
  }

  bool get _isClosingOrClosed => _closing || isClosed;

  bool _isSessionPollable(HubConnectionSession session) =>
      session.isConnected && session.isForeground && session.isAdmin;

  bool _canAutoFixPollActiveEntry() {
    if (_isClosingOrClosed || !_isSessionPollable(sessionPort.currentSession)) {
      return false;
    }
    final active = state.activeEntry;
    return active != null &&
        active.autoFixEnabled &&
        !active.isCrossBranchReadOnly;
  }

  void _disableAutoFixForAllEntries() {
    if (_isClosingOrClosed) return;
    final hasEnabled = state.entries.any((e) => e.autoFixEnabled);
    if (!hasEnabled) return;
    final nextEntries = [
      for (final entry in state.entries)
        entry.autoFixEnabled
            ? entry.copyWith(autoFixEnabled: false, clearAutoFixPrNumber: true)
            : entry,
    ];
    emit(state.copyWith(entries: nextEntries));
  }

  void _handleSessionChange(HubConnectionSession session) {
    if (_isClosingOrClosed) return;
    final prevPollable = _wasSessionPollable;
    final pollable = _isSessionPollable(session);
    _wasSessionPollable = pollable;
    if (session.isConnected && !session.isAdmin) {
      _autoFixPollQueued = false;
      _autoFixDispatchPending.clear();
      _stopAutoFixTimer();
      _disableAutoFixForAllEntries();
      return;
    }
    if (!pollable) {
      _autoFixPollQueued = false;
      _stopAutoFixTimer();
      return;
    }
    if (!prevPollable) {
      if (_canAutoFixPollActiveEntry()) {
        unawaited(pollAutoFixNow());
      }
      return;
    }
    _syncAutoFixTimer();
  }

  void _stopAutoFixTimer() {
    _autoFixTimer?.cancel();
    _autoFixTimer = null;
  }

  void _syncAutoFixTimer() {
    final interval = autoFixPollInterval;
    if (_isClosingOrClosed ||
        interval == null ||
        interval <= Duration.zero ||
        !state.autoFixEnabled ||
        !_isSessionPollable(sessionPort.currentSession)) {
      if (!state.autoFixEnabled) {
        _autoFixPollQueued = false;
      }
      _stopAutoFixTimer();
      return;
    }
    if (_autoFixPollInFlight || _autoFixTimer != null) {
      return;
    }
    _autoFixTimer = Timer(interval, () {
      _autoFixTimer = null;
      if (!_canAutoFixPollActiveEntry()) return;
      unawaited(pollAutoFixNow());
    });
  }

  @override
  Future<void> close() async {
    _closing = true;
    _autoFixPollQueued = false;
    _autoFixDispatchPending.clear();
    _stopAutoFixTimer();
    await _sessionSub?.cancel();
    _sessionSub = null;
    _stopAutoFixTimer();
    await super.close();
  }

  WorkspaceFsRepository? get _fs =>
      fsRepository ?? sessionPort.currentSession.repositories?.workspaceFs;

  String? get _effectiveRepoPath => state.activeEntry?.effectiveRepoPath;

  (String, GitDiffScope)? _draftKeyForEntry(GitDiffTargetEntry? entry) {
    if (entry == null) return null;
    final root = entry.target.repoPath.trim();
    if (root.isEmpty) return null;
    return (root, entry.scope);
  }

  bool _belongsToEntry(
    ReviewCommentDraft comment,
    GitDiffTargetEntry entry, {
    int? entryCount,
  }) {
    if (comment.targetKey == entry.id) return true;
    final count = entryCount ?? state.entries.length;
    return count == 1 && comment.targetKey.isEmpty;
  }

  void _saveBucket((String, GitDiffScope) key, List<ReviewCommentDraft> items) {
    if (items.isEmpty) {
      _draftBuckets.remove(key);
    } else {
      _draftBuckets[key] = List<ReviewCommentDraft>.unmodifiable(items);
    }
  }

  void _saveEntryDrafts(
    GitDiffTargetEntry entry, [
    List<ReviewCommentDraft>? allComments,
  ]) {
    final key = _draftKeyForEntry(entry);
    if (key == null) return;
    final source = allComments ?? state.reviewComments;
    final entryDrafts = source.where((c) => _belongsToEntry(c, entry)).toList();
    _saveBucket(key, entryDrafts);
  }

  void _syncBucketsForCurrentEntries(List<ReviewCommentDraft> allComments) {
    for (final entry in state.entries) {
      _saveEntryDrafts(entry, allComments);
    }
  }

  List<ReviewCommentDraft> _loadBucketForEntry(
    String rootPath,
    GitDiffScope scope,
    String targetEntryId,
  ) {
    final trimmed = rootPath.trim();
    if (trimmed.isEmpty) return const [];
    final saved = _draftBuckets[(trimmed, scope)];
    if (saved == null || saved.isEmpty) return const [];
    return [
      for (final c in saved)
        c.targetKey == targetEntryId ? c : c.copyWith(targetKey: targetEntryId),
    ];
  }

  List<ReviewCommentDraft> _mergeDraftLists(
    List<ReviewCommentDraft> primary,
    List<ReviewCommentDraft> secondary,
  ) {
    final seen = <String>{};
    final out = <ReviewCommentDraft>[];
    for (final c in primary) {
      if (seen.add(c.id)) out.add(c);
    }
    for (final c in secondary) {
      if (seen.add(c.id)) out.add(c);
    }
    return out;
  }

  String _allocTargetId(GitDiffTarget t) {
    final raw = t.key?.trim();
    if (raw != null && raw.isNotEmpty) {
      final candidate = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      if (!state.entries.any((e) => e.id == candidate)) return candidate;
    }
    return 't${_nextTargetSeq++}';
  }

  List<GitDiffTargetEntry> _buildEntries(List<GitDiffTarget> rawTargets) {
    final out = <GitDiffTargetEntry>[];
    final seen = <String>{};
    final usedIds = <String>{};
    for (final t in rawTargets) {
      if (t.repoPath.trim().isEmpty) continue;
      final dk = t.dedupeKey;
      if (!seen.add(dk)) continue;
      final keyPart = t.key?.trim();
      String id;
      if (keyPart != null && keyPart.isNotEmpty) {
        final clean = keyPart.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        id = usedIds.contains(clean) ? 't${_nextTargetSeq++}' : clean;
      } else {
        id = 't${_nextTargetSeq++}';
      }
      usedIds.add(id);
      out.add(
        GitDiffTargetEntry(
          id: id,
          target: t,
          activeCommitSha: t.commitSha?.trim().isNotEmpty == true
              ? t.commitSha!.trim()
              : null,
        ),
      );
    }
    return out;
  }

  void _updateEntry(
    String id,
    GitDiffTargetEntry Function(GitDiffTargetEntry entry) transform,
  ) {
    final nextEntries = [
      for (final e in state.entries)
        if (e.id == id) transform(e) else e,
    ];
    emit(state.copyWith(entries: nextEntries));
  }

  Future<void> initialize({
    String? initialRoot,
    List<GitDiffTarget>? initialTargets,
    int? planId,
    String? ticketId,
    required List<ProjectView> localProjects,
  }) async {
    final targets = <GitDiffTarget>[];
    if (initialTargets != null && initialTargets.isNotEmpty) {
      targets.addAll(initialTargets);
    } else {
      final trimmed = initialRoot?.trim();
      String? resolved = trimmed != null && trimmed.isNotEmpty ? trimmed : null;
      if (resolved == null && localProjects.isNotEmpty) {
        resolved = localProjects.first.path?.trim();
      }
      if (resolved != null && resolved.isNotEmpty) {
        targets.add(GitDiffTarget(repoPath: resolved, scope: 'working'));
      }
    }
    final entries = _buildEntries(targets);
    emit(
      state.copyWith(
        entries: entries,
        activeTargetId: entries.isNotEmpty ? entries.first.id : null,
        clearActiveTargetId: entries.isEmpty,
        planId: planId,
        clearPlanId: planId == null,
        ticketId: ticketId,
        clearTicketId: ticketId == null,
      ),
    );
    if (entries.isNotEmpty) {
      await refreshAll();
    }
  }

  Future<void> applyTargets(
    List<GitDiffTarget> targets, {
    int? planId,
    String? ticketId,
    bool preserveComments = false,
  }) async {
    final entries = _buildEntries(targets);
    emit(
      state.copyWith(
        entries: entries,
        activeTargetId: entries.isNotEmpty ? entries.first.id : null,
        clearActiveTargetId: entries.isEmpty,
        planId: planId ?? state.planId,
        ticketId: ticketId ?? state.ticketId,
        clearSelectedFilePath: true,
        clearActiveDiff: true,
        hunks: const [],
        clearSelection: true,
        clearDiffError: true,
        reviewComments: preserveComments ? state.reviewComments : const [],
        clearMutationError: true,
        clearMutationNotice: true,
      ),
    );
    if (entries.isNotEmpty) {
      await refreshAll();
    }
  }

  Future<void> addTarget(GitDiffTarget target) async {
    final trimmedPath = target.repoPath.trim();
    if (trimmedPath.isEmpty) return;
    final existing = state.entries.where(
      (e) => e.target.dedupeKey == target.dedupeKey,
    );
    if (existing.isNotEmpty) {
      selectTarget(existing.first.id);
      return;
    }
    final entry = GitDiffTargetEntry(
      id: _allocTargetId(target),
      target: target,
      activeCommitSha: target.commitSha?.trim().isNotEmpty == true
          ? target.commitSha!.trim()
          : null,
    );
    emit(
      state.copyWith(
        entries: [...state.entries, entry],
        activeTargetId: entry.id,
        clearSelectedFilePath: true,
        clearActiveDiff: true,
        hunks: const [],
        clearSelection: true,
        clearDiffError: true,
      ),
    );
    await loadStatus(targetId: entry.id);
    final updated = state.entryById(entry.id);
    if (!isClosed && updated != null && !updated.isCrossBranchReadOnly) {
      await loadPrStatus(targetId: entry.id);
    }
  }

  Future<void> removeTarget(String targetId) async {
    if (state.entries.length <= 1) return;
    final nextEntries = state.entries.where((e) => e.id != targetId).toList();
    if (nextEntries.length == state.entries.length) return;
    final removedActive = state.activeTargetId == targetId;
    final nextActiveId = removedActive
        ? nextEntries.first.id
        : state.activeTargetId;
    final nextComments = state.reviewComments
        .where((c) => c.targetKey != targetId)
        .toList();
    final nextViewed = {
      for (final kv in state.viewedFilesByScope.entries)
        if (kv.key.$1 != targetId) kv.key: kv.value,
    };
    emit(
      state.copyWith(
        entries: nextEntries,
        activeTargetId: nextActiveId,
        clearSelectedFilePath: removedActive,
        clearActiveDiff: removedActive,
        hunks: removedActive ? const [] : state.hunks,
        clearSelection: removedActive,
        clearDiffError: removedActive,
        reviewComments: nextComments,
        viewedFilesByScope: Map.unmodifiable(nextViewed),
      ),
    );
    if (removedActive && nextActiveId != null) {
      final files = state.entryById(nextActiveId)?.status?.files ?? const [];
      if (files.isNotEmpty) {
        await loadDiff(files.first.path, targetId: nextActiveId);
      }
    }
  }

  void toggleTargetCollapsed(String targetId) {
    final entry = state.entryById(targetId);
    if (entry == null) return;
    _updateEntry(targetId, (e) => e.copyWith(collapsed: !e.collapsed));
  }

  void selectTarget(String targetId) {
    if (state.activeTargetId == targetId) return;
    final entry = state.entryById(targetId);
    if (entry == null) return;
    emit(
      state.copyWith(
        activeTargetId: targetId,
        clearSelectedFilePath: true,
        clearActiveDiff: true,
        hunks: const [],
        clearSelection: true,
        clearDiffError: true,
      ),
    );
    if (!entry.isCrossBranchReadOnly &&
        entry.prStatus == null &&
        !entry.prLoading) {
      // Load PR status lazily when switching to another repo in multi-repo mode.
      unawaited(loadPrStatus(targetId: targetId));
    }
    _syncAutoFixTimer();
  }

  Future<void> setRootPath(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return;
    final active = state.activeEntry;
    if (active == null) {
      await initialize(initialRoot: trimmed, localProjects: const []);
      return;
    }
    if (trimmed == active.target.repoPath) return;
    _saveEntryDrafts(active);
    final otherComments = state.reviewComments
        .where((c) => !_belongsToEntry(c, active))
        .toList();
    final loadedComments = _loadBucketForEntry(
      trimmed,
      GitDiffScope.working,
      active.id,
    );
    final nextTarget = GitDiffTarget(repoPath: trimmed, scope: 'working');
    _updateEntry(
      active.id,
      (e) => e.copyWith(
        target: nextTarget,
        clearStatus: true,
        clearStatusError: true,
        clearPrStatus: true,
        clearPrError: true,
        clearReviewThreads: true,
        clearReviewThreadsError: true,
        autoFixEnabled: false,
        clearAutoFixPrNumber: true,
        clearRefs: true,
        clearCommits: true,
        clearCommitsError: true,
        clearActiveCommitSha: true,
      ),
    );
    final nextViewed = {
      for (final kv in state.viewedFilesByScope.entries)
        if (kv.key.$1 != active.id) kv.key: kv.value,
    };
    _autoFixPollQueued = false;
    _stopAutoFixTimer();
    emit(
      state.copyWith(
        clearSelectedFilePath: true,
        clearActiveDiff: true,
        hunks: const [],
        clearSelection: true,
        clearDiffError: true,
        reviewComments: [...otherComments, ...loadedComments],
        viewedFilesByScope: Map.unmodifiable(nextViewed),
        clearMutationError: true,
        clearMutationNotice: true,
      ),
    );
    await Future.wait([
      loadStatus(targetId: active.id),
      loadPrStatus(targetId: active.id),
    ]);
  }

  Future<void> setScope(GitDiffScope scope) async {
    final active = state.activeEntry;
    if (active == null || active.scope == scope) return;
    _saveEntryDrafts(active);
    final otherComments = state.reviewComments
        .where((c) => !_belongsToEntry(c, active))
        .toList();
    final loadedComments = _loadBucketForEntry(
      active.target.repoPath,
      scope,
      active.id,
    );
    GitDiffTarget nextTarget = active.target.copyWith(
      scope: scope.wireValue,
      compareMode: scope == GitDiffScope.compare
          ? (active.target.compareMode ?? 'three-dot')
          : null,
      clearCompareMode: scope != GitDiffScope.compare,
    );
    if (scope == GitDiffScope.compare) {
      // Seed sensible defaults from known status/refs so compare loads cleanly.
      if (nextTarget.sourceRef == null || nextTarget.sourceRef!.isEmpty) {
        final br = active.effectiveBranch;
        final src = (br != null && br.isNotEmpty && !br.startsWith('HEAD ('))
            ? br
            : 'HEAD';
        nextTarget = nextTarget.copyWith(sourceRef: src);
      }
      if (nextTarget.targetRef == null || nextTarget.targetRef!.isEmpty) {
        final def =
            active.refs?.defaultBaseRef ??
            (active._statusHasCommitOverride ? null : active.status?.baseRef);
        if (def != null && def.isNotEmpty) {
          nextTarget = nextTarget.copyWith(targetRef: def);
        }
      }
    }
    _updateEntry(
      active.id,
      (e) => e.copyWith(
        target: nextTarget,
        clearStatusError: true,
        clearCommits: true,
        clearCommitsError: true,
        clearActiveCommitSha: true,
      ),
    );
    emit(
      state.copyWith(
        clearActiveDiff: true,
        hunks: const [],
        clearSelection: true,
        clearDiffError: true,
        reviewComments: [...otherComments, ...loadedComments],
      ),
    );
    if (scope == GitDiffScope.compare && active.refs == null) {
      await loadRefs(active.id);
    }
    await loadStatus(targetId: active.id);
  }

  Future<void> updateActiveCompare({
    GitDiffScope? scope,
    String? sourceRef,
    String? targetRef,
    GitCompareMode? compareMode,
  }) async {
    final active = state.activeEntry;
    if (active == null) return;
    final nextScope = scope ?? GitDiffScope.compare;
    final nextTarget = active.target.copyWith(
      scope: nextScope.wireValue,
      sourceRef: sourceRef ?? active.target.sourceRef,
      targetRef: targetRef ?? active.target.targetRef,
      compareMode: (compareMode ?? active.compareMode).wireValue,
    );
    _updateEntry(
      active.id,
      (e) => e.copyWith(
        target: nextTarget,
        clearStatusError: true,
        clearCommits: true,
        clearCommitsError: true,
        clearActiveCommitSha: true,
      ),
    );
    emit(
      state.copyWith(
        clearActiveDiff: true,
        hunks: const [],
        clearSelection: true,
        clearDiffError: true,
        reviewComments: state.reviewComments
            .where((c) => c.targetKey != active.id)
            .toList(),
      ),
    );
    await loadStatus(targetId: active.id);
  }

  Future<void> swapCompareRefs() async {
    final active = state.activeEntry;
    if (active == null || active.scope != GitDiffScope.compare) return;
    final src = active.effectiveSourceRef;
    final dst = active.effectiveTargetRef;
    if (src == null || src.isEmpty || dst == null || dst.isEmpty) return;
    await updateActiveCompare(sourceRef: dst, targetRef: src);
  }

  void setViewMode(GitDiffViewMode mode) {
    if (state.viewMode == mode) return;
    emit(state.copyWith(viewMode: mode));
  }

  void toggleFileViewed(String filePath, {String? targetId}) {
    final currentlyViewed = state.isFileViewed(filePath, targetId: targetId);
    setFileViewed(filePath, !currentlyViewed, targetId: targetId);
  }

  void setFileViewed(String filePath, bool viewed, {String? targetId}) {
    final entry = targetId != null
        ? state.entryById(targetId)
        : state.activeEntry;
    if (entry == null) return;
    final key = GitDiffState.viewedScopeKey(entry);
    final current = state.viewedFilesByScope[key] ?? const <String>{};
    if (viewed && current.contains(filePath)) return;
    if (!viewed && !current.contains(filePath)) return;
    final nextSet = Set<String>.of(current);
    if (viewed) {
      nextSet.add(filePath);
    } else {
      nextSet.remove(filePath);
    }
    final nextMap = Map<ViewedScopeKey, Set<String>>.of(
      state.viewedFilesByScope,
    );
    if (nextSet.isEmpty) {
      nextMap.remove(key);
    } else {
      nextMap[key] = Set<String>.unmodifiable(nextSet);
    }
    emit(state.copyWith(viewedFilesByScope: Map.unmodifiable(nextMap)));
  }

  Future<void> selectCommit(String? commitSha, {String? targetId}) async {
    final entry = targetId != null
        ? state.entryById(targetId)
        : state.activeEntry;
    if (entry == null) return;
    final trimmed = commitSha?.trim();
    final nextSha = (trimmed == null || trimmed.isEmpty) ? null : trimmed;
    if (entry.activeCommitSha == nextSha) return;
    _updateEntry(
      entry.id,
      (e) => e.copyWith(
        activeCommitSha: nextSha,
        clearActiveCommitSha: nextSha == null,
        clearStatusError: true,
      ),
    );
    // Preserve existing inline review comments when toggling commit filters.
    emit(
      state.copyWith(
        clearActiveDiff: true,
        hunks: const [],
        clearSelection: true,
        clearDiffError: true,
      ),
    );
    await loadStatus(targetId: entry.id);
  }

  Future<void> loadCommits(String targetId, {String? query}) async {
    final fs = _fs;
    final entry = state.entryById(targetId);
    if (fs == null || entry == null) return;
    final repoPath = entry.effectiveRepoPath;
    if (repoPath.isEmpty) return;
    final reqId = (_commitsReqIds[targetId] ?? 0) + 1;
    _commitsReqIds[targetId] = reqId;
    _updateEntry(
      targetId,
      (e) => e.copyWith(commitsLoading: true, clearCommitsError: true),
    );
    try {
      final result = await fs.gitCommits(
        path: repoPath,
        scope: entry.scope.wireValue,
        baseRef: entry.scope == GitDiffScope.base
            ? entry.effectiveBaseRef
            : null,
        sourceRef: entry.scope == GitDiffScope.compare
            ? entry.effectiveSourceRef
            : null,
        targetRef: entry.scope == GitDiffScope.compare
            ? entry.effectiveTargetRef
            : null,
        query: query,
        planId: state.planId,
        ticketId: state.ticketId,
      );
      if (isClosed || _commitsReqIds[targetId] != reqId) return;
      _updateEntry(
        targetId,
        (e) => e.copyWith(commitsLoading: false, commits: result),
      );
    } catch (e) {
      if (isClosed || _commitsReqIds[targetId] != reqId) return;
      _updateEntry(
        targetId,
        (ent) => ent.copyWith(
          commitsLoading: false,
          commitsError: formatHubError(
            e,
            fallbackPrefix: 'Failed to load git commits',
          ),
        ),
      );
    }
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
    String? targetKey,
    String? repoLabel,
    String? repoPath,
    String? diffContextLabel,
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
    final active = state.activeEntry;
    final id = 'rc_${++_nextCommentSeq}';
    final lo = endLine != null && endLine < startLine ? endLine : startLine;
    final hi = endLine != null && endLine > startLine ? endLine : startLine;
    final draft = ReviewCommentDraft(
      id: id,
      targetKey: targetKey ?? active?.id ?? '',
      repoLabel: repoLabel ?? active?.target.displayName,
      repoPath: repoPath ?? active?.effectiveRepoPath,
      diffContextLabel: diffContextLabel ?? active?.diffContextLabel,
      filePath: filePath,
      startLine: lo,
      endLine: hi,
      side: side,
      hunkHeader: hunkHeader,
      codeSnippet: codeSnippet,
      body: trimmed,
    );
    final updated = [...state.reviewComments, draft];
    _syncBucketsForCurrentEntries(updated);
    emit(state.copyWith(reviewComments: updated));
  }

  void updateReviewComment(String id, String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) return;
    final updated = [
      for (final c in state.reviewComments)
        if (c.id == id) c.copyWith(body: trimmed) else c,
    ];
    _syncBucketsForCurrentEntries(updated);
    emit(state.copyWith(reviewComments: updated));
  }

  void deleteReviewComment(String id) {
    final updated = state.reviewComments.where((c) => c.id != id).toList();
    _syncBucketsForCurrentEntries(updated);
    emit(state.copyWith(reviewComments: updated));
  }

  void clearReviewComments() {
    for (final entry in state.entries) {
      final key = _draftKeyForEntry(entry);
      if (key != null) {
        _draftBuckets.remove(key);
      }
    }
    if (state.reviewComments.isEmpty) return;
    emit(state.copyWith(reviewComments: const []));
  }

  /// Restores a recently cleared batch of review comments for the target
  /// `(rootPath, scope)` key (defaulting to the active entry). If the user has
  /// already switched to a different `(rootPath, scope)`, the drafts are
  /// restored into that saved bucket so switching back recovers them.
  void restoreReviewComments(
    List<ReviewCommentDraft> comments, {
    String? rootPath,
    GitDiffScope? scope,
  }) {
    if (comments.isEmpty) return;
    final active = state.activeEntry;
    final activeKey = _draftKeyForEntry(active);
    final explicitRoot = rootPath?.trim();
    final targetKey =
        (explicitRoot != null && explicitRoot.isNotEmpty && scope != null)
        ? (explicitRoot, scope)
        : activeKey;
    if (targetKey == null) return;

    if (active != null && activeKey == targetKey) {
      final remapped = [
        for (final c in comments)
          (state.entries.length == 1 && c.targetKey != active.id)
              ? c.copyWith(targetKey: active.id)
              : c,
      ];
      final merged = _mergeDraftLists(remapped, state.reviewComments);
      _syncBucketsForCurrentEntries(merged);
      emit(state.copyWith(reviewComments: merged));
      return;
    }

    final existing = _draftBuckets[targetKey] ?? const <ReviewCommentDraft>[];
    _saveBucket(targetKey, _mergeDraftLists(comments, existing));
  }

  void pruneCommentsForFile(String filePath, {String? targetKey}) {
    if (state.reviewComments.isEmpty) return;
    final key = targetKey ?? state.activeEntry?.id ?? '';
    final next = state.reviewComments
        .where(
          (c) =>
              !(c.filePath == filePath &&
                  (c.targetKey == key ||
                      (targetKey == null && c.targetKey.isEmpty))),
        )
        .toList();
    if (next.length == state.reviewComments.length) return;
    _syncBucketsForCurrentEntries(next);
    emit(state.copyWith(reviewComments: next));
  }

  String formatReviewBatch() {
    if (state.reviewComments.isEmpty) return '';
    return formatReviewBatchMessage(state.reviewComments);
  }

  void dismissMutationFeedback() {
    if (state.mutationError == null && state.mutationNotice == null) return;
    emit(state.copyWith(clearMutationError: true, clearMutationNotice: true));
  }

  Future<void> refreshAll() async {
    final entries = List<GitDiffTargetEntry>.of(state.entries);
    if (entries.isEmpty) return;

    // Load git statuses with bounded parallelism so multi-repo tabs stay snappy.
    var cursor = 0;
    final workerCount = entries.length < _kMaxParallelStatusLoads
        ? entries.length
        : _kMaxParallelStatusLoads;
    await Future.wait([
      for (var i = 0; i < workerCount; i++)
        () async {
          while (!isClosed) {
            final idx = cursor++;
            if (idx >= entries.length) return;
            await loadStatus(targetId: entries[idx].id);
          }
        }(),
    ]);

    if (isClosed) return;
    final active = state.activeEntry;
    if (active != null && !active.isCrossBranchReadOnly) {
      await loadPrStatus(targetId: active.id);
    }
  }

  Future<void> loadRefs(String targetId, {String? query}) async {
    final fs = _fs;
    final entry = state.entryById(targetId);
    if (fs == null || entry == null) return;
    final repoPath = entry.effectiveRepoPath;
    if (repoPath.isEmpty) return;
    final reqId = (_refsReqIds[targetId] ?? 0) + 1;
    _refsReqIds[targetId] = reqId;
    _updateEntry(targetId, (e) => e.copyWith(refsLoading: true));
    try {
      final result = await fs.gitRefs(
        path: repoPath,
        query: query,
        planId: state.planId,
        ticketId: state.ticketId,
      );
      if (isClosed || _refsReqIds[targetId] != reqId) return;
      _updateEntry(
        targetId,
        (e) => e.copyWith(refsLoading: false, refs: result),
      );
    } catch (_) {
      if (isClosed || _refsReqIds[targetId] != reqId) return;
      _updateEntry(targetId, (e) => e.copyWith(refsLoading: false));
    }
  }

  Future<void> loadStatus({String? targetId}) async {
    final fs = _fs;
    final entry = targetId != null
        ? state.entryById(targetId)
        : state.activeEntry;
    if (fs == null || entry == null) return;
    final root = entry.target.repoPath.trim();
    if (root.isEmpty) return;

    final reqId = (_statusReqIds[entry.id] ?? 0) + 1;
    _statusReqIds[entry.id] = reqId;
    _updateEntry(
      entry.id,
      (e) => e.copyWith(statusLoading: true, clearStatusError: true),
    );
    try {
      final result = await fs.gitStatus(
        path: root,
        scope: entry.scope.wireValue,
        baseRef: entry.scope == GitDiffScope.base
            ? entry.target.targetRef
            : null,
        sourceRef: entry.scope == GitDiffScope.compare
            ? entry.target.sourceRef
            : null,
        targetRef: entry.scope == GitDiffScope.compare
            ? entry.target.targetRef
            : null,
        compareMode: entry.scope == GitDiffScope.compare
            ? entry.compareMode.wireValue
            : null,
        commitSha: entry.activeCommitSha,
        planId: state.planId,
        ticketId: state.ticketId,
      );
      if (isClosed || _statusReqIds[entry.id] != reqId) return;

      _updateEntry(
        entry.id,
        (e) => e.copyWith(statusLoading: false, status: result),
      );

      final refreshedEntry = state.entryById(entry.id);
      if (result.isGitRepo &&
          refreshedEntry != null &&
          refreshedEntry.commits == null &&
          !refreshedEntry.commitsLoading) {
        unawaited(loadCommits(entry.id));
      }

      final isActive = state.activeEntry?.id == entry.id;
      if (isActive) {
        String? nextSelected = state.selectedFilePath;
        final stillPresent =
            nextSelected != null &&
            result.files.any((f) => f.path == nextSelected);
        if (!stillPresent) {
          nextSelected = result.files.isNotEmpty
              ? result.files.first.path
              : null;
        }
        emit(
          state.copyWith(
            selectedFilePath: nextSelected,
            clearSelectedFilePath: nextSelected == null,
            clearActiveDiff: nextSelected == null,
            hunks: nextSelected == null ? const [] : state.hunks,
            clearSelection: nextSelected != state.selectedFilePath,
          ),
        );
        if (result.isGitRepo && nextSelected != null) {
          await loadDiff(nextSelected, targetId: entry.id);
        }
      }
    } catch (e) {
      if (isClosed || _statusReqIds[entry.id] != reqId) return;
      _updateEntry(
        entry.id,
        (ent) => ent.copyWith(
          statusLoading: false,
          statusError: formatHubError(
            e,
            fallbackPrefix: 'Failed to load git status',
          ),
        ),
      );
    }
  }

  Future<void> loadPrStatus({String? targetId}) =>
      _loadPrStatus(targetId: targetId);

  Future<void> _loadPrStatus({
    String? targetId,
    bool skipReviewThreadsWhenClosed = false,
  }) async {
    final fs = _fs;
    final entry = targetId != null
        ? state.entryById(targetId)
        : state.activeEntry;
    if (fs == null || entry == null) return;
    final root = entry.effectiveRepoPath;
    if (root.isEmpty) return;

    final reqId = (_prReqIds[entry.id] ?? 0) + 1;
    _prReqIds[entry.id] = reqId;
    _updateEntry(
      entry.id,
      (e) => e.copyWith(prLoading: true, clearPrError: true),
    );
    try {
      final result = await fs.prStatus(path: root);
      if (_isClosingOrClosed || _prReqIds[entry.id] != reqId) return;
      final current = state.entryById(entry.id);
      final hasPr = result.pr != null;
      final prOpen = result.pr?.isOpen ?? false;
      final nextPrNumber = result.pr?.number;
      final prChanged =
          current != null &&
          current.autoFixEnabled &&
          (nextPrNumber == null || current.autoFixPrNumber != nextPrNumber);
      final disableAutoFix = prChanged || !hasPr || !prOpen;
      _updateEntry(
        entry.id,
        (e) => e.copyWith(
          prLoading: false,
          prStatus: result,
          clearReviewThreads: !hasPr,
          clearReviewThreadsError: !hasPr,
          autoFixEnabled: disableAutoFix ? false : e.autoFixEnabled,
          clearAutoFixPrNumber: disableAutoFix,
        ),
      );
      if (disableAutoFix) {
        _syncAutoFixTimer();
      }
      if (hasPr &&
          !_isClosingOrClosed &&
          (!skipReviewThreadsWhenClosed || prOpen)) {
        await loadPrReviewThreads(targetId: entry.id, prNumber: nextPrNumber);
      }
    } catch (e) {
      if (_isClosingOrClosed || _prReqIds[entry.id] != reqId) return;
      _updateEntry(
        entry.id,
        (ent) => ent.copyWith(
          prLoading: false,
          prError: formatHubError(e, fallbackPrefix: '加载 PR 状态失败'),
        ),
      );
    }
  }

  PrReviewThreadsView _withUpdatedThreads(
    PrReviewThreadsView base,
    List<PrReviewThreadView> threads,
  ) {
    var unresolved = 0;
    var outdated = 0;
    var resolved = 0;
    for (final t in threads) {
      if (t.isResolved) {
        resolved++;
      } else if (t.isOutdated) {
        outdated++;
      } else {
        unresolved++;
      }
    }
    return PrReviewThreadsView(
      isGitRepo: base.isGitRepo,
      repoRoot: base.repoRoot,
      branch: base.branch,
      ghAvailable: base.ghAvailable,
      ghAuthenticated: base.ghAuthenticated,
      ghNotice: base.ghNotice,
      prNumber: base.prNumber,
      prUrl: base.prUrl,
      truncated: base.truncated,
      threads: List<PrReviewThreadView>.unmodifiable(threads),
      unresolvedCount: unresolved,
      outdatedCount: outdated,
      resolvedCount: resolved,
    );
  }

  Future<void> loadPrReviewThreads({String? targetId, int? prNumber}) async {
    final fs = _fs;
    final entry = targetId != null
        ? state.entryById(targetId)
        : state.activeEntry;
    if (fs == null || entry == null) return;
    final root = entry.effectiveRepoPath;
    if (root.isEmpty) return;

    final reqId = (_reviewThreadsReqIds[entry.id] ?? 0) + 1;
    _reviewThreadsReqIds[entry.id] = reqId;
    _updateEntry(
      entry.id,
      (e) =>
          e.copyWith(reviewThreadsLoading: true, clearReviewThreadsError: true),
    );
    try {
      final result = await fs.prReviewThreads(
        path: root,
        prNumber: prNumber ?? entry.prStatus?.pr?.number,
      );
      if (_isClosingOrClosed || _reviewThreadsReqIds[entry.id] != reqId) return;
      _updateEntry(
        entry.id,
        (e) => e.copyWith(
          reviewThreadsLoading: false,
          reviewThreads: result,
          clearReviewThreadsError: true,
        ),
      );
      final updated = state.entryById(entry.id);
      if (updated != null &&
          updated.autoFixEnabled &&
          updated.id == state.activeEntry?.id &&
          sessionPort.currentSession.isAdmin) {
        await _dispatchAutoFixForNewThreads(updated, result);
      }
    } catch (e) {
      if (_isClosingOrClosed || _reviewThreadsReqIds[entry.id] != reqId) return;
      _updateEntry(
        entry.id,
        (ent) => ent.copyWith(
          reviewThreadsLoading: false,
          reviewThreadsError: formatHubError(e, fallbackPrefix: '加载 PR 评审失败'),
        ),
      );
    }
  }

  void toggleReviewDrawer({bool? open}) {
    final next = open ?? !state.reviewDrawerOpen;
    if (state.reviewDrawerOpen == next) return;
    emit(state.copyWith(reviewDrawerOpen: next));
  }

  void setReviewFilter(PrReviewFilter filter) {
    if (state.reviewFilter == filter) return;
    emit(state.copyWith(reviewFilter: filter));
  }

  Future<void> jumpToReviewThread(PrReviewThreadView thread) async {
    emit(state.copyWith(selectedReviewThreadId: thread.id));
    final line = thread.effectiveLine;
    await focusFileAndLines(
      filePath: thread.path,
      startLine: line,
      endLine: line,
    );
  }

  void clearThreadError(String threadId) {
    if (!state.threadErrors.containsKey(threadId)) return;
    final nextErrors = Map<String, String>.from(state.threadErrors)
      ..remove(threadId);
    emit(state.copyWith(threadErrors: nextErrors));
  }

  Future<bool> replyToReviewThread({
    required String threadId,
    required String body,
    bool alsoResolve = false,
  }) async {
    final trimmed = body.trim();
    final fs = _fs;
    final active = state.activeEntry;
    final root = _effectiveRepoPath;
    final currentView = active?.reviewThreads;
    if (trimmed.isEmpty ||
        fs == null ||
        active == null ||
        root == null ||
        root.isEmpty ||
        currentView == null ||
        state.pendingThreadIds.contains(threadId)) {
      return false;
    }

    final threadIdx = currentView.threads.indexWhere((t) => t.id == threadId);
    if (threadIdx < 0) return false;

    final snapshot = currentView;
    final targetThread = currentView.threads[threadIdx];
    final optimisticComment = PrReviewCommentView(
      id: 'optimistic_${DateTime.now().microsecondsSinceEpoch}',
      author: 'you',
      body: trimmed,
      createdAt: DateTime.now().toUtc().toIso8601String(),
    );
    final optimisticThreads = List<PrReviewThreadView>.of(currentView.threads);
    optimisticThreads[threadIdx] = targetThread.copyWith(
      comments: [...targetThread.comments, optimisticComment],
      isResolved: alsoResolve ? true : targetThread.isResolved,
    );
    final nextPending = {...state.pendingThreadIds, threadId};
    final nextErrors = Map<String, String>.from(state.threadErrors)
      ..remove(threadId);

    _updateEntry(
      active.id,
      (e) => e.copyWith(
        reviewThreads: _withUpdatedThreads(currentView, optimisticThreads),
      ),
    );
    emit(
      state.copyWith(
        pendingThreadIds: nextPending,
        threadErrors: nextErrors,
        clearMutationError: true,
        clearMutationNotice: true,
      ),
    );

    PrReviewCommentView? confirmedComment;
    try {
      final replyRes = await fs.prReviewReply(
        path: root,
        threadId: threadId,
        body: trimmed,
      );
      if (isClosed) return false;
      confirmedComment = replyRes.comment;

      var resolvedState = targetThread.isResolved;
      if (alsoResolve) {
        final resolveRes = await fs.prReviewResolve(
          path: root,
          threadId: threadId,
          resolved: true,
        );
        if (isClosed) return false;
        resolvedState = resolveRes.isResolved;
      }

      final latestEntry = state.entryById(active.id);
      final latestView = latestEntry?.reviewThreads ?? snapshot;
      final latestThreads = [
        for (final t in latestView.threads)
          if (t.id == threadId)
            t.copyWith(
              isResolved: resolvedState,
              comments: [
                for (final c in t.comments)
                  if (c.id != optimisticComment.id &&
                      c.id != confirmedComment.id)
                    c,
                confirmedComment,
              ],
            )
          else
            t,
      ];
      _updateEntry(
        active.id,
        (e) => e.copyWith(
          reviewThreads: _withUpdatedThreads(latestView, latestThreads),
        ),
      );
      final donePending = Set<String>.from(state.pendingThreadIds)
        ..remove(threadId);
      emit(
        state.copyWith(
          pendingThreadIds: donePending,
          mutationNotice: alsoResolve ? '已回复并解决评审' : '已回复评审',
          clearMutationError: true,
        ),
      );
      return true;
    } catch (e) {
      if (isClosed) return false;
      final errMsg = formatHubError(
        e,
        fallbackPrefix: confirmedComment != null ? '已回复但解决评审失败' : '回复评审失败',
      );
      final latestEntry = state.entryById(active.id);
      final latestView = latestEntry?.reviewThreads ?? snapshot;
      final rolledBackThreads = [
        for (final t in latestView.threads)
          if (t.id == threadId)
            confirmedComment != null
                ? t.copyWith(
                    isResolved: targetThread.isResolved,
                    resolvedBy: targetThread.resolvedBy,
                    clearResolvedBy: targetThread.resolvedBy == null,
                    comments: [
                      for (final c in t.comments)
                        if (c.id != optimisticComment.id &&
                            c.id != confirmedComment.id)
                          c,
                      confirmedComment,
                    ],
                  )
                : t.copyWith(
                    isResolved: targetThread.isResolved,
                    resolvedBy: targetThread.resolvedBy,
                    clearResolvedBy: targetThread.resolvedBy == null,
                    comments: [
                      for (final c in t.comments)
                        if (c.id != optimisticComment.id) c,
                    ],
                  )
          else
            t,
      ];
      _updateEntry(
        active.id,
        (e) => e.copyWith(
          reviewThreads: _withUpdatedThreads(latestView, rolledBackThreads),
        ),
      );
      final donePending = Set<String>.from(state.pendingThreadIds)
        ..remove(threadId);
      final updatedErrors = Map<String, String>.from(state.threadErrors)
        ..[threadId] = errMsg;
      emit(
        state.copyWith(
          pendingThreadIds: donePending,
          threadErrors: updatedErrors,
          mutationError: errMsg,
          clearMutationNotice: true,
        ),
      );
      return false;
    }
  }

  Future<bool> toggleReviewThreadResolved({
    required String threadId,
    required bool resolved,
  }) async {
    final fs = _fs;
    final active = state.activeEntry;
    final root = _effectiveRepoPath;
    final currentView = active?.reviewThreads;
    if (fs == null ||
        active == null ||
        root == null ||
        root.isEmpty ||
        currentView == null ||
        state.pendingThreadIds.contains(threadId)) {
      return false;
    }

    final threadIdx = currentView.threads.indexWhere((t) => t.id == threadId);
    if (threadIdx < 0) return false;

    final snapshot = currentView;
    final targetThread = currentView.threads[threadIdx];
    final optimisticThreads = List<PrReviewThreadView>.of(currentView.threads);
    optimisticThreads[threadIdx] = targetThread.copyWith(
      isResolved: resolved,
      clearResolvedBy: !resolved,
    );
    final nextPending = {...state.pendingThreadIds, threadId};
    final nextErrors = Map<String, String>.from(state.threadErrors)
      ..remove(threadId);

    _updateEntry(
      active.id,
      (e) => e.copyWith(
        reviewThreads: _withUpdatedThreads(currentView, optimisticThreads),
      ),
    );
    emit(
      state.copyWith(
        pendingThreadIds: nextPending,
        threadErrors: nextErrors,
        clearMutationError: true,
        clearMutationNotice: true,
      ),
    );

    try {
      final res = await fs.prReviewResolve(
        path: root,
        threadId: threadId,
        resolved: resolved,
      );
      if (isClosed) return false;
      final latestEntry = state.entryById(active.id);
      final latestView = latestEntry?.reviewThreads ?? snapshot;
      final confirmedThreads = [
        for (final t in latestView.threads)
          if (t.id == threadId)
            t.copyWith(
              isResolved: res.isResolved,
              clearResolvedBy: !res.isResolved,
            )
          else
            t,
      ];
      _updateEntry(
        active.id,
        (e) => e.copyWith(
          reviewThreads: _withUpdatedThreads(latestView, confirmedThreads),
        ),
      );
      final donePending = Set<String>.from(state.pendingThreadIds)
        ..remove(threadId);
      emit(
        state.copyWith(
          pendingThreadIds: donePending,
          mutationNotice: res.isResolved ? '已解决评审' : '已重新打开评审',
          clearMutationError: true,
        ),
      );
      return true;
    } catch (e) {
      if (isClosed) return false;
      final errMsg = formatHubError(
        e,
        fallbackPrefix: resolved ? '解决评审失败' : '重新打开评审失败',
      );
      final latestEntry = state.entryById(active.id);
      final latestView = latestEntry?.reviewThreads ?? snapshot;
      final rolledBackThreads = [
        for (final t in latestView.threads)
          if (t.id == threadId)
            t.copyWith(
              isResolved: targetThread.isResolved,
              resolvedBy: targetThread.resolvedBy,
              clearResolvedBy: targetThread.resolvedBy == null,
            )
          else
            t,
      ];
      _updateEntry(
        active.id,
        (e) => e.copyWith(
          reviewThreads: _withUpdatedThreads(latestView, rolledBackThreads),
        ),
      );
      final donePending = Set<String>.from(state.pendingThreadIds)
        ..remove(threadId);
      final updatedErrors = Map<String, String>.from(state.threadErrors)
        ..[threadId] = errMsg;
      emit(
        state.copyWith(
          pendingThreadIds: donePending,
          threadErrors: updatedErrors,
          mutationError: errMsg,
          clearMutationNotice: true,
        ),
      );
      return false;
    }
  }

  String _autoFixPrKey(String repoPath, int? prNumber) =>
      '${repoPath.trim()}#${prNumber ?? 0}';

  String _commentWatermark(PrReviewCommentView comment) {
    final ts = (comment.updatedAt?.trim().isNotEmpty == true)
        ? comment.updatedAt!.trim()
        : comment.createdAt.trim();
    return '${comment.id}:$ts';
  }

  bool _isTrustedAutoFixComment(PrReviewCommentView comment) {
    if (comment.isBot) return false;
    final assoc = comment.authorAssociation?.trim().toUpperCase();
    if (assoc == null || assoc.isEmpty) return false;
    return kTrustedAutoFixAuthorAssociations.contains(assoc);
  }

  Future<AutoFixDispatchRecord> _loadAutoFixRecord(String prKey) async {
    if (!_hydratedAutoFixPrKeys.contains(prKey)) {
      final loaded = await _autoFixStore.load(prKey);
      _hydratedAutoFixPrKeys.add(prKey);
      final existing = _autoFixRecordsByPr[prKey];
      if (existing == null) {
        _autoFixRecordsByPr[prKey] = loaded;
      } else {
        final mergedWatermarks = <String, String>{
          ...loaded.threadWatermarks,
          ...existing.threadWatermarks,
        };
        final mergedCount = existing.dispatchCount > loaded.dispatchCount
            ? existing.dispatchCount
            : loaded.dispatchCount;
        final mergedLast =
            existing.lastDispatchAt != null && loaded.lastDispatchAt != null
            ? (existing.lastDispatchAt!.isAfter(loaded.lastDispatchAt!)
                  ? existing.lastDispatchAt
                  : loaded.lastDispatchAt)
            : (existing.lastDispatchAt ?? loaded.lastDispatchAt);
        _autoFixRecordsByPr[prKey] = AutoFixDispatchRecord(
          threadWatermarks: mergedWatermarks,
          dispatchCount: mergedCount,
          lastDispatchAt: mergedLast,
        );
      }
    }
    return _autoFixRecordsByPr[prKey] ?? const AutoFixDispatchRecord();
  }

  void setAutoFixEnabled(bool enabled) {
    if (_isClosingOrClosed) return;
    final active = state.activeEntry;
    if (active == null) return;
    final pr = active.prStatus?.pr;
    final prNumber = pr?.number;
    if (enabled &&
        (!sessionPort.currentSession.isAdmin ||
            pr == null ||
            !pr.isOpen ||
            prNumber == null ||
            active.isCrossBranchReadOnly)) {
      return;
    }
    if (!enabled) {
      _autoFixPollQueued = false;
    }
    _updateEntry(
      active.id,
      (e) => e.copyWith(
        autoFixEnabled: enabled,
        autoFixPrNumber: enabled ? prNumber : null,
        clearAutoFixPrNumber: !enabled,
      ),
    );
    _syncAutoFixTimer();
    if (enabled) {
      final updated = state.entryById(active.id);
      final currentThreads = updated?.reviewThreads;
      if (updated != null && currentThreads != null) {
        unawaited(_dispatchAutoFixForNewThreads(updated, currentThreads));
      }
    }
  }

  Future<void> pollAutoFixNow() async {
    if (!_canAutoFixPollActiveEntry()) return;
    if (_autoFixPollInFlight) {
      _autoFixPollQueued = true;
      return;
    }
    _stopAutoFixTimer();
    _autoFixPollInFlight = true;
    try {
      while (!_isClosingOrClosed) {
        _autoFixPollQueued = false;
        if (!_canAutoFixPollActiveEntry()) break;
        final active = state.activeEntry!;
        final existingPr = active.prStatus?.pr;
        if (existingPr != null && !existingPr.isOpen) {
          _updateEntry(
            active.id,
            (e) =>
                e.copyWith(autoFixEnabled: false, clearAutoFixPrNumber: true),
          );
          _syncAutoFixTimer();
          break;
        }
        try {
          await _loadPrStatus(
            targetId: active.id,
            skipReviewThreadsWhenClosed: true,
          );
        } catch (_) {
          // Keep polling alive even if a single poll fails unexpectedly.
        }
        if (!_autoFixPollQueued) break;
      }
    } finally {
      _autoFixPollInFlight = false;
      if (!_isClosingOrClosed) {
        _syncAutoFixTimer();
      }
    }
  }

  Future<void> _dispatchAutoFixForNewThreads(
    GitDiffTargetEntry entry,
    PrReviewThreadsView view,
  ) async {
    if (_isClosingOrClosed ||
        !entry.autoFixEnabled ||
        entry.isCrossBranchReadOnly ||
        !sessionPort.currentSession.isAdmin) {
      return;
    }
    final prNumber = view.prNumber ?? entry.prStatus?.pr?.number;
    final prKey = _autoFixPrKey(entry.effectiveRepoPath, prNumber);
    final inFlight = _autoFixDispatchInFlight[prKey];
    if (inFlight != null) {
      _autoFixDispatchPending[prKey] = (entry.id, view);
      await inFlight.future;
      return;
    }

    final completer = Completer<void>();
    _autoFixDispatchInFlight[prKey] = completer;
    try {
      var currentEntryId = entry.id;
      var currentView = view;
      while (!_isClosingOrClosed) {
        await _dispatchAutoFixOnce(prKey, currentEntryId, currentView);
        final pending = _autoFixDispatchPending.remove(prKey);
        if (pending == null) break;
        currentEntryId = pending.$1;
        currentView = pending.$2;
      }
    } finally {
      _autoFixDispatchPending.remove(prKey);
      _autoFixDispatchInFlight.remove(prKey);
      if (!completer.isCompleted) {
        completer.complete();
      }
    }
  }

  Future<void> _dispatchAutoFixOnce(
    String prKey,
    String entryId,
    PrReviewThreadsView view,
  ) async {
    if (_isClosingOrClosed || !sessionPort.currentSession.isAdmin) return;
    final initialEntry = state.entryById(entryId);
    if (initialEntry == null ||
        !initialEntry.autoFixEnabled ||
        initialEntry.isCrossBranchReadOnly) {
      return;
    }
    final prNumber = view.prNumber ?? initialEntry.prStatus?.pr?.number;
    final record = await _loadAutoFixRecord(prKey);
    if (_isClosingOrClosed || !sessionPort.currentSession.isAdmin) return;
    final currentEntry = state.entryById(entryId);
    if (currentEntry == null ||
        !currentEntry.autoFixEnabled ||
        currentEntry.isCrossBranchReadOnly) {
      return;
    }

    // Sync already-persisted dispatched thread IDs into state so reopened tabs
    // reflect previously handled threads accurately.
    if (record.threadWatermarks.isNotEmpty) {
      final hydratedIds = <String>{
        ...state.autoFixDispatchedThreadIds,
        for (final t in view.threads)
          if (!t.commentsTruncated &&
              t.comments.isNotEmpty &&
              record.threadWatermarks[t.id] ==
                  _commentWatermark(t.comments.last))
            t.id,
      };
      if (hydratedIds.length != state.autoFixDispatchedThreadIds.length) {
        emit(state.copyWith(autoFixDispatchedThreadIds: hydratedIds));
      }
    }

    final eligible = <PrReviewThreadView>[];
    for (final thread in view.threads) {
      if (!thread.isUnresolvedActive) continue;
      if (thread.commentsTruncated) continue;
      if (thread.comments.isEmpty) continue;
      final latest = thread.comments.last;
      if (!_isTrustedAutoFixComment(latest)) continue;
      final watermark = _commentWatermark(latest);
      if (record.threadWatermarks[thread.id] == watermark) continue;
      eligible.add(thread);
    }
    if (eligible.isEmpty) return;

    // Hard per-PR dispatch cap / circuit breaker.
    if (record.dispatchCount >= autoFixMaxDispatchesPerPr) {
      _updateEntry(
        currentEntry.id,
        (e) => e.copyWith(autoFixEnabled: false, clearAutoFixPrNumber: true),
      );
      _syncAutoFixTimer();
      emit(
        state.copyWith(
          mutationNotice:
              '已达到当前 PR 的 Auto-fix 派发上限 ($autoFixMaxDispatchesPerPr 次)，已自动暂停',
        ),
      );
      return;
    }

    // Cooldown / rate-limit between consecutive dispatches for the same PR.
    final now = _clock().toUtc();
    if (record.lastDispatchAt != null &&
        autoFixCooldown > Duration.zero &&
        now.difference(record.lastDispatchAt!) < autoFixCooldown) {
      return;
    }

    final nextWatermarks = Map<String, String>.from(record.threadWatermarks);
    final nextDispatched = Set<String>.from(state.autoFixDispatchedThreadIds);
    for (final thread in eligible) {
      nextDispatched.add(thread.id);
      nextWatermarks[thread.id] = _commentWatermark(thread.comments.last);
    }
    final nextRecord = AutoFixDispatchRecord(
      threadWatermarks: Map<String, String>.unmodifiable(nextWatermarks),
      dispatchCount: record.dispatchCount + 1,
      lastDispatchAt: now,
    );
    _autoFixRecordsByPr[prKey] = nextRecord;
    await _autoFixStore.save(prKey, nextRecord);
    if (_isClosingOrClosed || !sessionPort.currentSession.isAdmin) return;
    final postSaveEntry = state.entryById(entryId);
    if (postSaveEntry == null ||
        !postSaveEntry.autoFixEnabled ||
        postSaveEntry.isCrossBranchReadOnly) {
      return;
    }

    emit(state.copyWith(autoFixDispatchedThreadIds: nextDispatched));

    final prompt = formatPrReviewBatchPrompt(
      eligible,
      repoPath: postSaveEntry.effectiveRepoPath,
      prNumber: prNumber,
      prUrl: view.prUrl ?? postSaveEntry.prStatus?.pr?.url,
      autoFix: true,
    );
    if (prompt.isNotEmpty) {
      _autoFixDispatcher?.call(
        eligible,
        prompt: prompt,
        prNumber: prNumber,
        repoPath: postSaveEntry.effectiveRepoPath,
      );
    }
  }

  /// Selects [filePath] (resolving relative/absolute paths across loaded
  /// entries) and highlights `[startLine, endLine]` in the diff viewer.
  Future<void> focusFileAndLines({
    required String filePath,
    int? startLine,
    int? endLine,
  }) async {
    final normalized = filePath
        .trim()
        .replaceAll('\\', '/')
        .replaceFirst(RegExp(r'^\./'), '');
    if (normalized.isEmpty) return;

    final reqId = ++_focusRequestId;
    String? matchedTargetId = state.activeEntry?.id;
    String matchedPath = normalized;

    for (final entry in state.entries) {
      final repoRoot = entry.effectiveRepoPath
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'/+$'), '');
      final candidateRel =
          (repoRoot.isNotEmpty && normalized.startsWith('$repoRoot/'))
          ? normalized.substring(repoRoot.length + 1)
          : normalized;
      final files = entry.status?.files ?? const <GitChangedFileView>[];
      for (final f in files) {
        final fp = f.path.replaceAll('\\', '/');
        if (fp == candidateRel ||
            fp == normalized ||
            f.absolutePath.replaceAll('\\', '/') == normalized) {
          matchedTargetId = entry.id;
          matchedPath = f.path;
          break;
        }
      }
      if (matchedPath != normalized || matchedTargetId == entry.id) {
        if (files.any((f) => f.path == matchedPath)) break;
      }
    }

    final effectiveStart = (startLine != null && startLine > 0)
        ? startLine
        : null;
    final effectiveEnd = effectiveStart != null
        ? ((endLine != null && endLine >= effectiveStart)
              ? endLine
              : effectiveStart)
        : null;

    if (matchedTargetId != null) {
      await selectFile(matchedPath, targetId: matchedTargetId);
    }
    if (isClosed || reqId != _focusRequestId) return;
    emit(
      state.copyWith(
        highlightedFilePath: matchedPath,
        highlightedStartLine: effectiveStart,
        highlightedEndLine: effectiveEnd,
        clearHighlightedLines: effectiveStart == null,
      ),
    );
  }

  Future<void> selectFile(String filePath, {String? targetId}) async {
    final effectiveId = targetId ?? state.activeEntry?.id;
    if (effectiveId == null) return;
    final switchingRepo = effectiveId != state.activeEntry?.id;
    if (!switchingRepo &&
        state.selectedFilePath == filePath &&
        state.activeDiff != null) {
      return;
    }
    emit(
      state.copyWith(
        activeTargetId: effectiveId,
        selectedFilePath: filePath,
        clearActiveDiff: true,
        hunks: const [],
        clearSelection: true,
        clearDiffError: true,
      ),
    );
    if (switchingRepo) {
      final nextEntry = state.entryById(effectiveId);
      if (nextEntry != null &&
          !nextEntry.isCrossBranchReadOnly &&
          nextEntry.prStatus == null &&
          !nextEntry.prLoading) {
        unawaited(loadPrStatus(targetId: effectiveId));
      }
    }
    await loadDiff(filePath, targetId: effectiveId);
  }

  Future<void> loadDiff(String filePath, {String? targetId}) async {
    final fs = _fs;
    final entry = targetId != null
        ? state.entryById(targetId)
        : state.activeEntry;
    if (fs == null || entry == null) return;
    final root = entry.effectiveRepoPath;
    if (root.isEmpty) return;

    GitChangedFileView? matchedFile;
    final files = entry.status?.files;
    if (files != null) {
      for (final f in files) {
        if (f.path == filePath) {
          matchedFile = f;
          break;
        }
      }
    }

    final reqId = ++_diffRequestId;
    emit(
      state.copyWith(
        activeTargetId: entry.id,
        selectedFilePath: filePath,
        diffLoading: true,
        clearDiffError: true,
      ),
    );
    try {
      final result = await fs.gitDiff(
        path: root,
        filePath: filePath,
        oldPath: matchedFile?.oldPath,
        scope: entry.scope.wireValue,
        baseRef: entry.scope == GitDiffScope.base
            ? entry.effectiveBaseRef
            : null,
        sourceRef: entry.scope == GitDiffScope.compare
            ? entry.effectiveSourceRef
            : null,
        targetRef: entry.scope == GitDiffScope.compare
            ? entry.effectiveTargetRef
            : null,
        compareMode: entry.scope == GitDiffScope.compare
            ? entry.compareMode.wireValue
            : null,
        commitSha: entry.activeCommitSha,
        planId: state.planId,
        ticketId: state.ticketId,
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

  Future<bool> _runMutation(
    Future<String?> Function(WorkspaceFsRepository fs, String repoPath)
    action, {
    required String Function() fallbackErrorPrefix,
    void Function()? onSuccessBeforeRefresh,
    bool refreshOnError = false,
  }) async {
    final fs = _fs;
    final active = state.activeEntry;
    final root = _effectiveRepoPath;
    if (fs == null ||
        active == null ||
        root == null ||
        root.isEmpty ||
        state.mutationBusy ||
        active.isCrossBranchReadOnly) {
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
        await Future.wait([
          loadStatus(targetId: active.id),
          loadPrStatus(targetId: active.id),
        ]);
      }
    } catch (e) {
      errorMessage = formatHubError(e, fallbackPrefix: fallbackErrorPrefix());
      if (refreshOnError && !isClosed) {
        await Future.wait([
          loadStatus(targetId: active.id),
          loadPrStatus(targetId: active.id),
        ]);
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

  Future<bool> revertFile(String filePath) {
    final activeId = state.activeEntry?.id;
    return _runMutation(
      (fs, root) async {
        final res = await fs.gitRevert(path: root, filePath: filePath);
        return res.summary ?? '已还原 $filePath';
      },
      fallbackErrorPrefix: () => '还原文件失败',
      onSuccessBeforeRefresh: () =>
          pruneCommentsForFile(filePath, targetKey: activeId),
    );
  }

  void _clearWorkingDraftsForRoot(
    String? rootPath, {
    String? effectiveRepoPath,
  }) {
    final roots = <String>{
      if (rootPath != null && rootPath.trim().isNotEmpty) rootPath.trim(),
      if (effectiveRepoPath != null && effectiveRepoPath.trim().isNotEmpty)
        effectiveRepoPath.trim(),
    };
    if (roots.isEmpty) return;
    for (final root in roots) {
      _draftBuckets.remove((root, GitDiffScope.working));
    }
    final workingEntryIds = <String>{
      for (final entry in state.entries)
        if (entry.scope == GitDiffScope.working &&
            (roots.contains(entry.target.repoPath.trim()) ||
                roots.contains(entry.effectiveRepoPath.trim())))
          entry.id,
    };
    if (workingEntryIds.isEmpty || state.reviewComments.isEmpty) return;
    final isSingleEntry = state.entries.length == 1;
    final next = state.reviewComments
        .where(
          (c) =>
              !workingEntryIds.contains(c.targetKey) &&
              !(isSingleEntry && c.targetKey.isEmpty),
        )
        .toList();
    if (next.length != state.reviewComments.length) {
      emit(state.copyWith(reviewComments: next));
    }
  }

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
    final committedEntry = state.activeEntry;
    final committedRoot = committedEntry?.target.repoPath.trim();
    final effectiveRoot = committedEntry?.effectiveRepoPath.trim();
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
          _clearWorkingDraftsForRoot(
            committedRoot,
            effectiveRepoPath: effectiveRoot ?? root,
          );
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
    String? ticketId,
  }) => _runMutation((fs, root) async {
    final res = await fs.prMerge(
      path: root,
      prNumber: prNumber,
      method: method,
      deleteBranch: deleteBranch,
      ticketId: ticketId,
    );
    return res.message.isNotEmpty ? res.message : '已合并 PR';
  }, fallbackErrorPrefix: () => '合并 PR 失败');
}
