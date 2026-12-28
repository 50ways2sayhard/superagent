/// Whether a person-authored message came from an external channel
/// (GitHub, cron, webhook, …) rather than the local GUI/CLI user.
bool isExternalPersonSource(String? source) =>
    source != null &&
    source.isNotEmpty &&
    source != 'gui' &&
    source != 'cli' &&
    source != 'user';

/// Cleans raw task/plan card summary text for compact Markdown rendering:
/// drops truncated Markdown table fragments, strips raw heading `#` prefixes,
/// skips bare generic labels ("结论", "一句话结论"), and caps line count.
String formatCardSummaryMarkdown(String raw, {int? maxLines}) {
  final trimmed = raw.replaceAll('\r\n', '\n').trim();
  if (trimmed.isEmpty) return '';

  final tableSepRe = RegExp(r'^\s*\|?[\s:-]+(?:\|[\s:-]+)+\|?\s*$');
  final tableRowRe = RegExp(r'^\s*\|.*\|\s*$');
  final headingRe = RegExp(r'^#{1,6}\s+');
  final hrRe = RegExp(r'^[-=_*]{3,}$');
  final genericLabelRe = RegExp(
    r'^(?:一句话结论|核心结论|最终结论|结论|摘要|总结|概述|要点|TL;?DR|Summary|Conclusion)[:：]?$',
    caseSensitive: false,
  );

  final cleaned = <String>[];
  for (final rawLine in trimmed.split('\n')) {
    final line = rawLine.trim();
    if (line.isEmpty ||
        hrRe.hasMatch(line) ||
        tableSepRe.hasMatch(line) ||
        tableRowRe.hasMatch(line)) {
      continue;
    }
    var normalized = line;
    if (headingRe.hasMatch(normalized)) {
      final headingText = normalized.replaceFirst(headingRe, '').trim();
      if (headingText.isEmpty) continue;
      normalized = headingText.contains('**')
          ? headingText
          : '**$headingText**';
    }
    cleaned.add(normalized);
  }

  final withoutGenericLabels = cleaned.length > 1
      ? [
          for (final line in cleaned)
            if (!genericLabelRe.hasMatch(line.replaceAll('**', '').trim()))
              line,
        ]
      : cleaned;
  final effective = withoutGenericLabels.isNotEmpty
      ? withoutGenericLabels
      : (cleaned.isNotEmpty ? cleaned : [trimmed]);

  if (maxLines != null && effective.length > maxLines) {
    final slice = effective.take(maxLines).toList();
    final last = slice.last;
    if (!last.endsWith('…') && !last.endsWith('...')) {
      slice[slice.length - 1] = '$last…';
    }
    return slice.join('  \n');
  }
  return effective.join('  \n');
}
