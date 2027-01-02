import 'package:equatable/equatable.dart';

/// One subdirectory entry returned by `/api/v1/fs/dirs`.
class DirectoryEntryView extends Equatable {
  final String name;
  final String path;
  final bool isGit;

  const DirectoryEntryView({
    required this.name,
    required this.path,
    this.isGit = false,
  });

  factory DirectoryEntryView.fromJson(Map<String, dynamic> json) {
    return DirectoryEntryView(
      name: json['name'] as String? ?? '',
      path: json['path'] as String? ?? '',
      isGit: json['isGit'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [name, path, isGit];
}

/// Read-only listing of a directory on the Hub host returned by `/api/v1/fs/dirs`.
class DirectoryListingView extends Equatable {
  final String path;
  final String home;
  final String? parent;
  final bool isGit;
  final List<DirectoryEntryView> entries;
  final bool truncated;

  const DirectoryListingView({
    required this.path,
    required this.home,
    this.parent,
    this.isGit = false,
    this.entries = const [],
    this.truncated = false,
  });

  factory DirectoryListingView.fromJson(Map<String, dynamic> json) {
    final rawEntries = json['entries'] as List<dynamic>? ?? const [];
    final rawParent = json['parent'] as String?;
    return DirectoryListingView(
      path: json['path'] as String? ?? '',
      home: json['home'] as String? ?? '',
      parent: rawParent == null || rawParent.isEmpty ? null : rawParent,
      isGit: json['isGit'] as bool? ?? false,
      entries: rawEntries
          .whereType<Map<String, dynamic>>()
          .map(DirectoryEntryView.fromJson)
          .toList(),
      truncated: json['truncated'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [path, home, parent, isGit, entries, truncated];
}

/// One directory or file entry returned by `/api/v1/fs/entries`.
class FsEntryView extends Equatable {
  final String name;
  final String path;
  final String kind;
  final bool isGit;
  final int? sizeBytes;

  const FsEntryView({
    required this.name,
    required this.path,
    required this.kind,
    this.isGit = false,
    this.sizeBytes,
  });

  bool get isDir => kind == 'dir';
  bool get isFile => kind == 'file';

  factory FsEntryView.fromJson(Map<String, dynamic> json) {
    return FsEntryView(
      name: json['name'] as String? ?? '',
      path: json['path'] as String? ?? '',
      kind: json['kind'] as String? ?? 'file',
      isGit: json['isGit'] as bool? ?? false,
      sizeBytes: (json['sizeBytes'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [name, path, kind, isGit, sizeBytes];
}

/// Mixed directory/file listing returned by `/api/v1/fs/entries`.
class FsListingView extends Equatable {
  final String path;
  final String home;
  final String? parent;
  final bool isGit;
  final List<FsEntryView> entries;
  final bool truncated;

  const FsListingView({
    required this.path,
    required this.home,
    this.parent,
    this.isGit = false,
    this.entries = const [],
    this.truncated = false,
  });

  factory FsListingView.fromJson(Map<String, dynamic> json) {
    final rawEntries = json['entries'] as List<dynamic>? ?? const [];
    final rawParent = json['parent'] as String?;
    return FsListingView(
      path: json['path'] as String? ?? '',
      home: json['home'] as String? ?? '',
      parent: rawParent == null || rawParent.isEmpty ? null : rawParent,
      isGit: json['isGit'] as bool? ?? false,
      entries: rawEntries
          .whereType<Map<String, dynamic>>()
          .map(FsEntryView.fromJson)
          .toList(),
      truncated: json['truncated'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [path, home, parent, isGit, entries, truncated];
}

/// One searchable workspace file returned by `/api/v1/fs/search`.
class FileSearchMatchView extends Equatable {
  final String name;
  final String relativePath;
  final String path;
  final String? project;
  final int? sizeBytes;

  const FileSearchMatchView({
    required this.name,
    required this.relativePath,
    required this.path,
    this.project,
    this.sizeBytes,
  });

  factory FileSearchMatchView.fromJson(Map<String, dynamic> json) {
    final rawProject = (json['project'] as String?)?.trim();
    return FileSearchMatchView(
      name: json['name'] as String? ?? '',
      relativePath: json['relativePath'] as String? ?? '',
      path: json['path'] as String? ?? '',
      project: rawProject == null || rawProject.isEmpty ? null : rawProject,
      sizeBytes: (json['sizeBytes'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [name, relativePath, path, project, sizeBytes];
}

/// Read-only file preview returned by `/api/v1/fs/read`.
class FsFilePreviewView extends Equatable {
  final String path;
  final String name;
  final int sizeBytes;
  final int mtimeMs;
  final String kind;
  final String? encoding;
  final String? mime;
  final String? content;
  final bool truncated;

  const FsFilePreviewView({
    required this.path,
    required this.name,
    this.sizeBytes = 0,
    this.mtimeMs = 0,
    this.kind = 'text',
    this.encoding,
    this.mime,
    this.content,
    this.truncated = false,
  });

  bool get isText => kind == 'text';
  bool get isImage => kind == 'image';
  bool get isBinary => kind == 'binary';

  bool get isMarkdown {
    final lower = name.toLowerCase();
    return isText && (lower.endsWith('.md') || lower.endsWith('.markdown'));
  }

  factory FsFilePreviewView.fromJson(Map<String, dynamic> json) {
    return FsFilePreviewView(
      path: json['path'] as String? ?? '',
      name: json['name'] as String? ?? '',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      mtimeMs: (json['mtimeMs'] as num?)?.toInt() ?? 0,
      kind: json['kind'] as String? ?? 'text',
      encoding: json['encoding'] as String?,
      mime: json['mime'] as String?,
      content: json['content'] as String?,
      truncated: json['truncated'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    path,
    name,
    sizeBytes,
    mtimeMs,
    kind,
    encoding,
    mime,
    content,
    truncated,
  ];
}

/// Result returned by `/api/v1/fs/write`.
class FsFileWriteResultView extends Equatable {
  final String path;
  final String name;
  final int sizeBytes;
  final int mtimeMs;

  const FsFileWriteResultView({
    required this.path,
    required this.name,
    required this.sizeBytes,
    required this.mtimeMs,
  });

  factory FsFileWriteResultView.fromJson(Map<String, dynamic> json) {
    return FsFileWriteResultView(
      path: json['path'] as String? ?? '',
      name: json['name'] as String? ?? '',
      sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
      mtimeMs: (json['mtimeMs'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [path, name, sizeBytes, mtimeMs];
}

/// One changed file entry returned by `/api/v1/fs/git-status`.
class GitChangedFileView extends Equatable {
  final String path;
  final String absolutePath;
  final String status;
  final int added;
  final int removed;
  final bool binary;
  final String? oldPath;
  final bool staged;
  final bool unstaged;

  const GitChangedFileView({
    required this.path,
    required this.absolutePath,
    required this.status,
    this.added = 0,
    this.removed = 0,
    this.binary = false,
    this.oldPath,
    this.staged = false,
    this.unstaged = false,
  });

  String get fileName {
    final idx = path.lastIndexOf('/');
    return idx >= 0 ? path.substring(idx + 1) : path;
  }

  String? get directoryPath {
    final idx = path.lastIndexOf('/');
    return idx > 0 ? path.substring(0, idx) : null;
  }

  factory GitChangedFileView.fromJson(Map<String, dynamic> json) {
    final rawOld = (json['oldPath'] as String?)?.trim();
    return GitChangedFileView(
      path: json['path'] as String? ?? '',
      absolutePath: json['absolutePath'] as String? ?? '',
      status: json['status'] as String? ?? 'M',
      added: (json['added'] as num?)?.toInt() ?? 0,
      removed: (json['removed'] as num?)?.toInt() ?? 0,
      binary: json['binary'] as bool? ?? false,
      oldPath: rawOld == null || rawOld.isEmpty ? null : rawOld,
      staged: json['staged'] as bool? ?? false,
      unstaged: json['unstaged'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    path,
    absolutePath,
    status,
    added,
    removed,
    binary,
    oldPath,
    staged,
    unstaged,
  ];
}

/// Structured single-repo Git diff specification shared by Plans, Reports,
/// `ui.action open_diff`, and multi-repo Right Dock Git Diff tabs.
class GitDiffTarget extends Equatable {
  final String? key;
  final String? label;
  final String repoPath;
  final String scope; // 'working' | 'base' | 'compare'
  final String? sourceRef;
  final String? targetRef;
  final String? compareMode; // 'three-dot' | 'two-dot'
  final String? commitSha;
  final String? prUrl;
  final String? note;

  const GitDiffTarget({
    this.key,
    this.label,
    required this.repoPath,
    this.scope = 'working',
    this.sourceRef,
    this.targetRef,
    this.compareMode,
    this.commitSha,
    this.prUrl,
    this.note,
  });

  bool get isCompare => scope == 'compare';

  String get displayName {
    final l = label?.trim();
    if (l != null && l.isNotEmpty) return l;
    final trimmed = repoPath.trim().replaceAll(RegExp(r'/+$'), '');
    final idx = trimmed.lastIndexOf('/');
    if (idx >= 0 && idx < trimmed.length - 1) {
      return trimmed.substring(idx + 1);
    }
    return trimmed.isEmpty ? 'Git Diff' : trimmed;
  }

  String? get branchSpecLabel {
    if (scope == 'compare') {
      final target = targetRef?.trim();
      final source = sourceRef?.trim() ?? 'HEAD';
      if (target != null && target.isNotEmpty) {
        return '$target ← $source';
      }
      return source;
    }
    if (scope == 'base') {
      final target = targetRef?.trim();
      return (target != null && target.isNotEmpty) ? '基线: $target' : '对比基线分支';
    }
    return null;
  }

  String get dedupeKey {
    final repo = repoPath.trim().replaceAll(RegExp(r'/+$'), '');
    final src = sourceRef?.trim() ?? '';
    final dst = targetRef?.trim() ?? '';
    final mode = scope == 'compare'
        ? (compareMode == 'two-dot' ? 'two-dot' : 'three-dot')
        : '';
    final commit = commitSha?.trim() ?? '';
    return commit.isNotEmpty
        ? '$repo\x00$scope\x00$src\x00$dst\x00$mode\x00$commit'
        : '$repo\x00$scope\x00$src\x00$dst\x00$mode';
  }

  GitDiffTarget copyWith({
    String? key,
    bool clearKey = false,
    String? label,
    bool clearLabel = false,
    String? repoPath,
    String? scope,
    String? sourceRef,
    bool clearSourceRef = false,
    String? targetRef,
    bool clearTargetRef = false,
    String? compareMode,
    bool clearCompareMode = false,
    String? commitSha,
    bool clearCommitSha = false,
    String? prUrl,
    bool clearPrUrl = false,
    String? note,
    bool clearNote = false,
  }) {
    return GitDiffTarget(
      key: clearKey ? null : (key ?? this.key),
      label: clearLabel ? null : (label ?? this.label),
      repoPath: repoPath ?? this.repoPath,
      scope: scope ?? this.scope,
      sourceRef: clearSourceRef ? null : (sourceRef ?? this.sourceRef),
      targetRef: clearTargetRef ? null : (targetRef ?? this.targetRef),
      compareMode: clearCompareMode ? null : (compareMode ?? this.compareMode),
      commitSha: clearCommitSha ? null : (commitSha ?? this.commitSha),
      prUrl: clearPrUrl ? null : (prUrl ?? this.prUrl),
      note: clearNote ? null : (note ?? this.note),
    );
  }

  factory GitDiffTarget.fromJson(Map<String, dynamic> json) {
    String? trimOrNull(Object? v) {
      final s = v is String ? v.trim() : null;
      return (s == null || s.isEmpty) ? null : s;
    }

    final src = trimOrNull(json['sourceRef']);
    final dst = trimOrNull(json['targetRef']) ?? trimOrNull(json['baseRef']);
    final rawScope = trimOrNull(json['scope']);
    final scope =
        rawScope == 'working' || rawScope == 'base' || rawScope == 'compare'
        ? rawScope!
        : (src != null || dst != null ? 'compare' : 'working');
    final rawMode = trimOrNull(json['compareMode']);
    final compareMode = scope == 'compare'
        ? (rawMode == 'two-dot' ? 'two-dot' : 'three-dot')
        : null;
    return GitDiffTarget(
      key: trimOrNull(json['key']),
      label: trimOrNull(json['label']),
      repoPath:
          trimOrNull(json['repoPath']) ??
          trimOrNull(json['rootPath']) ??
          trimOrNull(json['path']) ??
          '',
      scope: scope,
      sourceRef: src,
      targetRef: dst,
      compareMode: compareMode,
      commitSha: trimOrNull(json['commitSha']),
      prUrl: trimOrNull(json['prUrl']),
      note: trimOrNull(json['note']),
    );
  }

  Map<String, dynamic> toJson() => {
    if (key != null && key!.trim().isNotEmpty) 'key': key!.trim(),
    if (label != null && label!.trim().isNotEmpty) 'label': label!.trim(),
    'repoPath': repoPath.trim(),
    'scope': scope,
    if (sourceRef != null && sourceRef!.trim().isNotEmpty)
      'sourceRef': sourceRef!.trim(),
    if (targetRef != null && targetRef!.trim().isNotEmpty)
      'targetRef': targetRef!.trim(),
    if (scope == 'compare') 'compareMode': compareMode ?? 'three-dot',
    if (commitSha != null && commitSha!.trim().isNotEmpty)
      'commitSha': commitSha!.trim(),
    if (prUrl != null && prUrl!.trim().isNotEmpty) 'prUrl': prUrl!.trim(),
    if (note != null && note!.trim().isNotEmpty) 'note': note!.trim(),
  };

  @override
  List<Object?> get props => [
    key,
    label,
    repoPath,
    scope,
    sourceRef,
    targetRef,
    compareMode,
    commitSha,
    prUrl,
    note,
  ];
}

/// One commit summary entry returned by `/api/v1/fs/git-commits`.
class GitCommitInfoView extends Equatable {
  final String sha;
  final String shortSha;
  final String subject;
  final String authorName;
  final int committedAt;
  final int parentCount;

  const GitCommitInfoView({
    required this.sha,
    required this.shortSha,
    required this.subject,
    this.authorName = '',
    this.committedAt = 0,
    this.parentCount = 1,
  });

  bool get isRootCommit => parentCount == 0;
  bool get isMergeCommit => parentCount > 1;

  factory GitCommitInfoView.fromJson(Map<String, dynamic> json) {
    final sha = (json['sha'] as String? ?? '').trim();
    final rawShort = (json['shortSha'] as String? ?? '').trim();
    return GitCommitInfoView(
      sha: sha,
      shortSha: rawShort.isNotEmpty
          ? rawShort
          : (sha.length > 7 ? sha.substring(0, 7) : sha),
      subject: json['subject'] as String? ?? '',
      authorName: json['authorName'] as String? ?? '',
      committedAt: (json['committedAt'] as num?)?.toInt() ?? 0,
      parentCount: (json['parentCount'] as num?)?.toInt() ?? 1,
    );
  }

  @override
  List<Object?> get props => [
    sha,
    shortSha,
    subject,
    authorName,
    committedAt,
    parentCount,
  ];
}

/// Commit list returned by `/api/v1/fs/git-commits`.
class GitCommitsView extends Equatable {
  final bool isGitRepo;
  final String repoRoot;
  final String? baseRef;
  final String? sourceRef;
  final List<GitCommitInfoView> commits;
  final bool truncated;

  const GitCommitsView({
    required this.isGitRepo,
    required this.repoRoot,
    this.baseRef,
    this.sourceRef,
    this.commits = const [],
    this.truncated = false,
  });

  factory GitCommitsView.fromJson(Map<String, dynamic> json) {
    final rawBase = (json['baseRef'] as String?)?.trim();
    final rawSource = (json['sourceRef'] as String?)?.trim();
    final rawCommits = json['commits'] as List<dynamic>? ?? const [];
    return GitCommitsView(
      isGitRepo: json['isGitRepo'] as bool? ?? false,
      repoRoot: json['repoRoot'] as String? ?? '',
      baseRef: rawBase == null || rawBase.isEmpty ? null : rawBase,
      sourceRef: rawSource == null || rawSource.isEmpty ? null : rawSource,
      commits: rawCommits
          .whereType<Map<String, dynamic>>()
          .map(GitCommitInfoView.fromJson)
          .toList(),
      truncated: json['truncated'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    isGitRepo,
    repoRoot,
    baseRef,
    sourceRef,
    commits,
    truncated,
  ];
}

/// Branch list returned by `/api/v1/fs/git-refs`.
class GitRefsView extends Equatable {
  final bool isGitRepo;
  final String repoRoot;
  final String? currentBranch;
  final String? defaultBaseRef;
  final List<String> localBranches;
  final List<String> remoteBranches;
  final bool truncated;

  const GitRefsView({
    required this.isGitRepo,
    required this.repoRoot,
    this.currentBranch,
    this.defaultBaseRef,
    this.localBranches = const [],
    this.remoteBranches = const [],
    this.truncated = false,
  });

  factory GitRefsView.fromJson(Map<String, dynamic> json) {
    final rawCur = (json['currentBranch'] as String?)?.trim();
    final rawBase = (json['defaultBaseRef'] as String?)?.trim();
    List<String> strList(Object? raw) => raw is List
        ? raw
              .map((e) => e.toString().trim())
              .where((s) => s.isNotEmpty)
              .toList()
        : const [];
    return GitRefsView(
      isGitRepo: json['isGitRepo'] as bool? ?? false,
      repoRoot: json['repoRoot'] as String? ?? '',
      currentBranch: rawCur == null || rawCur.isEmpty ? null : rawCur,
      defaultBaseRef: rawBase == null || rawBase.isEmpty ? null : rawBase,
      localBranches: strList(json['localBranches']),
      remoteBranches: strList(json['remoteBranches']),
      truncated: json['truncated'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    isGitRepo,
    repoRoot,
    currentBranch,
    defaultBaseRef,
    localBranches,
    remoteBranches,
    truncated,
  ];
}

/// Repository status returned by `/api/v1/fs/git-status`.
class GitStatusView extends Equatable {
  final bool isGitRepo;
  final String repoRoot;
  final String? branch;
  final String? checkedOutBranch;
  final String? baseRef;
  final String? sourceRef;
  final String? targetRef;
  final String? mergeBase;
  final String? compareMode;
  final String? commitSha;
  final bool? workingTreeDirty;
  final int? uncommittedCount;
  final String scope;
  final List<GitChangedFileView> files;
  final int totalAdded;
  final int totalRemoved;
  final bool truncated;

  const GitStatusView({
    required this.isGitRepo,
    required this.repoRoot,
    this.branch,
    this.checkedOutBranch,
    this.baseRef,
    this.sourceRef,
    this.targetRef,
    this.mergeBase,
    this.compareMode,
    this.commitSha,
    this.workingTreeDirty,
    this.uncommittedCount,
    this.scope = 'working',
    this.files = const [],
    this.totalAdded = 0,
    this.totalRemoved = 0,
    this.truncated = false,
  });

  bool get isBranchDiffScope => scope == 'compare' || scope == 'base';

  int get effectiveUncommittedCount => scope == 'working'
      ? files.length
      : (uncommittedCount ?? (workingTreeDirty == true ? 1 : 0));

  factory GitStatusView.fromJson(Map<String, dynamic> json) {
    final rawFiles = json['files'] as List<dynamic>? ?? const [];
    final rawBranch = (json['branch'] as String?)?.trim();
    final rawCheckedOut = (json['checkedOutBranch'] as String?)?.trim();
    final rawBase = (json['baseRef'] as String?)?.trim();
    final rawSource = (json['sourceRef'] as String?)?.trim();
    final rawTarget = (json['targetRef'] as String?)?.trim();
    final rawMergeBase = (json['mergeBase'] as String?)?.trim();
    final rawCompareMode = (json['compareMode'] as String?)?.trim();
    final rawCommitSha = (json['commitSha'] as String?)?.trim();
    return GitStatusView(
      isGitRepo: json['isGitRepo'] as bool? ?? false,
      repoRoot: json['repoRoot'] as String? ?? '',
      branch: rawBranch == null || rawBranch.isEmpty ? null : rawBranch,
      checkedOutBranch: rawCheckedOut == null || rawCheckedOut.isEmpty
          ? (rawBranch == null || rawBranch.isEmpty ? null : rawBranch)
          : rawCheckedOut,
      baseRef: rawBase == null || rawBase.isEmpty ? null : rawBase,
      sourceRef: rawSource == null || rawSource.isEmpty ? null : rawSource,
      targetRef: rawTarget == null || rawTarget.isEmpty ? null : rawTarget,
      mergeBase: rawMergeBase == null || rawMergeBase.isEmpty
          ? null
          : rawMergeBase,
      compareMode: rawCompareMode == null || rawCompareMode.isEmpty
          ? null
          : rawCompareMode,
      commitSha: rawCommitSha == null || rawCommitSha.isEmpty
          ? null
          : rawCommitSha,
      workingTreeDirty: json['workingTreeDirty'] as bool?,
      uncommittedCount: (json['uncommittedCount'] as num?)?.toInt(),
      scope: json['scope'] as String? ?? 'working',
      files: rawFiles
          .whereType<Map<String, dynamic>>()
          .map(GitChangedFileView.fromJson)
          .toList(),
      totalAdded: (json['totalAdded'] as num?)?.toInt() ?? 0,
      totalRemoved: (json['totalRemoved'] as num?)?.toInt() ?? 0,
      truncated: json['truncated'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    isGitRepo,
    repoRoot,
    branch,
    checkedOutBranch,
    baseRef,
    sourceRef,
    targetRef,
    mergeBase,
    compareMode,
    commitSha,
    workingTreeDirty,
    uncommittedCount,
    scope,
    files,
    totalAdded,
    totalRemoved,
    truncated,
  ];
}

/// Single-file unified diff returned by `/api/v1/fs/diff`.
class GitFileDiffView extends Equatable {
  final String repoRoot;
  final String filePath;
  final String absolutePath;
  final String status;
  final String scope;
  final String? baseRef;
  final String? sourceRef;
  final String? targetRef;
  final String? compareMode;
  final String? commitSha;
  final String? oldPath;
  final bool binary;
  final bool truncated;
  final int added;
  final int removed;
  final String diff;

  const GitFileDiffView({
    required this.repoRoot,
    required this.filePath,
    required this.absolutePath,
    this.status = 'M',
    this.scope = 'working',
    this.baseRef,
    this.sourceRef,
    this.targetRef,
    this.compareMode,
    this.commitSha,
    this.oldPath,
    this.binary = false,
    this.truncated = false,
    this.added = 0,
    this.removed = 0,
    this.diff = '',
  });

  factory GitFileDiffView.fromJson(Map<String, dynamic> json) {
    final rawBase = (json['baseRef'] as String?)?.trim();
    final rawSource = (json['sourceRef'] as String?)?.trim();
    final rawTarget = (json['targetRef'] as String?)?.trim();
    final rawCompareMode = (json['compareMode'] as String?)?.trim();
    final rawCommitSha = (json['commitSha'] as String?)?.trim();
    final rawOldPath = (json['oldPath'] as String?)?.trim();
    return GitFileDiffView(
      repoRoot: json['repoRoot'] as String? ?? '',
      filePath: json['filePath'] as String? ?? '',
      absolutePath: json['absolutePath'] as String? ?? '',
      status: json['status'] as String? ?? 'M',
      scope: json['scope'] as String? ?? 'working',
      baseRef: rawBase == null || rawBase.isEmpty ? null : rawBase,
      sourceRef: rawSource == null || rawSource.isEmpty ? null : rawSource,
      targetRef: rawTarget == null || rawTarget.isEmpty ? null : rawTarget,
      compareMode: rawCompareMode == null || rawCompareMode.isEmpty
          ? null
          : rawCompareMode,
      commitSha: rawCommitSha == null || rawCommitSha.isEmpty
          ? null
          : rawCommitSha,
      oldPath: rawOldPath == null || rawOldPath.isEmpty ? null : rawOldPath,
      binary: json['binary'] as bool? ?? false,
      truncated: json['truncated'] as bool? ?? false,
      added: (json['added'] as num?)?.toInt() ?? 0,
      removed: (json['removed'] as num?)?.toInt() ?? 0,
      diff: json['diff'] as String? ?? '',
    );
  }

  @override
  List<Object?> get props => [
    repoRoot,
    filePath,
    absolutePath,
    status,
    scope,
    baseRef,
    sourceRef,
    targetRef,
    compareMode,
    commitSha,
    oldPath,
    binary,
    truncated,
    added,
    removed,
    diff,
  ];
}

/// Result of a guarded git write mutation (`fs/git-stage`, `fs/git-unstage`,
/// `fs/git-revert`, `fs/git-commit`, `fs/git-push`).
class GitMutationResultView extends Equatable {
  final bool ok;
  final String repoRoot;
  final String? branch;
  final String? commitSha;
  final String? summary;

  const GitMutationResultView({
    this.ok = true,
    required this.repoRoot,
    this.branch,
    this.commitSha,
    this.summary,
  });

  factory GitMutationResultView.fromJson(Map<String, dynamic> json) {
    final rawBranch = (json['branch'] as String?)?.trim();
    final rawSha = (json['commitSha'] as String?)?.trim();
    final rawSummary = (json['summary'] as String?)?.trim();
    return GitMutationResultView(
      ok: json['ok'] as bool? ?? true,
      repoRoot: json['repoRoot'] as String? ?? '',
      branch: rawBranch == null || rawBranch.isEmpty ? null : rawBranch,
      commitSha: rawSha == null || rawSha.isEmpty ? null : rawSha,
      summary: rawSummary == null || rawSummary.isEmpty ? null : rawSummary,
    );
  }

  @override
  List<Object?> get props => [ok, repoRoot, branch, commitSha, summary];
}

/// Single CI check item reported by `gh pr view`.
class PrCheckItemView extends Equatable {
  final String name;
  final String status;
  final String conclusion;
  final String? detailsUrl;

  const PrCheckItemView({
    required this.name,
    required this.status,
    required this.conclusion,
    this.detailsUrl,
  });

  bool get isPassing => conclusion == 'pass';
  bool get isFailing => conclusion == 'fail';
  bool get isPending => conclusion == 'pending';

  factory PrCheckItemView.fromJson(Map<String, dynamic> json) {
    final rawUrl = (json['detailsUrl'] as String?)?.trim();
    return PrCheckItemView(
      name: json['name'] as String? ?? '',
      status: json['status'] as String? ?? '',
      conclusion: json['conclusion'] as String? ?? 'neutral',
      detailsUrl: rawUrl == null || rawUrl.isEmpty ? null : rawUrl,
    );
  }

  @override
  List<Object?> get props => [name, status, conclusion, detailsUrl];
}

/// Pull request metadata and CI checks returned by `/api/v1/fs/pr-status`.
class PullRequestInfoView extends Equatable {
  final int number;
  final String title;
  final String url;
  final String state;
  final bool isDraft;
  final String headRefName;
  final String baseRefName;
  final String mergeable;
  final String reviewDecision;
  final List<PrCheckItemView> checks;
  final int checksPassed;
  final int checksFailed;
  final int checksPending;
  final int checksTotal;

  const PullRequestInfoView({
    required this.number,
    required this.title,
    required this.url,
    this.state = 'OPEN',
    this.isDraft = false,
    this.headRefName = '',
    this.baseRefName = '',
    this.mergeable = 'UNKNOWN',
    this.reviewDecision = '',
    this.checks = const [],
    this.checksPassed = 0,
    this.checksFailed = 0,
    this.checksPending = 0,
    this.checksTotal = 0,
  });

  bool get isOpen => state.toUpperCase() == 'OPEN';
  bool get isMerged => state.toUpperCase() == 'MERGED';
  bool get hasFailingChecks => checksFailed > 0;
  bool get hasPendingChecks => checksPending > 0;
  bool get allChecksPassing =>
      checksTotal > 0 && checksFailed == 0 && checksPending == 0;
  bool get hasMergeConflicts => mergeable.toUpperCase() == 'CONFLICTING';
  bool get changesRequested =>
      reviewDecision.toUpperCase() == 'CHANGES_REQUESTED';

  factory PullRequestInfoView.fromJson(Map<String, dynamic> json) {
    final rawChecks = json['checks'] as List<dynamic>? ?? const [];
    return PullRequestInfoView(
      number: (json['number'] as num?)?.toInt() ?? 0,
      title: json['title'] as String? ?? '',
      url: json['url'] as String? ?? '',
      state: json['state'] as String? ?? 'OPEN',
      isDraft: json['isDraft'] as bool? ?? false,
      headRefName: json['headRefName'] as String? ?? '',
      baseRefName: json['baseRefName'] as String? ?? '',
      mergeable: json['mergeable'] as String? ?? 'UNKNOWN',
      reviewDecision: json['reviewDecision'] as String? ?? '',
      checks: rawChecks
          .whereType<Map<String, dynamic>>()
          .map(PrCheckItemView.fromJson)
          .toList(),
      checksPassed: (json['checksPassed'] as num?)?.toInt() ?? 0,
      checksFailed: (json['checksFailed'] as num?)?.toInt() ?? 0,
      checksPending: (json['checksPending'] as num?)?.toInt() ?? 0,
      checksTotal: (json['checksTotal'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [
    number,
    title,
    url,
    state,
    isDraft,
    headRefName,
    baseRefName,
    mergeable,
    reviewDecision,
    checks,
    checksPassed,
    checksFailed,
    checksPending,
    checksTotal,
  ];
}

/// Pull request and `gh` CLI availability status returned by `/api/v1/fs/pr-status`.
class PrStatusView extends Equatable {
  final bool isGitRepo;
  final String repoRoot;
  final String? branch;
  final bool ghAvailable;
  final bool ghAuthenticated;
  final String? ghNotice;
  final PullRequestInfoView? pr;

  const PrStatusView({
    required this.isGitRepo,
    required this.repoRoot,
    this.branch,
    this.ghAvailable = true,
    this.ghAuthenticated = true,
    this.ghNotice,
    this.pr,
  });

  bool get ghReady => ghAvailable && ghAuthenticated;

  factory PrStatusView.fromJson(Map<String, dynamic> json) {
    final rawBranch = (json['branch'] as String?)?.trim();
    final rawNotice = (json['ghNotice'] as String?)?.trim();
    final rawPr = json['pr'];
    return PrStatusView(
      isGitRepo: json['isGitRepo'] as bool? ?? false,
      repoRoot: json['repoRoot'] as String? ?? '',
      branch: rawBranch == null || rawBranch.isEmpty ? null : rawBranch,
      ghAvailable: json['ghAvailable'] as bool? ?? false,
      ghAuthenticated: json['ghAuthenticated'] as bool? ?? false,
      ghNotice: rawNotice == null || rawNotice.isEmpty ? null : rawNotice,
      pr: rawPr is Map<String, dynamic>
          ? PullRequestInfoView.fromJson(rawPr)
          : null,
    );
  }

  @override
  List<Object?> get props => [
    isGitRepo,
    repoRoot,
    branch,
    ghAvailable,
    ghAuthenticated,
    ghNotice,
    pr,
  ];
}

/// Result of `/api/v1/fs/pr-create`.
class PrCreateResultView extends Equatable {
  final bool ok;
  final String repoRoot;
  final String url;
  final int? number;
  final PullRequestInfoView? pr;

  const PrCreateResultView({
    this.ok = true,
    required this.repoRoot,
    required this.url,
    this.number,
    this.pr,
  });

  factory PrCreateResultView.fromJson(Map<String, dynamic> json) {
    final rawPr = json['pr'];
    return PrCreateResultView(
      ok: json['ok'] as bool? ?? true,
      repoRoot: json['repoRoot'] as String? ?? '',
      url: json['url'] as String? ?? '',
      number: (json['number'] as num?)?.toInt(),
      pr: rawPr is Map<String, dynamic>
          ? PullRequestInfoView.fromJson(rawPr)
          : null,
    );
  }

  @override
  List<Object?> get props => [ok, repoRoot, url, number, pr];
}

/// Result of `/api/v1/fs/pr-merge`.
class PrMergeResultView extends Equatable {
  final bool ok;
  final String repoRoot;
  final bool merged;
  final String message;

  const PrMergeResultView({
    this.ok = true,
    required this.repoRoot,
    this.merged = true,
    this.message = '',
  });

  factory PrMergeResultView.fromJson(Map<String, dynamic> json) {
    return PrMergeResultView(
      ok: json['ok'] as bool? ?? true,
      repoRoot: json['repoRoot'] as String? ?? '',
      merged: json['merged'] as bool? ?? true,
      message: json['message'] as String? ?? '',
    );
  }

  @override
  List<Object?> get props => [ok, repoRoot, merged, message];
}

/// A single GitHub pull request review comment inside a [PrReviewThreadView].
class PrReviewCommentView extends Equatable {
  final String id;
  final int? databaseId;
  final String author;
  final String? authorAssociation;
  final bool isBot;
  final String body;
  final String? url;
  final String createdAt;
  final String? updatedAt;

  const PrReviewCommentView({
    required this.id,
    this.databaseId,
    required this.author,
    this.authorAssociation,
    this.isBot = false,
    required this.body,
    this.url,
    this.createdAt = '',
    this.updatedAt,
  });

  factory PrReviewCommentView.fromJson(Map<String, dynamic> json) {
    final rawUrl = (json['url'] as String?)?.trim();
    final rawAssoc = (json['authorAssociation'] as String?)?.trim();
    final rawUpdated = (json['updatedAt'] as String?)?.trim();
    return PrReviewCommentView(
      id: (json['id'] as String?)?.trim() ?? '',
      databaseId: (json['databaseId'] as num?)?.toInt(),
      author: (json['author'] as String?)?.trim().isNotEmpty == true
          ? (json['author'] as String).trim()
          : 'ghost',
      authorAssociation: rawAssoc == null || rawAssoc.isEmpty ? null : rawAssoc,
      isBot: json['isBot'] as bool? ?? false,
      body: json['body'] as String? ?? '',
      url: rawUrl == null || rawUrl.isEmpty ? null : rawUrl,
      createdAt: (json['createdAt'] as String?)?.trim() ?? '',
      updatedAt: rawUpdated == null || rawUpdated.isEmpty ? null : rawUpdated,
    );
  }

  @override
  List<Object?> get props => [
    id,
    databaseId,
    author,
    authorAssociation,
    isBot,
    body,
    url,
    createdAt,
    updatedAt,
  ];
}

/// A GitHub pull request review thread returned by `/api/v1/fs/pr-review-threads`.
class PrReviewThreadView extends Equatable {
  final String id;
  final String path;
  final int? line;
  final int? originalLine;

  /// `'LEFT'` for removed/base side, `'RIGHT'` for added/head side.
  final String diffSide;
  final bool isResolved;
  final bool isOutdated;
  final String? resolvedBy;
  final bool commentsTruncated;
  final List<PrReviewCommentView> comments;

  const PrReviewThreadView({
    required this.id,
    required this.path,
    this.line,
    this.originalLine,
    this.diffSide = 'RIGHT',
    this.isResolved = false,
    this.isOutdated = false,
    this.resolvedBy,
    this.commentsTruncated = false,
    this.comments = const [],
  });

  int? get effectiveLine => line ?? originalLine;
  String get side => diffSide.toUpperCase() == 'LEFT' ? 'old' : 'new';
  bool get isUnresolvedActive => !isResolved && !isOutdated;
  PrReviewCommentView? get rootComment =>
      comments.isNotEmpty ? comments.first : null;
  PrReviewCommentView? get latestComment =>
      comments.isNotEmpty ? comments.last : null;

  PrReviewThreadView copyWith({
    bool? isResolved,
    bool? isOutdated,
    String? resolvedBy,
    bool clearResolvedBy = false,
    bool? commentsTruncated,
    List<PrReviewCommentView>? comments,
  }) {
    return PrReviewThreadView(
      id: id,
      path: path,
      line: line,
      originalLine: originalLine,
      diffSide: diffSide,
      isResolved: isResolved ?? this.isResolved,
      isOutdated: isOutdated ?? this.isOutdated,
      resolvedBy: clearResolvedBy ? null : (resolvedBy ?? this.resolvedBy),
      commentsTruncated: commentsTruncated ?? this.commentsTruncated,
      comments: comments ?? this.comments,
    );
  }

  factory PrReviewThreadView.fromJson(Map<String, dynamic> json) {
    final rawComments = json['comments'] as List<dynamic>? ?? const [];
    final rawResolvedBy = (json['resolvedBy'] as String?)?.trim();
    final rawSide = (json['diffSide'] as String?)?.trim().toUpperCase();
    return PrReviewThreadView(
      id: (json['id'] as String?)?.trim() ?? '',
      path: (json['path'] as String?)?.trim() ?? '',
      line: (json['line'] as num?)?.toInt(),
      originalLine: (json['originalLine'] as num?)?.toInt(),
      diffSide: rawSide == 'LEFT' ? 'LEFT' : 'RIGHT',
      isResolved: json['isResolved'] as bool? ?? false,
      isOutdated: json['isOutdated'] as bool? ?? false,
      resolvedBy: rawResolvedBy == null || rawResolvedBy.isEmpty
          ? null
          : rawResolvedBy,
      commentsTruncated: json['commentsTruncated'] as bool? ?? false,
      comments: rawComments
          .whereType<Map<String, dynamic>>()
          .map(PrReviewCommentView.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
    id,
    path,
    line,
    originalLine,
    diffSide,
    isResolved,
    isOutdated,
    resolvedBy,
    commentsTruncated,
    comments,
  ];
}

/// Pull request review threads listing returned by `/api/v1/fs/pr-review-threads`.
class PrReviewThreadsView extends Equatable {
  final bool isGitRepo;
  final String repoRoot;
  final String? branch;
  final bool ghAvailable;
  final bool ghAuthenticated;
  final String? ghNotice;
  final int? prNumber;
  final String? prUrl;
  final bool truncated;
  final List<PrReviewThreadView> threads;
  final int unresolvedCount;
  final int outdatedCount;
  final int resolvedCount;

  const PrReviewThreadsView({
    required this.isGitRepo,
    required this.repoRoot,
    this.branch,
    this.ghAvailable = true,
    this.ghAuthenticated = true,
    this.ghNotice,
    this.prNumber,
    this.prUrl,
    this.truncated = false,
    this.threads = const [],
    this.unresolvedCount = 0,
    this.outdatedCount = 0,
    this.resolvedCount = 0,
  });

  factory PrReviewThreadsView.fromJson(Map<String, dynamic> json) {
    final rawBranch = (json['branch'] as String?)?.trim();
    final rawNotice = (json['ghNotice'] as String?)?.trim();
    final rawPrUrl = (json['prUrl'] as String?)?.trim();
    final rawThreads = json['threads'] as List<dynamic>? ?? const [];
    final threads = rawThreads
        .whereType<Map<String, dynamic>>()
        .map(PrReviewThreadView.fromJson)
        .toList();
    return PrReviewThreadsView(
      isGitRepo: json['isGitRepo'] as bool? ?? false,
      repoRoot: json['repoRoot'] as String? ?? '',
      branch: rawBranch == null || rawBranch.isEmpty ? null : rawBranch,
      ghAvailable: json['ghAvailable'] as bool? ?? false,
      ghAuthenticated: json['ghAuthenticated'] as bool? ?? false,
      ghNotice: rawNotice == null || rawNotice.isEmpty ? null : rawNotice,
      prNumber: (json['prNumber'] as num?)?.toInt(),
      prUrl: rawPrUrl == null || rawPrUrl.isEmpty ? null : rawPrUrl,
      truncated: json['truncated'] as bool? ?? false,
      threads: threads,
      unresolvedCount:
          (json['unresolvedCount'] as num?)?.toInt() ??
          threads.where((t) => t.isUnresolvedActive).length,
      outdatedCount:
          (json['outdatedCount'] as num?)?.toInt() ??
          threads.where((t) => !t.isResolved && t.isOutdated).length,
      resolvedCount:
          (json['resolvedCount'] as num?)?.toInt() ??
          threads.where((t) => t.isResolved).length,
    );
  }

  @override
  List<Object?> get props => [
    isGitRepo,
    repoRoot,
    branch,
    ghAvailable,
    ghAuthenticated,
    ghNotice,
    prNumber,
    prUrl,
    truncated,
    threads,
    unresolvedCount,
    outdatedCount,
    resolvedCount,
  ];
}

/// Result of `/api/v1/fs/pr-review-reply`.
class PrReviewReplyResultView extends Equatable {
  final bool ok;
  final String repoRoot;
  final String threadId;
  final PrReviewCommentView comment;

  const PrReviewReplyResultView({
    this.ok = true,
    required this.repoRoot,
    required this.threadId,
    required this.comment,
  });

  factory PrReviewReplyResultView.fromJson(Map<String, dynamic> json) {
    final rawComment = json['comment'] as Map<String, dynamic>? ?? const {};
    return PrReviewReplyResultView(
      ok: json['ok'] as bool? ?? true,
      repoRoot: json['repoRoot'] as String? ?? '',
      threadId: json['threadId'] as String? ?? '',
      comment: PrReviewCommentView.fromJson(rawComment),
    );
  }

  @override
  List<Object?> get props => [ok, repoRoot, threadId, comment];
}

/// Result of `/api/v1/fs/pr-review-resolve`.
class PrReviewResolveResultView extends Equatable {
  final bool ok;
  final String repoRoot;
  final String threadId;
  final bool isResolved;

  const PrReviewResolveResultView({
    this.ok = true,
    required this.repoRoot,
    required this.threadId,
    required this.isResolved,
  });

  factory PrReviewResolveResultView.fromJson(Map<String, dynamic> json) {
    return PrReviewResolveResultView(
      ok: json['ok'] as bool? ?? true,
      repoRoot: json['repoRoot'] as String? ?? '',
      threadId: json['threadId'] as String? ?? '',
      isResolved: json['isResolved'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [ok, repoRoot, threadId, isResolved];
}

/// One GitHub repository entry returned by `/api/v1/workspace/github-repos`.
class GithubRepoView extends Equatable {
  final String nameWithOwner;
  final String name;
  final String cloneUrl;
  final String? sshUrl;
  final String url;
  final String? defaultBranch;
  final String visibility;
  final String? updatedAt;
  final String? description;

  const GithubRepoView({
    required this.nameWithOwner,
    required this.name,
    required this.cloneUrl,
    this.sshUrl,
    this.url = '',
    this.defaultBranch,
    this.visibility = 'public',
    this.updatedAt,
    this.description,
  });

  bool get isPrivate => visibility.toLowerCase() == 'private';
  bool get isInternal => visibility.toLowerCase() == 'internal';

  /// Clean project slug derived from [name] (or [nameWithOwner] tail).
  String get slug {
    final base = name.trim().isNotEmpty
        ? name.trim()
        : (nameWithOwner.contains('/')
              ? nameWithOwner.substring(nameWithOwner.lastIndexOf('/') + 1)
              : nameWithOwner.trim());
    return base.replaceAll(RegExp(r'[\s@]+'), '-');
  }

  factory GithubRepoView.fromJson(Map<String, dynamic> json) {
    final rawNameWithOwner = (json['nameWithOwner'] as String?)?.trim() ?? '';
    final fallbackName = rawNameWithOwner.contains('/')
        ? rawNameWithOwner.substring(rawNameWithOwner.lastIndexOf('/') + 1)
        : rawNameWithOwner;
    final rawName = (json['name'] as String?)?.trim();
    final rawBranch = (json['defaultBranch'] as String?)?.trim();
    final rawUpdatedAt = (json['updatedAt'] as String?)?.trim();
    final rawDesc = (json['description'] as String?)?.trim();
    final rawUrl = (json['url'] as String?)?.trim() ?? '';
    final rawClone = (json['cloneUrl'] as String?)?.trim() ?? '';
    final rawSsh = (json['sshUrl'] as String?)?.trim();
    final resolvedClone = rawClone.isNotEmpty
        ? rawClone
        : (rawUrl.isNotEmpty
              ? (rawUrl.endsWith('.git') ? rawUrl : '$rawUrl.git')
              : '');
    return GithubRepoView(
      nameWithOwner: rawNameWithOwner,
      name: rawName == null || rawName.isEmpty ? fallbackName : rawName,
      cloneUrl: resolvedClone,
      sshUrl: rawSsh == null || rawSsh.isEmpty ? null : rawSsh,
      url: rawUrl,
      defaultBranch: rawBranch == null || rawBranch.isEmpty ? null : rawBranch,
      visibility: (json['visibility'] as String?)?.trim() ?? 'public',
      updatedAt: rawUpdatedAt == null || rawUpdatedAt.isEmpty
          ? null
          : rawUpdatedAt,
      description: rawDesc == null || rawDesc.isEmpty ? null : rawDesc,
    );
  }

  @override
  List<Object?> get props => [
    nameWithOwner,
    name,
    cloneUrl,
    sshUrl,
    url,
    defaultBranch,
    visibility,
    updatedAt,
    description,
  ];
}

/// Authenticated GitHub repository listing and `gh` CLI status returned by
/// `/api/v1/workspace/github-repos`.
class GithubRepoListView extends Equatable {
  final bool ghAvailable;
  final bool ghAuthenticated;
  final String? ghNotice;
  final bool truncated;
  final List<GithubRepoView> repos;

  const GithubRepoListView({
    this.ghAvailable = true,
    this.ghAuthenticated = true,
    this.ghNotice,
    this.truncated = false,
    this.repos = const [],
  });

  bool get ghReady => ghAvailable && ghAuthenticated;

  factory GithubRepoListView.fromJson(Map<String, dynamic> json) {
    final rawNotice = (json['ghNotice'] as String?)?.trim();
    final rawRepos = json['repos'] as List<dynamic>? ?? const [];
    return GithubRepoListView(
      ghAvailable: json['ghAvailable'] as bool? ?? false,
      ghAuthenticated: json['ghAuthenticated'] as bool? ?? false,
      ghNotice: rawNotice == null || rawNotice.isEmpty ? null : rawNotice,
      truncated: json['truncated'] as bool? ?? false,
      repos: rawRepos
          .whereType<Map<String, dynamic>>()
          .map(GithubRepoView.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
    ghAvailable,
    ghAuthenticated,
    ghNotice,
    truncated,
    repos,
  ];
}
