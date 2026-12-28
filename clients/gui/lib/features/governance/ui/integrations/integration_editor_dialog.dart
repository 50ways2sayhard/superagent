import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../state/governance_bloc.dart';
import '../executors/executor_editor_card.dart';
import '../shared/governance_editor_dialog.dart';
import 'mcp_form_helpers.dart';

/// Opens the modal dialog for creating or editing an MCP integration.
/// Automatically dismisses when `GovernanceState.saveSuccessNonce` advances
/// after a save, and stays open on validation or server errors so user edits
/// (including secrets and command inputs) are preserved.
Future<void> showIntegrationEditorDialog(
  BuildContext context, {
  IntegrationView? existing,
}) {
  return showGovernanceEditorDialog(
    context,
    dialogKey: const Key('shell.integrations.editor.dialog'),
    minWidth: 520,
    maxWidth: 620,
    scrollable: false,
    builder: (dialogCtx, conn, gov, onCancel, markAwaitingSave) =>
        _IntegrationEditorDialog(
          existing: existing,
          gov: gov,
          onCancel: onCancel,
          onSubmit: (integration, clearSecrets) {
            if (!markAwaitingSave(
              action: 'integration.save',
              targetId: integration.id,
            )) {
              return;
            }
            dialogCtx.read<GovernanceBloc>().add(
              GovernanceIntegrationSaved(
                integration: integration,
                renameFrom: existing != null && existing.id != integration.id
                    ? existing.id
                    : null,
                clearSecrets: clearSecrets,
              ),
            );
          },
        ),
  );
}

class _IntegrationEditorDialog extends StatefulWidget {
  final IntegrationView? existing;
  final GovernanceState gov;
  final VoidCallback onCancel;
  final void Function(IntegrationView integration, List<String> clearSecrets)
  onSubmit;

  const _IntegrationEditorDialog({
    this.existing,
    required this.gov,
    required this.onCancel,
    required this.onSubmit,
  });

  @override
  State<_IntegrationEditorDialog> createState() =>
      _IntegrationEditorDialogState();
}

class _IntegrationEditorDialogState extends State<_IntegrationEditorDialog> {
  final _idCtrl = TextEditingController();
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

  bool _enabled = true;
  String _transport = 'stdio';
  String _accessMode = 'read_only';
  bool _advancedOpen = false;
  bool _idManuallyEdited = false;
  bool _settingIdProgrammatically = false;
  bool _testedInDialog = false;
  String? _formError;

