import 'package:equatable/equatable.dart';

/// A pending line-level inline review comment drafted in the Git Diff tab.
class ReviewCommentDraft extends Equatable {
  final String id;
  final String filePath;
  final int startLine;
  final int endLine;

  /// `'new'` for added/context lines or `'old'` for removed lines.
  final String side;
  final String hunkHeader;
  final String codeSnippet;
  final String body;

  const ReviewCommentDraft({
    required this.id,
    required this.filePath,
    required this.startLine,
    required this.endLine,
    this.side = 'new',
    this.hunkHeader = '',
    this.codeSnippet = '',
    required this.body,
  });

  String get lineLabel =>
      startLine == endLine ? 'Line $startLine' : 'Lines $startLine-$endLine';

  ReviewCommentDraft copyWith({String? body}) {
    return ReviewCommentDraft(
      id: id,
      filePath: filePath,
      startLine: startLine,
      endLine: endLine,
      side: side,
      hunkHeader: hunkHeader,
      codeSnippet: codeSnippet,
      body: body ?? this.body,
    );
  }

  @override
  List<Object?> get props => [
    id,
    filePath,
    startLine,
    endLine,
    side,
    hunkHeader,
    codeSnippet,
    body,
  ];
}

String _fenceForSnippet(String snippet) {
  var maxRun = 0;
  var current = 0;
  for (var i = 0; i < snippet.length; i++) {
    if (snippet.codeUnitAt(i) == 0x60) {
      current++;
      if (current > maxRun) maxRun = current;
    } else {
      current = 0;
    }
  }
  final len = maxRun >= 3 ? maxRun + 1 : 3;
  return '`' * len;
}

/// Formats pending multi-file inline review comments into a single structured
/// feedback message for the active ticket's agent or the chat composer.
String formatReviewBatchMessage(List<ReviewCommentDraft> drafts) {
  if (drafts.isEmpty) return '';
  final byFile = <String, List<ReviewCommentDraft>>{};
  for (final draft in drafts) {
    byFile.putIfAbsent(draft.filePath, () => []).add(draft);
  }

  final fileCount = byFile.length;
  final commentLabel = drafts.length == 1 ? 'comment' : 'comments';
  final fileLabel = fileCount == 1 ? 'file' : 'files';
  final buf = StringBuffer()
    ..writeln(
      'Code review feedback (${drafts.length} $commentLabel across $fileCount $fileLabel):',
    );

  for (final entry in byFile.entries) {
    final sorted = List<ReviewCommentDraft>.from(entry.value)
      ..sort((a, b) => a.startLine.compareTo(b.startLine));
    buf
      ..writeln()
      ..writeln('### `${entry.key}`');
    for (final item in sorted) {
      final sideTag = item.side == 'old' ? ' (removed)' : '';
      buf.writeln('- **${item.lineLabel}$sideTag**: ${item.body.trim()}');
      final trimmedSnippet = item.codeSnippet.trimRight();
      if (trimmedSnippet.trim().isNotEmpty) {
        final fence = _fenceForSnippet(trimmedSnippet);
        buf.writeln('  $fence');
        for (final snippetLine in trimmedSnippet.split('\n')) {
          buf.writeln('  $snippetLine');
        }
        buf.writeln('  $fence');
      }
    }
  }
  return buf.toString().trimRight();
}
