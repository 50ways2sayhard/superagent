import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../executors/executor_editor_card.dart';
import '../shared/governance_unsaved_guard.dart';
import 'mcp_form_helpers.dart';
import 'mcp_form_sections.dart';
import 'watches_summary_card.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/stage_scaffold.dart';

/// Builds a compact single-line summary of an MCP server's command or endpoint URL.
String formatMcpEndpoint(IntegrationView item) {
  final s = item.settings;
  if (item.transport == 'http') {
    return (s['url'] as String?)?.trim() ?? '';
  }
  final cmd = (s['command'] as String?)?.trim() ?? '';
  final args = (s['args'] as List<dynamic>? ?? const [])
      .map((e) => e.toString())
      .toList();
  final argsText = formatExecutorArgs(args).trim();
  if (cmd.isEmpty) return argsText;
  return argsText.isEmpty ? cmd : '$cmd $argsText';
}

/// Returns a quiet badge style icon for an MCP server based on its transport.
IconData mcpTransportIcon(IntegrationView item) {
  return item.transport == 'http' ? FLucideIcons.globe : FLucideIcons.terminal;
}

/// Returns human-friendly permission label for an MCP server.
String mcpAccessLabel(IntegrationView item) {
  return item.accessMode == 'read_write' ? '读写' : '只读';
}

/// Paseo-inspired detail view for a single MCP tool server with overflow menu,
/// compact switch, error banner, discovered tools list, and inline settings.
class McpDetailView extends StatefulWidget {
  final IntegrationView integration;
  final bool isAdmin;
  final bool isBusy;
  final int? saveSuccessNonce;
  final int? saveErrorNonce;
  final String? lastSaveAction;
  final String? lastSaveTargetId;
  final String? saveError;
  final String? saveErrorAction;
  final VoidCallback? onClearSaveError;
  final String? testingIntegrationId;
  final IntegrationTestResultView? lastTestResult;
  final ScrollController scrollController;
  final List<ExternalWatchView> watches;
  final VoidCallback onBack;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onTest;
  final VoidCallback onRefreshTools;
  final VoidCallback onDelete;
  final void Function(IntegrationView integration, List<String> clearSecrets)
  onSave;

  const McpDetailView({
    super.key,
    required this.integration,
    required this.isAdmin,
    required this.isBusy,
    this.saveSuccessNonce,
    this.saveErrorNonce,
    this.lastSaveAction,
    this.lastSaveTargetId,
    this.saveError,
    this.saveErrorAction,
    this.onClearSaveError,
    this.testingIntegrationId,
    this.lastTestResult,
    required this.scrollController,
    required this.watches,
    required this.onBack,
    required this.onToggleEnabled,
    required this.onTest,
    required this.onRefreshTools,
    required this.onDelete,
    required this.onSave,
  });

  @override
  State<McpDetailView> createState() => _McpDetailViewState();
}

class _McpDetailViewState extends State<McpDetailView> {
  final _nameCtrl = TextEditingController();
  final _commandCtrl = TextEditingController();
  final _argsCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _allowedToolsCtrl = TextEditingController();
  final _blockedToolsCtrl = TextEditingController();
  final _timeoutCtrl = TextEditingController(text: '30000');

  final List<McpKvRow> _envRows = [];
  final List<McpKvRow> _headerRows = [];
  final Set<String> _clearSecrets = {};

  String _transport = 'stdio';
  String _accessMode = 'read_only';
  bool _advancedOpen = false;
  bool _toolsExpanded = false;
  bool _testedHere = false;
  bool _reloadOnNextUpdate = false;
  bool _confirmingDiscard = false;
  int? _saveStartSuccessNonce;
  int? _saveStartErrorNonce;
  String? _formError;
  late _McpFormSnapshot _baselineSnapshot;
  GovernanceEditorDirtyRegistry? _dirtyRegistry;

  static const int _collapsedToolLimit = 12;

  bool _checkDirty() => _isDirty;

  @override
  void initState() {
    super.initState();
    _loadFromIntegration(widget.integration);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextRegistry = GovernanceEditorGuardScope.maybeOf(context);
    if (!identical(_dirtyRegistry, nextRegistry)) {
      _dirtyRegistry?.unregister(_checkDirty);
      _dirtyRegistry = nextRegistry;
      _dirtyRegistry?.register(
        _checkDirty,
        title: '放弃未保存的 MCP 设置？',
        description: '当前 MCP 服务有尚未保存的更改，离开后将丢失。',
      );
    }
  }

