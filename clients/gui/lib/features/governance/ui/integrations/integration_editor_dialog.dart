import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../state/governance_bloc.dart';
import '../shared/governance_editor_dialog.dart';
import '../shared/governance_unsaved_guard.dart';
import 'mcp_form_controller.dart';
import 'mcp_form_sections.dart';
import '../../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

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
    title: existing != null ? '编辑 MCP 服务' : '添加 MCP 服务',
    showDefaultHeader: false,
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
  final _form = McpFormController();

  bool _enabled = true;
  bool _idManuallyEdited = false;
  bool _settingIdProgrammatically = false;
  bool _testedInDialog = false;
  String? _formError;
  late _IntegrationFormSnapshot _baselineSnapshot;
  GovernanceEditorDirtyRegistry? _dirtyRegistry;

  bool _checkDirty() => _isDirty;

  bool get _isEditing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    if (e != null) {
      _idManuallyEdited = true;
      _idCtrl.text = e.id;
      _enabled = e.enabled;
      _form.loadFromIntegration(e);
    }
    _baselineSnapshot = _currentSnapshot();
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
        title: '放弃未保存的 MCP 服务修改？',
        description: '当前 MCP 服务配置有尚未保存的更改，关闭后将丢失。',
      );
    }
  }

  _IntegrationFormSnapshot _currentSnapshot() {
    return _IntegrationFormSnapshot(
      id: _idCtrl.text.trim(),
      enabled: _enabled,
      mcp: _form.snapshot(),
    );
  }

  bool get _isDirty => _currentSnapshot() != _baselineSnapshot;

  @override
  void dispose() {
    _dirtyRegistry?.unregister(_checkDirty);
    _idCtrl.dispose();
    _form.dispose();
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
    if (!RegExp(r'^[a-z0-9][a-z0-9._-]{0,62}$').hasMatch(id)) {
      setState(() => _formError = 'ID 须以小写字母或数字开头，仅含 a-z、0-9、.、_、-');
      return null;
    }
    final result = _form.validateAndBuildSettings();
    if (result.error != null) {
      setState(() => _formError = result.error);
      return null;
    }

    setState(() => _formError = null);
    return (
      integration: IntegrationView(
        id: id,
        kind: 'mcp',
        name: result.name!,
        enabled: _enabled,
        settings: result.settings!,
        secretStatus: widget.existing?.secretStatus ?? const {},
      ),
      clearSecrets: result.clearSecrets,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final existing = widget.existing;
    final isStdio = _form.isStdio;
    final kvRows = _form.activeKvRows;
    final kvPrefix = _form.activeKvPrefix;
    final kvTitle = _form.activeKvTitle;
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
                        SemanticHeading(
                          level: 2,
                          child: Text(
                            _isEditing ? '编辑 MCP 服务' : '添加 MCP 服务',
                            style: theme.typography.body.md.copyWith(
                              fontWeight: FontWeight.w600,
                              color: tokens.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        if (_isEditing && existing != null)
                          Text(
                            existing.id,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: buildMonoTextStyle(
                              base: theme.typography.body.xs,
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
                    child: SaSwitch(
                      key: const Key('shell.integrations.editor.enabled'),
                      semanticLabel: '启用 MCP 集成',
                      value: _enabled,
                      onChanged: (v) => setState(() => _enabled = v),
                    ),
                  ),
                  const SizedBox(width: 6),
                  AppIconButton(
                    key: const Key('shell.integrations.editor.close'),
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
                              controller: _form.nameCtrl,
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
                                child: SaSelect<String>(
                                  key: const Key(
                                    'shell.integrations.editor.transport',
                                  ),
                                  labelWidget: const Text('连接方式'),
                                  options: [
                                    for (final entry in (const {
                                      '本地命令 (stdio)': 'stdio',
                                      '远程服务 (HTTP)': 'http',
                                    }).entries)
                                      SaSelectOption<String>(
                                        value: entry.value,
                                        label: entry.key,
                                      ),
                                  ],
                                  value: _form.transport,
                                  onChangedNullable: (v) {
                                    if (v != null) {
                                      setState(() => _form.transport = v);
                                    }
                                  },
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: SaSelect<String>(
                                  key: const Key(
                                    'shell.integrations.editor.accessMode',
                                  ),
                                  labelWidget: const Text('工具权限'),
                                  options: [
                                    for (final entry in (const {
                                      '只读（推荐）': 'read_only',
                                      '读写': 'read_write',
                                    }).entries)
                                      SaSelectOption<String>(
                                        value: entry.value,
                                        label: entry.key,
                                      ),
                                  ],
                                  value: _form.accessMode,
                                  onChangedNullable: (v) {
                                    if (v != null) {
                                      setState(() => _form.accessMode = v);
                                    }
                                  },
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _form.accessMode == 'read_only'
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
                                      controller: _form.commandCtrl,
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
                                      controller: _form.argsCtrl,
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
                                controller: _form.urlCtrl,
                              ),
                              label: const Text('服务地址 URL'),
                              hint: 'https://mcp.example.com/mcp',
                            ),
                          const SizedBox(height: 14),
                          const AppDivider(),
                          const SizedBox(height: 12),
                          McpKvEditorSection(
                            keyPrefix: 'shell.integrations.editor',
                            title: kvTitle,
                            isStdio: isStdio,
                            rows: kvRows,
                            onAdd: () => setState(() => _form.addKvRow(kvRows)),
                            onRemove: (i) => setState(
                              () => _form.removeKvRow(kvRows, i, kvPrefix),
                            ),
                            subtitleFontSize: 11,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),

                    // Collapsible advanced settings
                    McpAdvancedSettingsSection(
                      keyPrefix: 'shell.integrations.editor',
                      expanded: _form.advancedOpen,
                      onToggle: () => setState(
                        () => _form.advancedOpen = !_form.advancedOpen,
                      ),
                      allowedToolsCtrl: _form.allowedToolsCtrl,
                      blockedToolsCtrl: _form.blockedToolsCtrl,
                      timeoutCtrl: _form.timeoutCtrl,
                      onFieldChanged: () => setState(() {}),
                      wrapInSoftCard: true,
                      fieldSpacing: 10,
                      timeoutWidth: 180,
                      includeFieldKeys: false,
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
                          ? tokens.statusSuccessSurface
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

class _IntegrationFormSnapshot {
  final String id;
  final bool enabled;
  final McpFormSnapshot mcp;

  const _IntegrationFormSnapshot({
    required this.id,
    required this.enabled,
    required this.mcp,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _IntegrationFormSnapshot &&
          id == other.id &&
          enabled == other.enabled &&
          mcp == other.mcp;

  @override
  int get hashCode => Object.hash(id, enabled, mcp);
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
