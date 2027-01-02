import 'transcript_saver_native.dart'
    if (dart.library.js_interop) 'transcript_saver_web.dart'
    as impl;

/// Validates and sanitizes a transcript export filename.
///
/// Throws [ArgumentError] when [raw] contains explicit path traversal (`..`)
/// or directory separators (`/` or `\`) if [rejectTraversal] is true.
String sanitizeTranscriptExportFilename(
  String raw, {
  String fallback = 'transcript.md',
  bool rejectTraversal = false,
}) {
  final safeFallback = fallback.endsWith('.md') ? fallback : '$fallback.md';
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return safeFallback;
  if (rejectTraversal &&
      (trimmed.contains('..') ||
          trimmed.contains('/') ||
          trimmed.contains('\\') ||
          trimmed.contains('\u0000'))) {
    throw ArgumentError.value(
      raw,
      'filename',
      'Filename must not contain path separators or ".."',
    );
  }
  final cleaned = trimmed
      .replaceAll('\u0000', '')
      .replaceAll(RegExp(r'[/\\]+'), '-')
      .replaceAll(RegExp(r'\.\.+'), '.')
      .replaceAll(RegExp(r'[^a-zA-Z0-9._-]+'), '-')
      .replaceAll(RegExp(r'^[.-]+'), '')
      .replaceAll(RegExp(r'-+'), '-')
      .replaceAll(RegExp(r'-+$'), '');
  if (cleaned.isEmpty || cleaned == '.md') return safeFallback;
  final withExt = cleaned.toLowerCase().endsWith('.md')
      ? cleaned
      : '$cleaned.md';
  return withExt.length > 120 ? '${withExt.substring(0, 117)}.md' : withExt;
}

/// Platform abstraction for saving a Markdown transcript file.
abstract interface class TranscriptSaverPort {
  /// Prompts or triggers a save for [content] under [filename].
  ///
  /// Returns the saved path or filename when saved, or `null` if cancelled.
  Future<String?> saveMarkdown({
    required String filename,
    required String content,
  });
}

class PlatformTranscriptSaver implements TranscriptSaverPort {
  const PlatformTranscriptSaver();

  @override
  Future<String?> saveMarkdown({
    required String filename,
    required String content,
  }) {
    final safeName = sanitizeTranscriptExportFilename(filename);
    return impl.saveMarkdownFile(filename: safeName, content: content);
  }
}

/// Injectable default saver so widget tests can stub file saving without
/// invoking native OS dialogs.
TranscriptSaverPort activeTranscriptSaver = const PlatformTranscriptSaver();