  bool get _useScopedSaveNonces =>
      widget.saveSuccessNonce != null || widget.saveErrorNonce != null;

  bool _matchesSaveMutation() {
    return widget.lastSaveAction == 'integration.save' &&
        widget.lastSaveTargetId == widget.integration.id;
  }

  @override
  void didUpdateWidget(covariant McpDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changedId = oldWidget.integration.id != widget.integration.id;
    if (changedId) {
      _testedHere = false;
      _toolsExpanded = false;
      _reloadOnNextUpdate = false;
      _saveStartSuccessNonce = null;
      _saveStartErrorNonce = null;
      _formError = null;
      _loadFromIntegration(widget.integration);
      return;
    }
    if (!_reloadOnNextUpdate) return;

    if (_useScopedSaveNonces) {
      final successNonce = widget.saveSuccessNonce;
      final successAdvanced =
          _saveStartSuccessNonce != null &&
          successNonce != null &&
          successNonce > _saveStartSuccessNonce!;
      if (successAdvanced) {
        if (_matchesSaveMutation()) {
          _reloadOnNextUpdate = false;
          _saveStartSuccessNonce = null;
          _saveStartErrorNonce = null;
          _formError = null;
          _loadFromIntegration(widget.integration);
        } else {
          _saveStartSuccessNonce = successNonce;
        }
        return;
      }

      final errorNonce = widget.saveErrorNonce;
      final errorAdvanced =
          _saveStartErrorNonce != null &&
          errorNonce != null &&
          errorNonce > _saveStartErrorNonce!;
      if (errorAdvanced) {
        if (_matchesSaveMutation()) {
          // Preserve unsaved user edits when a Hub save RPC fails (including
          // repeated offline failures with the same error string).
          _reloadOnNextUpdate = false;
          _saveStartSuccessNonce = null;
          _saveStartErrorNonce = null;
        } else {
          _saveStartErrorNonce = errorNonce;
        }
      }
      return;
    }

    // Fallback for standalone widget tests that update integration/saveError
    // directly without passing GovernanceBloc nonces.
    if (oldWidget.integration.settings != widget.integration.settings ||
        oldWidget.integration.secretStatus != widget.integration.secretStatus ||
        oldWidget.integration.name != widget.integration.name) {
      _reloadOnNextUpdate = false;
      _saveStartSuccessNonce = null;
      _saveStartErrorNonce = null;
      _formError = null;
      _loadFromIntegration(widget.integration);
    } else if (!widget.isBusy &&
        widget.saveError != null &&
        (oldWidget.isBusy || oldWidget.saveError != widget.saveError)) {
      _reloadOnNextUpdate = false;
      _saveStartSuccessNonce = null;
      _saveStartErrorNonce = null;
    }
  }

  @override
  void dispose() {
    _dirtyRegistry?.unregister(_checkDirty);
    _nameCtrl.dispose();
    _commandCtrl.dispose();
    _argsCtrl.dispose();
    _urlCtrl.dispose();
    _allowedToolsCtrl.dispose();
    _blockedToolsCtrl.dispose();
    _timeoutCtrl.dispose();
    disposeMcpKvRows(_envRows);
    disposeMcpKvRows(_headerRows);
    super.dispose();
  }

