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

/// Repository status returned by `/api/v1/fs/git-status`.
class GitStatusView extends Equatable {
  final bool isGitRepo;
  final String repoRoot;
  final String? branch;
  final String? baseRef;
  final String scope;
  final List<GitChangedFileView> files;
  final int totalAdded;
  final int totalRemoved;
  final bool truncated;

  const GitStatusView({
    required this.isGitRepo,
    required this.repoRoot,
    this.branch,
    this.baseRef,
    this.scope = 'working',
    this.files = const [],
    this.totalAdded = 0,
    this.totalRemoved = 0,
    this.truncated = false,
  });

  factory GitStatusView.fromJson(Map<String, dynamic> json) {
    final rawFiles = json['files'] as List<dynamic>? ?? const [];
    final rawBranch = (json['branch'] as String?)?.trim();
    final rawBase = (json['baseRef'] as String?)?.trim();
    return GitStatusView(
      isGitRepo: json['isGitRepo'] as bool? ?? false,
      repoRoot: json['repoRoot'] as String? ?? '',
      branch: rawBranch == null || rawBranch.isEmpty ? null : rawBranch,
      baseRef: rawBase == null || rawBase.isEmpty ? null : rawBase,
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
    baseRef,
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
    this.binary = false,
    this.truncated = false,
    this.added = 0,
    this.removed = 0,
    this.diff = '',
  });

  factory GitFileDiffView.fromJson(Map<String, dynamic> json) {
    final rawBase = (json['baseRef'] as String?)?.trim();
    return GitFileDiffView(
      repoRoot: json['repoRoot'] as String? ?? '',
      filePath: json['filePath'] as String? ?? '',
      absolutePath: json['absolutePath'] as String? ?? '',
      status: json['status'] as String? ?? 'M',
      scope: json['scope'] as String? ?? 'working',
      baseRef: rawBase == null || rawBase.isEmpty ? null : rawBase,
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

/// One GitHub repository entry returned by `/api/v1/workspace/github-repos`.
class GithubRepoView extends Equatable {
  final String nameWithOwner;
  final String name;
  final String cloneUrl;
  final String url;
  final String? defaultBranch;
  final String visibility;
  final String? updatedAt;
  final String? description;

  const GithubRepoView({
    required this.nameWithOwner,
    required this.name,
    required this.cloneUrl,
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
    final resolvedClone = rawClone.isNotEmpty
        ? rawClone
        : (rawUrl.isNotEmpty
              ? (rawUrl.endsWith('.git') ? rawUrl : '$rawUrl.git')
              : '');
    return GithubRepoView(
      nameWithOwner: rawNameWithOwner,
      name: rawName == null || rawName.isEmpty ? fallbackName : rawName,
      cloneUrl: resolvedClone,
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
  final List<GithubRepoView> repos;

  const GithubRepoListView({
    this.ghAvailable = true,
    this.ghAuthenticated = true,
    this.ghNotice,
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
      repos: rawRepos
          .whereType<Map<String, dynamic>>()
          .map(GithubRepoView.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [ghAvailable, ghAuthenticated, ghNotice, repos];
}
