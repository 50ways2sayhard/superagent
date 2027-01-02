import 'dart:convert';

import 'package:equatable/equatable.dart';

/// Finding severity levels matching local code review conventions
/// (`Important`, `Pre-existing`, `Nit`).
enum CodeReviewSeverity {
  important('重要'),
  preExisting('已有问题'),
  nit('细节建议');

  final String label;

  const CodeReviewSeverity(this.label);

  static CodeReviewSeverity fromWire(String? raw) {
    final normalized = (raw ?? '')
        .trim()
        .toLowerCase()
        .replaceAll('-', '_')
        .replaceAll(' ', '_');
    return switch (normalized) {
      'important' ||
      'high' ||
      'critical' ||
      'error' ||
      'bug' ||
      '重要' => CodeReviewSeverity.important,
      'pre_existing' ||
      'preexisting' ||
      'existing' ||
      '已有问题' => CodeReviewSeverity.preExisting,
      'nit' ||
      'minor' ||
      'low' ||
      'suggestion' ||
      'info' ||
      '细节建议' => CodeReviewSeverity.nit,
      _ => CodeReviewSeverity.important,
    };
  }
}

/// One structured finding inside a parsed AI code review response.
class CodeReviewFinding extends Equatable {
  final String id;
  final String filePath;
  final int? startLine;
  final int? endLine;
  final CodeReviewSeverity severity;
  final String title;
  final String description;
  final String suggestion;

  const CodeReviewFinding({
    required this.id,
    required this.filePath,
    this.startLine,
    this.endLine,
    required this.severity,
    required this.title,
    this.description = '',
    this.suggestion = '',
  });

  String? get lineLabel {
    final start = startLine;
    if (start == null || start <= 0) return null;
    final end = endLine;
    if (end != null && end > start) {
      return '第 $start-$end 行';
    }
    return '第 $start 行';
  }

  @override
  List<Object?> get props => [
    id,
    filePath,
    startLine,
    endLine,
    severity,
    title,
    description,
    suggestion,
  ];
}

/// Parsed representation of a structured `superagent-code-review` block inside
/// a conversation message, preserving any surrounding Markdown commentary.
class ParsedCodeReviewCard extends Equatable {
  final String summary;
  final String? repoPath;
  final String? scope;
  final String? baseRef;
  final List<CodeReviewFinding> findings;
  final String leadingText;
  final String trailingText;

  const ParsedCodeReviewCard({
    this.summary = '',
    this.repoPath,
    this.scope,
    this.baseRef,
    required this.findings,
    this.leadingText = '',
    this.trailingText = '',
  });

  /// Findings grouped by [CodeReviewFinding.filePath] in first-seen order.
  Map<String, List<CodeReviewFinding>> get findingsByFile {
    final grouped = <String, List<CodeReviewFinding>>{};
    for (final finding in findings) {
      grouped.putIfAbsent(finding.filePath, () => []).add(finding);
    }
    return grouped;
  }

  @override
  List<Object?> get props => [
    summary,
    repoPath,
    scope,
    baseRef,
    findings,
    leadingText,
    trailingText,
  ];
}

final RegExp _codeReviewFenceRe = RegExp(
  r'```(?:superagent-code-review|code-review)[ \t]*\r?\n([\s\S]*?)\r?\n```[ \t]*(?:\r?\n|$)',
  caseSensitive: false,
);

int? _readPositiveInt(Object? value) {
  if (value is int) return value > 0 ? value : null;
  if (value is num) {
    final n = value.toInt();
    return n > 0 ? n : null;
  }
  if (value is String) {
    final parsed = int.tryParse(value.trim());
    return (parsed != null && parsed > 0) ? parsed : null;
  }
  return null;
}

String _readString(Object? value) => value is String ? value.trim() : '';

CodeReviewFinding? _parseFinding(Object? raw, int index) {
  if (raw is! Map) return null;
  final file = _readString(raw['file'] ?? raw['filePath'] ?? raw['path']);
  final title = _readString(raw['title'] ?? raw['message'] ?? raw['summary']);
  final description = _readString(raw['description'] ?? raw['details']);
  final suggestion = _readString(raw['suggestion'] ?? raw['fix']);
  if (file.isEmpty || (title.isEmpty && description.isEmpty)) return null;

  final startLine = _readPositiveInt(
    raw['line'] ?? raw['startLine'] ?? raw['start_line'],
  );
  final rawEnd = _readPositiveInt(raw['endLine'] ?? raw['end_line']);
  final endLine = (startLine != null && rawEnd != null && rawEnd >= startLine)
      ? rawEnd
      : startLine;
  final id = _readString(raw['id']).isNotEmpty
      ? _readString(raw['id'])
      : 'finding-${index + 1}';

  return CodeReviewFinding(
    id: id,
    filePath: file,
    startLine: startLine,
    endLine: endLine,
    severity: CodeReviewSeverity.fromWire(
      _readString(raw['severity'] ?? raw['level']),
    ),
    title: title.isNotEmpty ? title : description,
    description: title.isNotEmpty ? description : '',
    suggestion: suggestion,
  );
}

/// Parses a fenced `superagent-code-review` (or `code-review`) JSON block from
/// [text]. Returns `null` when no valid structured block exists so the caller
/// falls back cleanly to standard Markdown rendering.
ParsedCodeReviewCard? parseCodeReviewCard(String text) {
  if (text.isEmpty || !text.contains('```')) return null;
  final match = _codeReviewFenceRe.firstMatch(text);
  if (match == null) return null;

  final rawJson = match.group(1)?.trim() ?? '';
  if (rawJson.isEmpty) return null;

  Object? decoded;
  try {
    decoded = jsonDecode(rawJson);
  } on FormatException {
    return null;
  }

  final leadingText = text.substring(0, match.start).trim();
  final trailingText = text.substring(match.end).trim();

  if (decoded is List) {
    final findings = <CodeReviewFinding>[];
    for (var i = 0; i < decoded.length; i++) {
      final parsed = _parseFinding(decoded[i], i);
      if (parsed != null) findings.add(parsed);
    }
    if (decoded.isNotEmpty && findings.isEmpty) return null;
    return ParsedCodeReviewCard(
      findings: List<CodeReviewFinding>.unmodifiable(findings),
      leadingText: leadingText,
      trailingText: trailingText,
    );
  }

  if (decoded is! Map) return null;
  final rawFindings = decoded['findings'];
  if (rawFindings is! List) return null;

  final findings = <CodeReviewFinding>[];
  for (var i = 0; i < rawFindings.length; i++) {
    final parsed = _parseFinding(rawFindings[i], i);
    if (parsed != null) findings.add(parsed);
  }
  if (rawFindings.isNotEmpty && findings.isEmpty) return null;

  final summary = _readString(decoded['summary']);
  final repoPath = _readString(decoded['repoPath'] ?? decoded['repo_path']);
  final scope = _readString(decoded['scope']);
  final baseRef = _readString(decoded['baseRef'] ?? decoded['base_ref']);

  return ParsedCodeReviewCard(
    summary: summary,
    repoPath: repoPath.isNotEmpty ? repoPath : null,
    scope: scope.isNotEmpty ? scope : null,
    baseRef: baseRef.isNotEmpty ? baseRef : null,
    findings: List<CodeReviewFinding>.unmodifiable(findings),
    leadingText: leadingText,
    trailingText: trailingText,
  );
}