  bool get _isEditing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    if (e == null) return;
    _idManuallyEdited = true;
    _idCtrl.text = e.id;
    _nameCtrl.text = e.name;
    _enabled = e.enabled;
    final s = e.settings;
    _transport = e.transport;
    _accessMode = e.accessMode;
    _commandCtrl.text = (s['command'] as String?) ?? '';
    final args = (s['args'] as List<dynamic>? ?? const [])
        .map((x) => x.toString())
        .toList();
    _argsCtrl.text = formatExecutorArgs(args);
    _urlCtrl.text = (s['url'] as String?) ?? '';
    final allowed = s['allowedTools'] as List<dynamic>? ?? const [];
    _allowedToolsCtrl.text = allowed.map((x) => x.toString()).join(', ');
    final blocked = s['blockedTools'] as List<dynamic>? ?? const [];
    _blockedToolsCtrl.text = blocked.map((x) => x.toString()).join(', ');
    final timeout = s['timeoutMs'];
    if (timeout is num) _timeoutCtrl.text = '${timeout.toInt()}';
    populateMcpKvRows(_envRows, 'env', e);
    populateMcpKvRows(_headerRows, 'headers', e);
  }

  @override
  void dispose() {
    _idCtrl.dispose();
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

  String _slugifyName(String raw) {
    final cleaned = raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9._-]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    if (cleaned.isEmpty) return '';
    return cleaned.length > 62 ? cleaned.substring(0, 62) : cleaned;
  }

  void _onNameChanged(String value) {
    if (_isEditing || _idManuallyEdited) return;
    final slug = _slugifyName(value);
    _settingIdProgrammatically = true;
    _idCtrl.text = slug;
    _settingIdProgrammatically = false;
  }

  void _onIdChanged(String value) {
    if (!_settingIdProgrammatically && !_isEditing) {
      _idManuallyEdited = value.trim().isNotEmpty;
    }
  }

  ({IntegrationView integration, List<String> clearSecrets})? _buildDraft() {
    final id = _idCtrl.text.trim().toLowerCase();
    final name = _nameCtrl.text.trim();
    if (!RegExp(r'^[a-z0-9][a-z0-9._-]{0,62}$').hasMatch(id)) {
      setState(() => _formError = 'ID 须以小写字母或数字开头，仅含 a-z、0-9、.、_、-');
      return null;
    }
    if (name.isEmpty) {
      setState(() => _formError = '请填写显示名称');
      return null;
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
        return null;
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
        return null;
      }
      settings['url'] = url;
      final kv = collectMcpKv(_headerRows, 'headers', _clearSecrets);
      if (kv.values.isNotEmpty) settings['headers'] = kv.values;
      effectiveClears.addAll(kv.clears);
    }

    setState(() => _formError = null);
    return (
      integration: IntegrationView(
        id: id,
        kind: 'mcp',
        name: name,
        enabled: _enabled,
        settings: settings,
        secretStatus: widget.existing?.secretStatus ?? const {},
      ),
      clearSecrets: effectiveClears.toList()..sort(),
    );
  }

  void _addKvRow(List<McpKvRow> rows) {
    setState(() {
      rows.add(McpKvRow());
    });
  }

  void _removeKvRow(List<McpKvRow> rows, int index, String prefix) {
    late final McpKvRow removed;
    setState(() {
      removed = removeMcpKvRow(rows, index, prefix, _clearSecrets);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => removed.dispose());
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final existing = widget.existing;
    final isStdio = _transport == 'stdio';
    final kvRows = isStdio ? _envRows : _headerRows;
    final kvPrefix = isStdio ? 'env' : 'headers';
    final kvTitle = isStdio ? '环境变量' : '请求头';
    final gov = widget.gov;
    final isSaving = gov.isSaving;
    final errorText = _formError ?? gov.saveError;
    final testRes = _testedInDialog ? gov.lastIntegrationTestResult : null;
    final isTesting = gov.testingIntegrationId != null;

    return Material(
      type: MaterialType.transparency,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: responsiveDialogMaxHeight(context, maxHeight: 740),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Fixed Header
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 16, 14),
              child: Row(
                children: [
                  Container(
                    width: 34,
                    height: 34,
                    decoration: BoxDecoration(
                      color: tokens.softCard,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusSm,
                      ),
                    ),
                    child: Icon(
                      isStdio ? FLucideIcons.terminal : FLucideIcons.globe,
                      size: 16,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isEditing ? '编辑 MCP 服务' : '添加 MCP 服务',
                          style: theme.typography.body.md.copyWith(
                            fontWeight: FontWeight.w600,
                            color: tokens.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 2),
                        if (_isEditing && existing != null)
                          Text(
                            existing.id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.typography.body.xs.copyWith(
                              fontFamily: 'monospace',
                              color: tokens.textTertiary,
                            ),
                          )
                        else
                          Text(
                            '连接本地命令或远程 HTTP MCP 工具服务',
                            style: theme.typography.body.xs.copyWith(
                              color: tokens.textTertiary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Transform.scale(
                    scale: 0.72,
                    alignment: Alignment.centerRight,
                    child: FSwitch(
                      key: const Key('shell.integrations.editor.enabled'),
                      value: _enabled,
                      onChange: (v) => setState(() => _enabled = v),
                    ),
                  ),
                  const SizedBox(width: 6),
                  AppIconButton(
                    semanticLabel: '关闭',
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    onPress: isSaving ? null : widget.onCancel,
                    child: const Icon(FLucideIcons.x, size: 15),
                  ),
                ],
              ),
            ),
            const AppDivider(),

            // Scrollable Body
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _SectionLabel('基本信息'),
                    const SizedBox(height: 8),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          flex: 6,
                          child: FTextField(
                            key: const Key('shell.integrations.editor.name'),
                            control: FTextFieldControl.managed(
                              controller: _nameCtrl,
                              onChange: (v) => _onNameChanged(v.text),
                            ),
                            label: const Text('显示名称'),
                            hint: '例如：GitLab (gitlab.example.com)',
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          flex: 5,
                          child: FTextField(
                            key: const Key('shell.integrations.editor.id'),
                            enabled: !_isEditing,
                            control: FTextFieldControl.managed(
                              controller: _idCtrl,
                              onChange: (v) => _onIdChanged(v.text),
                            ),
                            label: const Text('ID'),
                            hint: '例如：gitlab-selfhosted',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),

                    _SectionLabel('连接配置'),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: tokens.card,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusMd,
                        ),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: FSelect<String>(
                                  key: const Key(
                                    'shell.integrations.editor.transport',
                                  ),
                                  label: const Text('连接方式'),
                                  items: const {
                                    '本地命令 (stdio)': 'stdio',
                                    '远程服务 (HTTP)': 'http',
                                  },
                                  control: FSelectControl.lifted(
                                    value: _transport,
                                    onChange: (v) {
                                      if (v != null) {
                                        setState(() => _transport = v);
                                      }
                                    },
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: FSelect<String>(
                                  key: const Key(
                                    'shell.integrations.editor.accessMode',
                                  ),
                                  label: const Text('工具权限'),
                                  items: const {
                                    '只读（推荐）': 'read_only',
                                    '读写': 'read_write',
                                  },
                                  control: FSelectControl.lifted(
                                    value: _accessMode,
                                    onChange: (v) {
                                      if (v != null) {
                                        setState(() => _accessMode = v);
                                      }
                                    },
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _accessMode == 'read_only'
                                ? '只读模式会拦截写入类工具调用。'
                                : '读写模式允许已授权角色直接调用写入工具。',
                            style: theme.typography.body.xs.copyWith(
                              color: tokens.textTertiary,
                              fontSize: 11.5,
                            ),
                          ),
                          const SizedBox(height: 14),
                          if (isStdio)
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  flex: 5,
                                  child: FTextField(
                                    key: const Key(
                                      'shell.integrations.editor.command',
                                    ),
                                    control: FTextFieldControl.managed(
                                      controller: _commandCtrl,
                                    ),
                                    label: const Text('启动命令'),
                                    hint: '/opt/homebrew/bin/glab',
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  flex: 5,
                                  child: FTextField(
                                    key: const Key(
                                      'shell.integrations.editor.args',
                                    ),
                                    control: FTextFieldControl.managed(
                                      controller: _argsCtrl,
                                    ),
                                    label: const Text('启动参数'),
                                    hint: 'mcp serve',
                                  ),
                                ),
                              ],
                            )
                          else
                            FTextField(
                              key: const Key('shell.integrations.editor.url'),
                              control: FTextFieldControl.managed(
                                controller: _urlCtrl,
                              ),
                              label: const Text('服务地址 URL'),
                              hint: 'https://mcp.example.com/mcp',
                            ),
                          const SizedBox(height: 14),
                          const AppDivider(),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Text(
                                kvTitle,
                                style: theme.typography.body.sm.copyWith(
                                  fontWeight: FontWeight.w500,
                                  color: tokens.textPrimary,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '已保存值留空保持不变',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.typography.body.xs.copyWith(
                                    color: tokens.textTertiary,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                              FButton(
                                key: const Key(
                                  'shell.integrations.editor.addKv',
                                ),
                                variant: FButtonVariant.outline,
                                size: FButtonSizeVariant.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPress: () => _addKvRow(kvRows),
                                prefix: const Icon(FLucideIcons.plus, size: 11),
                                child: const Text('添加'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (kvRows.isEmpty)
                            Text(
                              isStdio
                                  ? '暂无环境变量，按需点击右上角「添加」。'
                                  : '暂无请求头，按需点击右上角「添加」。',
                              style: theme.typography.body.xs.copyWith(
                                color: tokens.textTertiary,
                              ),
                            )
                          else
                            for (var i = 0; i < kvRows.length; i++) ...[
                              () {
                                final row = kvRows[i];
                                final savedHint = row.originalSavedKey != null
                                    ? '已保存 (${row.hint ?? '••••'})，留空不变'
                                    : '值';
                                return Padding(
                                  padding: EdgeInsets.only(
                                    bottom: i == kvRows.length - 1 ? 0 : 8,
                                  ),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      Expanded(
                                        flex: 4,
                                        child: FTextField(
                                          key: Key(
                                            'shell.integrations.editor.kvKey.$i',
                                          ),
                                          control: FTextFieldControl.managed(
                                            controller: row.keyCtrl,
                                          ),
                                          hint: isStdio
                                              ? 'GITLAB_HOST'
                                              : 'Authorization',
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        flex: 5,
                                        child: FTextField(
                                          key: Key(
                                            'shell.integrations.editor.kvVal.$i',
                                          ),
                                          control: FTextFieldControl.managed(
                                            controller: row.valueCtrl,
                                          ),
                                          hint: savedHint,
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      AppIconButton(
                                        key: Key(
                                          'shell.integrations.editor.kvRemove.$i',
                                        ),
                                        semanticLabel: '删除键值行',
                                        variant: FButtonVariant.ghost,
                                        size: FButtonSizeVariant.xs,
                                        onPress: () =>
                                            _removeKvRow(kvRows, i, kvPrefix),
                                        child: Icon(
                                          FLucideIcons.trash2,
                                          size: 13,
                                          color: tokens.textTertiary,
                                        ),
                                      ),
                                    ],
                                  ),
                                );
                              }(),
                            ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Collapsible advanced settings
                    Material(
                      type: MaterialType.transparency,
                      child: InkWell(
                        key: const Key(
                          'shell.integrations.editor.advancedToggle',
                        ),
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusSm,
                        ),
                        onTap: () =>
                            setState(() => _advancedOpen = !_advancedOpen),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              AnimatedDisclosureChevron(
                                expanded: _advancedOpen,
                                size: 14,
                                color: tokens.textTertiary,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  formatMcpAdvancedSummary(
                                    allowedToolsText: _allowedToolsCtrl.text,
                                    blockedToolsText: _blockedToolsCtrl.text,
                                    timeoutText: _timeoutCtrl.text,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.typography.body.xs.copyWith(
                                    fontWeight: FontWeight.w500,
                                    color: tokens.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    AnimatedDisclosure(
                      expanded: _advancedOpen,
                      builder: (_) => Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: tokens.softCard,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusMd,
                            ),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              FTextField(
                                control: FTextFieldControl.managed(
                                  controller: _allowedToolsCtrl,
                                  onChange: (_) => setState(() {}),
                                ),
                                label: const Text('允许工具白名单'),
                                hint: '留空允许全部；逗号分隔，支持 * 通配如 glab_mr_*',
                                maxLines: 2,
                              ),
                              const SizedBox(height: 10),
                              FTextField(
                                control: FTextFieldControl.managed(
                                  controller: _blockedToolsCtrl,
                                  onChange: (_) => setState(() {}),
                                ),
                                label: const Text('禁用工具黑名单'),
                                hint: '例如：delete_*',
                                maxLines: 1,
                              ),
                              const SizedBox(height: 10),
                              SizedBox(
                                width: 180,
                                child: FTextField(
                                  control: FTextFieldControl.managed(
                                    controller: _timeoutCtrl,
                                    onChange: (_) => setState(() {}),
                                  ),
                                  label: const Text('超时时间（毫秒）'),
                                  hint: '30000',
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Fixed Footer
            const AppDivider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (errorText != null) ...[
                    KeyedSubtree(
                      key: const Key('shell.integrations.editor.error'),
                      child: _StatusBanner(
                        icon: FLucideIcons.circleAlert,
                        text: errorText,
                        color: tokens.dangerText,
                        bg: tokens.dangerSurface,
                      ),
                    ),
                    const SizedBox(height: 10),
                  ] else if (testRes != null) ...[
                    _StatusBanner(
                      icon: testRes.ok
                          ? FLucideIcons.circleCheck
                          : FLucideIcons.circleAlert,
                      text: testRes.summary,
                      color: testRes.ok
                          ? tokens.statusSuccess
                          : tokens.dangerText,
                      bg: testRes.ok
                          ? tokens.statusSuccess.withValues(alpha: 0.1)
                          : tokens.dangerSurface,
                    ),
                    const SizedBox(height: 10),
                  ],
                  Row(
                    children: [
                      FButton(
                        key: const Key('shell.integrations.editor.test'),
                        variant: FButtonVariant.outline,
                        size: FButtonSizeVariant.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPress: (isTesting || isSaving)
                            ? null
                            : () {
                                final draft = _buildDraft();
                                if (draft == null) {
                                  return;
                                }
                                setState(() => _testedInDialog = true);
                                context.read<GovernanceBloc>().add(
                                  GovernanceIntegrationTested(
                                    id: _isEditing ? existing!.id : null,
                                    integration: draft.integration,
                                    clearSecrets: draft.clearSecrets,
                                  ),
                                );
                              },
                        prefix: const Icon(FLucideIcons.plug, size: 13),
                        child: Text(isTesting ? '测试中…' : '测试连接'),
                      ),
                      const Spacer(),
                      FButton(
                        key: const Key('shell.integrations.editor.cancel'),
                        variant: FButtonVariant.outline,
                        size: FButtonSizeVariant.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPress: isSaving ? null : widget.onCancel,
                        child: const Text('取消'),
                      ),
                      const SizedBox(width: 8),
                      FButton(
                        key: const Key('shell.integrations.editor.save'),
                        variant: FButtonVariant.primary,
                        size: FButtonSizeVariant.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPress: isSaving
                            ? null
                            : () {
                                final draft = _buildDraft();
                                if (draft == null) {
                                  return;
                                }
                                widget.onSubmit(
                                  draft.integration,
                                  draft.clearSecrets,
                                );
                              },
                        child: Text(isSaving ? '保存中…' : '保存'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;

  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: context.theme.typography.body.xs.copyWith(
        fontWeight: FontWeight.w600,
        color: context.visualTokens.textSecondary,
        letterSpacing: 0.2,
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  final IconData icon;
  final String text;
  final Color color;
  final Color bg;

  const _StatusBanner({
    required this.icon,
    required this.text,
    required this.color,
    required this.bg,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 14, color: color),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: context.theme.typography.body.xs.copyWith(color: color),
            ),
          ),
        ],
      ),
    );
  }
}
