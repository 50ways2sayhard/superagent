import 'package:flutter/widgets.dart';

import '../../../../core/models/hub_models.dart';

/// Editable key-value row backing MCP environment variables and HTTP headers.
class McpKvRow {
  final TextEditingController keyCtrl;
  final TextEditingController valueCtrl;
  final String? originalSavedKey;
  final String? hint;

  McpKvRow({
    String key = '',
    String value = '',
    this.originalSavedKey,
    this.hint,
  }) : keyCtrl = TextEditingController(text: key),
       valueCtrl = TextEditingController(text: value);

  void dispose() {
    keyCtrl.dispose();
    valueCtrl.dispose();
  }
}

/// Splits a comma- (ASCII or Chinese) or newline-delimited integration list.
List<String> splitIntegrationList(String raw) => raw
    .split(RegExp(r'[,，\n]+'))
    .map((s) => s.trim())
    .where((s) => s.isNotEmpty)
    .toList();

/// Populates [target] with key-value rows from [item]'s settings and secret
/// status for the given [prefix] (`'env'` or `'headers'`).
void populateMcpKvRows(
  List<McpKvRow> target,
  String prefix,
  IntegrationView item,
) {
  final s = item.settings;
  final keys = <String>[];
  final seen = <String>{};
  void addKey(String raw) {
    final k = raw.trim();
    if (k.isNotEmpty && seen.add(k)) keys.add(k);
  }

  final metaKey = prefix == 'env' ? 'envKeys' : 'headerKeys';
  final rawKeys = s[metaKey];
  if (rawKeys is List<dynamic>) {
    for (final x in rawKeys) {
      addKey(x.toString());
    }
  }
  final rawMap = s[prefix];
  if (rawMap is Map<String, dynamic>) {
    for (final k in rawMap.keys) {
      addKey(k);
    }
  }
  final dotPrefix = '$prefix.';
  for (final k in item.secretStatus.keys) {
    if (k.startsWith(dotPrefix)) {
      addKey(k.substring(dotPrefix.length));
    }
  }

  for (final key in keys) {
    final status = item.secretStatus['$prefix.$key'];
    final rawVal = rawMap is Map<String, dynamic>
        ? (rawMap[key] as String?) ?? ''
        : '';
    target.add(
      McpKvRow(
        key: key,
        value: status?.configured == true ? '' : rawVal,
        originalSavedKey: status?.configured == true ? key : null,
        hint: status?.hint,
      ),
    );
  }
}

/// Collects non-empty key-value entries and secret clear keys for [prefix].
({Map<String, String> values, Set<String> clears}) collectMcpKv(
  List<McpKvRow> rows,
  String prefix,
  Set<String> pendingClears,
) {
  final values = <String, String>{};
  final clears = <String>{
    for (final c in pendingClears)
      if (c.startsWith('$prefix.')) c,
  };
  for (final row in rows) {
    final k = row.keyCtrl.text.trim();
    final v = row.valueCtrl.text.trim();
    final savedKey = row.originalSavedKey;
    if (savedKey != null && k != savedKey) {
      clears.add('$prefix.$savedKey');
    }
    if (k.isNotEmpty && v.isNotEmpty) {
      values[k] = v;
      clears.remove('$prefix.$k');
    }
  }
  return (values: values, clears: clears);
}

/// Removes the row at [index], records its saved secret key in [clearSecrets]
/// if present, and returns the removed row for post-frame disposal.
McpKvRow removeMcpKvRow(
  List<McpKvRow> rows,
  int index,
  String prefix,
  Set<String> clearSecrets,
) {
  final removed = rows.removeAt(index);
  final savedKey = removed.originalSavedKey;
  if (savedKey != null) {
    clearSecrets.add('$prefix.$savedKey');
  }
  return removed;
}

/// Disposes all controllers in [rows] and clears the list.
void disposeMcpKvRows(List<McpKvRow> rows) {
  for (final r in rows) {
    r.dispose();
  }
  rows.clear();
}

/// Formats the collapsible advanced settings summary label for MCP forms.
String formatMcpAdvancedSummary({
  required String allowedToolsText,
  required String blockedToolsText,
  required String timeoutText,
}) {
  final parts = <String>[];
  final allowed = splitIntegrationList(allowedToolsText);
  final blocked = splitIntegrationList(blockedToolsText);
  if (allowed.isNotEmpty) parts.add('允许 ${allowed.length} 条规则');
  if (blocked.isNotEmpty) parts.add('禁用 ${blocked.length} 条');
  final timeoutMs = int.tryParse(timeoutText.trim());
  if (timeoutMs != null && timeoutMs > 0) {
    parts.add('超时 ${(timeoutMs / 1000).round()}s');
  }
  return parts.isEmpty ? '高级设置' : '高级设置 · ${parts.join(' · ')}';
}
