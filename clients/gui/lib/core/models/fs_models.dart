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

  const GitChangedFileView({
    required this.path,
    required this.absolutePath,
    required this.status,
    this.added = 0,
    this.removed = 0,
    this.binary = false,
    this.oldPath,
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
