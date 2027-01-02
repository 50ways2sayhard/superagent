import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../../../core/models/hub_models.dart';
import '../executors/executor_editor_card.dart';
import 'mcp_form_helpers.dart';
import 'mcp_form_sections.dart';

/// Result returned by [McpFormController.validateAndBuildSettings].
class McpFormSettingsResult {
  final String? error;
  final String? name;
  final Map<String, dynamic>? settings;
  final List<String> clearSecrets;

  const McpFormSettingsResult.error(String this.error)
    : name = null,
      settings = null,
      clearSecrets = const [];

  const McpFormSettingsResult.ok({
    required String this.name,
    required Map<String, dynamic> this.settings,
    required this.clearSecrets,
  }) : error = null;

  bool get isValid => error == null;
}

/// Immutable snapshot of the shared MCP form fields for dirty-state tracking.
class McpFormSnapshot {
  final String name;
  final String transport;
  final String accessMode;
  final String command;
  final List<String> args;
  final String url;
  final List<(String, String, String?)> envRows;
  final List<(String, String, String?)> headerRows;
  final Set<String> clearSecrets;
  final List<String> allowedTools;
  final List<String> blockedTools;
  final String timeout;

  const McpFormSnapshot({
    required this.name,
    required this.transport,
    required this.accessMode,
    required this.command,
    required this.args,
    required this.url,
    required this.envRows,
    required this.headerRows,
    required this.clearSecrets,
    required this.allowedTools,
    required this.blockedTools,
    required this.timeout,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is McpFormSnapshot &&
          name == other.name &&
          transport == other.transport &&
          accessMode == other.accessMode &&
          command == other.command &&
          listEquals(args, other.args) &&
          url == other.url &&
          listEquals(envRows, other.envRows) &&
          listEquals(headerRows, other.headerRows) &&
          setEquals(clearSecrets, other.clearSecrets) &&
          listEquals(allowedTools, other.allowedTools) &&
          listEquals(blockedTools, other.blockedTools) &&
          timeout == other.timeout;

  @override
  int get hashCode => Object.hash(
    name,
    transport,
    accessMode,
    command,
    Object.hashAll(args),
    url,
    Object.hashAll(envRows),
    Object.hashAll(headerRows),
    Object.hashAllUnordered(clearSecrets),
    Object.hashAll(allowedTools),
    Object.hashAll(blockedTools),
    timeout,
  );
}

/// Shared stateful form controller for MCP integration create and detail forms.
///
/// Owns the seven shared [TextEditingController] instances, key-value row
/// lists, secret-clearing set, transport/access-mode/disclosure state,
/// hydration, dirty-state snapshotting, and settings validation.
class McpFormController {
  final VoidCallback? onFieldChanged;

  final TextEditingController nameCtrl = TextEditingController();
  final TextEditingController commandCtrl = TextEditingController();
  final TextEditingController argsCtrl = TextEditingController();
  final TextEditingController urlCtrl = TextEditingController();
  final TextEditingController allowedToolsCtrl = TextEditingController();
  final TextEditingController blockedToolsCtrl = TextEditingController();
  final TextEditingController timeoutCtrl = TextEditingController(
    text: '30000',
  );

  final List<McpKvRow> envRows = [];
  final List<McpKvRow> headerRows = [];
  final Set<String> clearSecrets = {};

  String transport = 'stdio';
  String accessMode = 'read_only';
  bool advancedOpen = false;
  bool _hydrating = false;

  McpFormController({this.onFieldChanged}) {
    if (onFieldChanged != null) {
      nameCtrl.addListener(_handleControllerChanged);
      commandCtrl.addListener(_handleControllerChanged);
      argsCtrl.addListener(_handleControllerChanged);
      urlCtrl.addListener(_handleControllerChanged);
      allowedToolsCtrl.addListener(_handleControllerChanged);
      blockedToolsCtrl.addListener(_handleControllerChanged);
      timeoutCtrl.addListener(_handleControllerChanged);
    }
  }

  void _handleControllerChanged() {
    if (_hydrating) return;
    onFieldChanged?.call();
  }

  void _attachKvRowListeners(McpKvRow row) {
    if (onFieldChanged == null) return;
    row.keyCtrl.addListener(_handleControllerChanged);
    row.valueCtrl.addListener(_handleControllerChanged);
  }

  bool get isStdio => transport == 'stdio';
  List<McpKvRow> get activeKvRows => isStdio ? envRows : headerRows;
  String get activeKvPrefix => isStdio ? 'env' : 'headers';
  String get activeKvTitle => isStdio ? '环境变量' : '请求头';

  /// Hydrates all shared controllers and key-value rows from [item].
  void loadFromIntegration(IntegrationView item) {
    _hydrating = true;
    try {
      disposeMcpKvRows(envRows);
      disposeMcpKvRows(headerRows);
      clearSecrets.clear();

      final s = item.settings;
      nameCtrl.text = item.name;
      transport = item.transport;
      accessMode = item.accessMode;
      commandCtrl.text = (s['command'] as String?) ?? '';
      final args = (s['args'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList();
      argsCtrl.text = formatExecutorArgs(args);
      urlCtrl.text = (s['url'] as String?) ?? '';
      final allowed = s['allowedTools'] as List<dynamic>? ?? const [];
      allowedToolsCtrl.text = allowed.map((e) => e.toString()).join(', ');
      final blocked = s['blockedTools'] as List<dynamic>? ?? const [];
      blockedToolsCtrl.text = blocked.map((e) => e.toString()).join(', ');
      final timeout = s['timeoutMs'];
      timeoutCtrl.text = timeout is num ? '${timeout.toInt()}' : '30000';

      populateMcpKvRows(envRows, 'env', item);
      populateMcpKvRows(headerRows, 'headers', item);
      for (final row in envRows) {
        _attachKvRowListeners(row);
      }
      for (final row in headerRows) {
        _attachKvRowListeners(row);
      }
    } finally {
      _hydrating = false;
    }
  }

  /// Appends a new empty key-value row to [rows].
  void addKvRow(List<McpKvRow> rows) {
    final row = McpKvRow();
    _attachKvRowListeners(row);
    rows.add(row);
  }

  /// Removes the row at [index] from [rows], recording any saved secret key
  /// in [clearSecrets] and deferring controller disposal until post-frame.
  void removeKvRow(List<McpKvRow> rows, int index, String prefix) {
    removeMcpKvRowDeferred(rows, index, prefix, clearSecrets);
  }

  /// Captures an immutable snapshot of the current form state.
  McpFormSnapshot snapshot() {
    return McpFormSnapshot(
      name: nameCtrl.text.trim(),
      transport: transport,
      accessMode: accessMode,
      command: commandCtrl.text.trim(),
      args: parseExecutorArgs(argsCtrl.text),
      url: urlCtrl.text.trim(),
      envRows: [
        for (final r in envRows)
          (r.keyCtrl.text.trim(), r.valueCtrl.text.trim(), r.originalSavedKey),
      ],
      headerRows: [
        for (final r in headerRows)
          (r.keyCtrl.text.trim(), r.valueCtrl.text.trim(), r.originalSavedKey),
      ],
      clearSecrets: clearSecrets.toSet(),
      allowedTools: splitIntegrationList(allowedToolsCtrl.text),
      blockedTools: splitIntegrationList(blockedToolsCtrl.text),
      timeout: timeoutCtrl.text.trim(),
    );
  }

  /// Validates the shared MCP fields and builds the serialized `settings` map
  /// and sorted `clearSecrets` list, or returns a localized validation error.
  McpFormSettingsResult validateAndBuildSettings() {
    final name = nameCtrl.text.trim();
    if (name.isEmpty) {
      return const McpFormSettingsResult.error('请填写显示名称');
    }

    final settings = <String, dynamic>{
      'transport': transport,
      'accessMode': accessMode,
    };
    final effectiveClears = <String>{};

    final allowed = splitIntegrationList(allowedToolsCtrl.text);
    final blocked = splitIntegrationList(blockedToolsCtrl.text);
    if (allowed.isNotEmpty) settings['allowedTools'] = allowed;
    if (blocked.isNotEmpty) settings['blockedTools'] = blocked;
    final timeoutText = timeoutCtrl.text.trim();
    if (timeoutText.isNotEmpty) {
      final timeout = int.tryParse(timeoutText);
      if (timeout == null || timeout < 1000 || timeout > 300000) {
        return const McpFormSettingsResult.error(
          '超时时间须为 1000–300000 之间的整数（毫秒）',
        );
      }
      settings['timeoutMs'] = timeout;
    }

    if (transport == 'stdio') {
      final cmd = commandCtrl.text.trim();
      if (cmd.isEmpty) {
        return const McpFormSettingsResult.error('请填写启动命令');
      }
      settings['command'] = cmd;
      final args = parseExecutorArgs(argsCtrl.text);
      if (args.isNotEmpty) settings['args'] = args;
      final kv = collectMcpKv(envRows, 'env', clearSecrets);
      if (kv.values.isNotEmpty) settings['env'] = kv.values;
      effectiveClears.addAll(kv.clears);
    } else {
      final url = urlCtrl.text.trim();
      if (!url.startsWith('http://') && !url.startsWith('https://')) {
        return const McpFormSettingsResult.error(
          '服务地址须以 http:// 或 https:// 开头',
        );
      }
      settings['url'] = url;
      final kv = collectMcpKv(headerRows, 'headers', clearSecrets);
      if (kv.values.isNotEmpty) settings['headers'] = kv.values;
      effectiveClears.addAll(kv.clears);
    }

    return McpFormSettingsResult.ok(
      name: name,
      settings: settings,
      clearSecrets: effectiveClears.toList()..sort(),
    );
  }

  /// Disposes all owned text controllers and key-value row controllers.
  void dispose() {
    nameCtrl.dispose();
    commandCtrl.dispose();
    argsCtrl.dispose();
    urlCtrl.dispose();
    allowedToolsCtrl.dispose();
    blockedToolsCtrl.dispose();
    timeoutCtrl.dispose();
    disposeMcpKvRows(envRows);
    disposeMcpKvRows(headerRows);
  }
}
