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
