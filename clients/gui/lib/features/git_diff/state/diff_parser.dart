import 'package:equatable/equatable.dart';

enum DiffLineKind { context, added, removed }

class DiffLine extends Equatable {
  final int flatIndex;
  final DiffLineKind kind;
  final int? oldLine;
  final int? newLine;
  final String content;

  const DiffLine({
    required this.flatIndex,
    required this.kind,
    this.oldLine,
    this.newLine,
    required this.content,
  });

  String get marker => switch (kind) {
    DiffLineKind.added => '+',
    DiffLineKind.removed => '-',
    DiffLineKind.context => ' ',
  };

  int? get primaryLineNumber => newLine ?? oldLine;

  @override
  List<Object?> get props => [flatIndex, kind, oldLine, newLine, content];
}

class DiffHunk extends Equatable {
  final String header;
  final int oldStart;
  final int oldCount;
  final int newStart;
  final int newCount;
  final List<DiffLine> lines;

  const DiffHunk({
    required this.header,
    required this.oldStart,
    required this.oldCount,
    required this.newStart,
    required this.newCount,
    required this.lines,
  });

  @override
  List<Object?> get props => [
    header,
    oldStart,
    oldCount,
    newStart,
    newCount,
    lines,
  ];
}

class SplitDiffRow extends Equatable {
  final DiffLine? left;
  final DiffLine? right;

  const SplitDiffRow({this.left, this.right});

  @override
  List<Object?> get props => [left, right];
}

final _hunkHeaderRe = RegExp(
  r'^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@(.*)$',
);

/// Parses a standard unified diff string into structured [DiffHunk]s with
/// accurate old and new line numbers.
List<DiffHunk> parseUnifiedDiff(String rawDiff) {
  if (rawDiff.isEmpty) return const [];
  final rawLines = rawDiff.replaceAll('\r\n', '\n').split('\n');
  final hunks = <DiffHunk>[];

  String? currentHeader;
  var oldStart = 0;
  var oldCount = 0;
  var newStart = 0;
  var newCount = 0;
  var oldCursor = 0;
  var newCursor = 0;
  var flatIndex = 0;
  var currentLines = <DiffLine>[];

  void flushHunk() {
    final header = currentHeader;
    if (header == null) return;
    hunks.add(
      DiffHunk(
        header: header,
        oldStart: oldStart,
        oldCount: oldCount,
        newStart: newStart,
        newCount: newCount,
        lines: List<DiffLine>.unmodifiable(currentLines),
      ),
    );
    currentHeader = null;
    currentLines = <DiffLine>[];
  }

  for (var i = 0; i < rawLines.length; i++) {
    final line = rawLines[i];
    if (line.startsWith('@@ ')) {
      final match = _hunkHeaderRe.firstMatch(line);
      if (match != null) {
        flushHunk();
        currentHeader = line;
        oldStart = int.tryParse(match.group(1) ?? '0') ?? 0;
        oldCount = int.tryParse(match.group(2) ?? '1') ?? 1;
        newStart = int.tryParse(match.group(3) ?? '0') ?? 0;
        newCount = int.tryParse(match.group(4) ?? '1') ?? 1;
        oldCursor = oldStart;
        newCursor = newStart;
        continue;
      }
    }

    if (currentHeader == null) continue;

    // Skip trailing empty element produced by final newline.
    if (i == rawLines.length - 1 && line.isEmpty) continue;
    if (line.startsWith(r'\ No newline at end of file')) continue;

    if (line.startsWith('+')) {
      currentLines.add(
        DiffLine(
          flatIndex: flatIndex++,
          kind: DiffLineKind.added,
          newLine: newCursor++,
          content: line.substring(1),
        ),
      );
    } else if (line.startsWith('-')) {
      currentLines.add(
        DiffLine(
          flatIndex: flatIndex++,
          kind: DiffLineKind.removed,
          oldLine: oldCursor++,
          content: line.substring(1),
        ),
      );
    } else if (line.startsWith(' ')) {
      currentLines.add(
        DiffLine(
          flatIndex: flatIndex++,
          kind: DiffLineKind.context,
          oldLine: oldCursor++,
          newLine: newCursor++,
          content: line.substring(1),
        ),
      );
    } else if (line.isEmpty) {
      currentLines.add(
        DiffLine(
          flatIndex: flatIndex++,
          kind: DiffLineKind.context,
          oldLine: oldCursor++,
          newLine: newCursor++,
          content: '',
        ),
      );
    }
  }

  flushHunk();
  return hunks;
}

/// Converts a single [DiffHunk] into paired left/right rows for side-by-side
/// split diff rendering.
List<SplitDiffRow> buildSplitDiffRows(DiffHunk hunk) {
  final rows = <SplitDiffRow>[];
  final lines = hunk.lines;
  var i = 0;
  while (i < lines.length) {
    final line = lines[i];
    if (line.kind == DiffLineKind.context) {
      rows.add(SplitDiffRow(left: line, right: line));
      i++;
      continue;
    }

    final removed = <DiffLine>[];
    final added = <DiffLine>[];
    while (i < lines.length && lines[i].kind != DiffLineKind.context) {
      if (lines[i].kind == DiffLineKind.removed) {
        removed.add(lines[i]);
      } else {
        added.add(lines[i]);
      }
      i++;
    }

    final pairCount = removed.length > added.length
        ? removed.length
        : added.length;
    for (var j = 0; j < pairCount; j++) {
      rows.add(
        SplitDiffRow(
          left: j < removed.length ? removed[j] : null,
          right: j < added.length ? added[j] : null,
        ),
      );
    }
  }
  return rows;
}

/// Formats selected diff lines into a concise quote excerpt with line range
/// metadata for the chat composer.
String formatDiffSelectionQuote(List<DiffLine> selectedLines) {
  if (selectedLines.isEmpty) return '';
  final lineNumbers = <int>[];
  for (final l in selectedLines) {
    final num = l.primaryLineNumber;
    if (num != null) lineNumbers.add(num);
  }
  final rangePrefix = lineNumbers.isEmpty
      ? ''
      : (lineNumbers.first == lineNumbers.last
            ? 'L${lineNumbers.first}\n'
            : 'L${lineNumbers.first}-L${lineNumbers.last}\n');
  final body = selectedLines.map((l) => '${l.marker}${l.content}').join('\n');
  return '$rangePrefix$body';
}