  void _loadFromIntegration(IntegrationView item) {
    disposeMcpKvRows(_envRows);
    disposeMcpKvRows(_headerRows);
    _clearSecrets.clear();

    final s = item.settings;
    _nameCtrl.text = item.name;
    _transport = item.transport;
    _accessMode = item.accessMode;
    _commandCtrl.text = (s['command'] as String?) ?? '';
    final args = (s['args'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();
    _argsCtrl.text = formatExecutorArgs(args);
    _urlCtrl.text = (s['url'] as String?) ?? '';
    final allowed = s['allowedTools'] as List<dynamic>? ?? const [];
    _allowedToolsCtrl.text = allowed.map((e) => e.toString()).join(', ');
    final blocked = s['blockedTools'] as List<dynamic>? ?? const [];
    _blockedToolsCtrl.text = blocked.map((e) => e.toString()).join(', ');
    final timeout = s['timeoutMs'];
    _timeoutCtrl.text = timeout is num ? '${timeout.toInt()}' : '30000';

    populateMcpKvRows(_envRows, 'env', item);
    populateMcpKvRows(_headerRows, 'headers', item);
    _baselineSnapshot = _currentSnapshot();
  }

  _McpFormSnapshot _currentSnapshot() {
    return _McpFormSnapshot(
      name: _nameCtrl.text.trim(),
      transport: _transport,
      accessMode: _accessMode,
      command: _commandCtrl.text.trim(),
      args: parseExecutorArgs(_argsCtrl.text),
      url: _urlCtrl.text.trim(),
      envRows: [
        for (final r in _envRows)
          (r.keyCtrl.text.trim(), r.valueCtrl.text.trim(), r.originalSavedKey),
      ],
      headerRows: [
        for (final r in _headerRows)
          (r.keyCtrl.text.trim(), r.valueCtrl.text.trim(), r.originalSavedKey),
      ],
      clearSecrets: _clearSecrets.toSet(),
      allowedTools: splitIntegrationList(_allowedToolsCtrl.text),
      blockedTools: splitIntegrationList(_blockedToolsCtrl.text),
      timeout: _timeoutCtrl.text.trim(),
    );
  }

  bool get _isDirty => _currentSnapshot() != _baselineSnapshot;

  Future<void> _handleBack() async {
    if (_isDirty) {
      final registry = _dirtyRegistry;
      bool discard;
      if (registry != null) {
        discard = await registry.confirmDiscardIfDirty(
          context,
          title: '放弃未保存的 MCP 设置？',
          description: '当前 MCP 服务有尚未保存的更改，返回列表后将丢失。',
        );
      } else {
        if (_confirmingDiscard) return;
        _confirmingDiscard = true;
        try {
          discard = await confirmDiscardGovernanceChanges(
            context,
            title: '放弃未保存的 MCP 设置？',
            description: '当前 MCP 服务有尚未保存的更改，返回列表后将丢失。',
          );
        } finally {
          _confirmingDiscard = false;
        }
      }
      if (!discard || !mounted) return;
    }
    widget.onBack();
  }

  void _addKvRow(List<McpKvRow> rows) {
    setState(() {
      rows.add(McpKvRow());
    });
  }

  void _removeKvRow(List<McpKvRow> rows, int index, String prefix) {
    setState(() {
      removeMcpKvRowDeferred(rows, index, prefix, _clearSecrets);
    });
  }

  void _handleSave() {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _formError = '请填写显示名称');
      return;
    }

    final settings = <String, dynamic>{
      'transport': _transport,
      'accessMode': _accessMode,
    };
    final effectiveClears = <String>{};

    final allowed = splitIntegrationList(_allowedToolsCtrl.text);
    final blocked = splitIntegrationList(_blockedToolsCtrl.text);
    if (allowed.isNotEmpty) settings['allowedTools'] = allowed;
    if (blocked.isNotEmpty) settings['blockedTools'] = blocked;
    final timeout = int.tryParse(_timeoutCtrl.text.trim());
    if (timeout != null && timeout >= 1000 && timeout <= 300000) {
      settings['timeoutMs'] = timeout;
    }

    if (_transport == 'stdio') {
      final cmd = _commandCtrl.text.trim();
      if (cmd.isEmpty) {
        setState(() => _formError = '请填写启动命令');
        return;
      }
      settings['command'] = cmd;
      final args = parseExecutorArgs(_argsCtrl.text);
      if (args.isNotEmpty) settings['args'] = args;
      final kv = collectMcpKv(_envRows, 'env', _clearSecrets);
      if (kv.values.isNotEmpty) settings['env'] = kv.values;
      effectiveClears.addAll(kv.clears);
    } else {
      final url = _urlCtrl.text.trim();
      if (!url.startsWith('http://') && !url.startsWith('https://')) {
        setState(() => _formError = '服务地址须以 http:// 或 https:// 开头');
        return;
      }
      settings['url'] = url;
      final kv = collectMcpKv(_headerRows, 'headers', _clearSecrets);
      if (kv.values.isNotEmpty) settings['headers'] = kv.values;
      effectiveClears.addAll(kv.clears);
    }

    setState(() {
      _formError = null;
      _reloadOnNextUpdate = true;
      _saveStartSuccessNonce = widget.saveSuccessNonce;
      _saveStartErrorNonce = widget.saveErrorNonce;
    });
    widget.onSave(
      widget.integration.copyWith(name: name, settings: settings),
      effectiveClears.toList()..sort(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final item = widget.integration;
    final status = item.status;
    final isStdio = _transport == 'stdio';
    final kvRows = isStdio ? _envRows : _headerRows;
    final kvPrefix = isStdio ? 'env' : 'headers';
    final kvTitle = isStdio ? '环境变量' : '请求头';
    final isTesting = widget.testingIntegrationId == item.id;
    final testRes = _testedHere ? widget.lastTestResult : null;
    final endpoint = formatMcpEndpoint(item);
    final tools = status.tools;
    final toolCount = status.toolCount ?? tools.length;
    final showErrorBanner = item.enabled && status.state == 'error';
    final hasToolsOverflow = tools.length > _collapsedToolLimit;
    final headTools = hasToolsOverflow
        ? tools.take(_collapsedToolLimit).toList()
        : tools;
    final tailTools = hasToolsOverflow
        ? tools.skip(_collapsedToolLimit).toList()
        : const <McpToolSummaryView>[];

    Widget buildToolRow(McpToolSummaryView tool) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          tool.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.typography.body.xs.copyWith(
                            fontFamily: 'monospace',
                            fontWeight: FontWeight.w500,
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                      if (tool.readOnlyHint == false ||
                          tool.destructiveHint == true) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.softCard,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusXs,
                            ),
                          ),
                          child: Text(
                            '写入',
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 10.5,
                              color: tokens.textSecondary,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (tool.description != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      tool.description!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }

    return StageScrollBody(
      key: Key('shell.mcps.detail.${item.id}'),
      controller: widget.scrollController,
      children: [
        // Top bar: Back + Overflow menu
        Row(
          children: [
            FButton(
              key: const Key('shell.mcps.detail.back'),
              variant: FButtonVariant.ghost,
              size: FButtonSizeVariant.xs,
              mainAxisSize: MainAxisSize.min,
              onPress: _handleBack,
              prefix: const Icon(FLucideIcons.chevronLeft, size: 14),
              child: const Text('MCP 工具'),
            ),
            const Spacer(),
            if (widget.isAdmin)
              FPopoverMenu(
                menuAnchor: Alignment.topRight,
                childAnchor: Alignment.bottomRight,
                spacing: const FPortalSpacing(4),
                divider: FItemDivider.none,
                menuBuilder: (menuContext, controller, _) => [
                  FItemGroup(
                    divider: FItemDivider.none,
                    children: [
                      FItem(
                        key: const Key('shell.mcps.detail.test'),
                        prefix: const Icon(FLucideIcons.plug, size: 14),
                        title: const Text('测试连接'),
                        onPress: () {
                          controller.hide();
                          setState(() => _testedHere = true);
                          widget.onTest();
                        },
                      ),
                      FItem(
                        key: const Key('shell.mcps.detail.refresh'),
                        prefix: const Icon(FLucideIcons.refreshCw, size: 14),
                        title: const Text('刷新工具列表'),
                        onPress: () {
                          controller.hide();
                          widget.onRefreshTools();
                        },
                      ),
                      FItem(
                        key: const Key('shell.mcps.detail.delete'),
                        variant: FItemVariant.destructive,
                        prefix: const Icon(FLucideIcons.trash2, size: 14),
                        title: const Text('删除服务'),
                        onPress: () {
                          controller.hide();
                          widget.onDelete();
                        },
                      ),
                    ],
                  ),
                ],
                builder: (ctx, controller, _) => AppIconButton(
                  key: const Key('shell.mcps.detail.moreMenu'),
                  semanticLabel: '更多操作',
                  variant: FButtonVariant.ghost,
                  size: FButtonSizeVariant.xs,
                  onPress: controller.toggle,
                  child: const Icon(FLucideIcons.ellipsis, size: 16),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),

        // Hero card
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: tokens.elevated,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: tokens.softCard,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
                ),
                alignment: Alignment.center,
                child: Icon(
                  mcpTransportIcon(item),
                  size: 19,
                  color: item.enabled
                      ? tokens.textPrimary
                      : tokens.textTertiary,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SemanticHeading(
                      level: 2,
                      child: Text(
                        item.name,
                        style: theme.typography.body.md.copyWith(
                          fontWeight: FontWeight.w600,
                          color: tokens.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [
                        mcpAccessLabel(item),
                        toolCount > 0 ? '$toolCount 个工具' : '暂未同步工具',
                        item.transport == 'http' ? 'HTTP' : 'stdio',
                      ].join(' · '),
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textTertiary,
                      ),
                    ),
                    if (endpoint.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(
                        endpoint,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.typography.body.xs.copyWith(
                          fontFamily: 'monospace',
                          color: tokens.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Transform.scale(
                scale: 0.72,
                alignment: Alignment.centerRight,
                child: FSwitch(
                  key: const Key('shell.mcps.detail.toggle'),
                  semanticsLabel: '启用 ${item.name}',
                  value: item.enabled,
                  onChange: widget.isAdmin && !widget.isBusy
                      ? widget.onToggleEnabled
                      : null,
                ),
              ),
            ],
          ),
        ),

        // Inline save error banner directly below hero card
        if (widget.saveError != null && widget.saveError!.isNotEmpty) ...[
          const SizedBox(height: 12),
          InlineErrorBanner(
            key: const Key('shell.mcps.detail.saveErrorBanner'),
            message: widget.saveError!,
            onRetry: !widget.isAdmin
                ? null
                : switch (widget.saveErrorAction) {
                    'integration.save' => _handleSave,
                    'integration.sync' => widget.onRefreshTools,
                    _ => null,
                  },
            retryDisabled: widget.isBusy,
            retryKey: const Key('shell.mcps.detail.saveError.retry'),
            onDismiss: widget.onClearSaveError,
            dismissKey: const Key('shell.mcps.detail.saveError.dismiss'),
          ),
        ],

        // Error banner (only when enabled & error)
        if (showErrorBanner) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: tokens.dangerSurface,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  status.lastError ?? '服务连接异常。',
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.dangerText,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                if (widget.isAdmin) ...[
                  const SizedBox(height: 8),
                  FButton(
                    key: const Key('shell.mcps.detail.reconnect'),
                    variant: FButtonVariant.outline,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: widget.isBusy ? null : widget.onRefreshTools,
                    child: const Text('重新连接'),
                  ),
                ],
              ],
            ),
          ),
        ],

        // Discovered tools card
        if (tools.isNotEmpty || toolCount > 0) ...[
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: tokens.elevated,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Text(
                      '可用工具',
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.softCard,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusLg,
                        ),
                      ),
                      child: Text(
                        '$toolCount',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: tokens.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (tools.isEmpty)
                  Text(
                    '已发现 $toolCount 个工具，点击右上角「刷新工具列表」查看详情。',
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textTertiary,
                    ),
                  )
                else ...[
                  for (var i = 0; i < headTools.length; i++) ...[
                    if (i > 0) const AppDivider(),
                    buildToolRow(headTools[i]),
                  ],
                  if (hasToolsOverflow) ...[
                    AnimatedDisclosure(
                      expanded: _toolsExpanded,
                      builder: (_) => Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final tool in tailTools) ...[
                            const AppDivider(),
                            buildToolRow(tool),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FButton(
                        key: const Key('shell.mcps.detail.toolsToggle'),
                        variant: FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () =>
                            setState(() => _toolsExpanded = !_toolsExpanded),
                        child: Text(
                          _toolsExpanded
                              ? '收起工具列表'
                              : '展开全部 ${tools.length} 个工具',
                        ),
                      ),
                    ),
                  ],
                ],
              ],
            ),
          ),
        ],

        // Inline settings card
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: tokens.elevated,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '设置',
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                  color: tokens.textPrimary,
                ),
              ),
              const SizedBox(height: 12),
              if (_formError != null) ...[
                Container(
                  padding: const EdgeInsets.all(10),
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: tokens.dangerSurface,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                  ),
                  child: Text(
                    _formError!,
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.dangerText,
                    ),
                  ),
                ),
              ],
              FTextField(
                key: const Key('shell.mcps.detail.name'),
                control: FTextFieldControl.managed(controller: _nameCtrl),
                label: const Text('显示名称'),
                hint: '例如：GitLab (gitlab.example.com)',
              ),
              const SizedBox(height: 12),
              FSelect<String>(
                key: const Key('shell.mcps.detail.transport'),
                label: const Text('连接方式'),
                items: const {'本地命令 (stdio)': 'stdio', '远程服务 (HTTP)': 'http'},
                control: FSelectControl.lifted(
                  value: _transport,
                  onChange: (v) {
                    if (v != null) setState(() => _transport = v);
                  },
                ),
              ),
              const SizedBox(height: 12),
              FSelect<String>(
                key: const Key('shell.mcps.detail.accessMode'),
                label: const Text('工具权限'),
                description: Text(
                  _accessMode == 'read_only'
                      ? '只读模式会拦截写入类工具调用。'
                      : '读写模式允许已授权角色直接调用写入工具。',
                ),
                items: const {'只读（推荐）': 'read_only', '读写': 'read_write'},
                control: FSelectControl.lifted(
                  value: _accessMode,
                  onChange: (v) {
                    if (v != null) setState(() => _accessMode = v);
                  },
                ),
              ),
              const SizedBox(height: 12),
              if (isStdio) ...[
                FTextField(
                  key: const Key('shell.mcps.detail.command'),
                  control: FTextFieldControl.managed(controller: _commandCtrl),
                  label: const Text('启动命令'),
                  hint: '/opt/homebrew/bin/glab',
                ),
                const SizedBox(height: 12),
                FTextField(
                  key: const Key('shell.mcps.detail.args'),
                  control: FTextFieldControl.managed(controller: _argsCtrl),
                  label: const Text('启动参数'),
                  hint: 'mcp serve',
                ),
              ] else
                FTextField(
                  key: const Key('shell.mcps.detail.url'),
                  control: FTextFieldControl.managed(controller: _urlCtrl),
                  label: const Text('服务地址 URL'),
                  hint: 'https://mcp.example.com/mcp',
                ),
              const SizedBox(height: 14),
              const AppDivider(),
              const SizedBox(height: 12),
              McpKvEditorSection(
                keyPrefix: 'shell.mcps.detail',
                title: kvTitle,
                isStdio: isStdio,
                rows: kvRows,
                onAdd: () => _addKvRow(kvRows),
                onRemove: (i) => _removeKvRow(kvRows, i, kvPrefix),
              ),
              const SizedBox(height: 12),
              const AppDivider(),
              const SizedBox(height: 4),
              McpAdvancedSettingsSection(
                keyPrefix: 'shell.mcps.detail',
                expanded: _advancedOpen,
                onToggle: () => setState(() => _advancedOpen = !_advancedOpen),
                allowedToolsCtrl: _allowedToolsCtrl,
                blockedToolsCtrl: _blockedToolsCtrl,
                timeoutCtrl: _timeoutCtrl,
                onFieldChanged: () => setState(() {}),
                wrapInSoftCard: false,
                fieldSpacing: 12,
                includeFieldKeys: true,
              ),

              if (testRes != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: testRes.ok
                        ? tokens.statusSuccess.withValues(alpha: 0.10)
                        : tokens.dangerSurface,
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusSm,
                    ),
                  ),
                  child: Text(
                    testRes.summary,
                    style: theme.typography.body.xs.copyWith(
                      color: testRes.ok
                          ? tokens.statusSuccess
                          : tokens.dangerText,
                    ),
                  ),
                ),
              ],

              if (widget.isAdmin) ...[
                const SizedBox(height: 14),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    FButton(
                      key: const Key('shell.mcps.detail.testButton'),
                      variant: FButtonVariant.outline,
                      size: FButtonSizeVariant.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPress: widget.isBusy || isTesting
                          ? null
                          : () {
                              setState(() => _testedHere = true);
                              widget.onTest();
                            },
                      child: Text(isTesting ? '测试中…' : '测试连接'),
                    ),
                    const SizedBox(width: 8),
                    FButton(
                      key: const Key('shell.integrations.editor.save'),
                      variant: FButtonVariant.primary,
                      size: FButtonSizeVariant.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPress: widget.isBusy ? null : _handleSave,
                      child: Text(widget.isBusy ? '保存中…' : '保存设置'),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),

        if (widget.watches.isNotEmpty) ...[
          const SizedBox(height: 12),
          WatchesSummaryCard(watches: widget.watches, isAdmin: widget.isAdmin),
        ],
      ],
    );
  }
}

class _McpFormSnapshot {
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

  const _McpFormSnapshot({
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
      other is _McpFormSnapshot &&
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
