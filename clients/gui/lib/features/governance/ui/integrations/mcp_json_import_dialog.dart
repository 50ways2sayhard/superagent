import 'dart:async';
import 'dart:convert';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../state/governance_bloc.dart';
import '../shared/governance_editor_dialog.dart';
import '../../../../core/platform/system_fonts.dart';

/// Opens the modal dialog for bulk-importing MCP servers from a standard
/// `mcpServers` JSON block (Claude Code / Cursor format).
Future<void> showMcpJsonImportDialog(
  BuildContext context, {
  VoidCallback? onImportSubmitted,
}) {
  return showGovernanceEditorDialog(
    context,
    title: '导入 MCP JSON',
    showDefaultHeader: false,
    dialogKey: const Key('shell.mcps.importJson.dialog'),
    minWidth: 520,
    maxWidth: 680,
    scrollable: false,
    builder: (dialogCtx, conn, gov, onCancel, markAwaitingSave) =>
        _McpJsonImportDialog(
          gov: gov,
          onCancel: onCancel,
          onCommit: (json, conflictMode) {
            if (!markAwaitingSave(action: 'integration.import')) {
              return;
            }
            onImportSubmitted?.call();
            dialogCtx.read<GovernanceBloc>().add(
              GovernanceMcpJsonImported(json: json, conflictMode: conflictMode),
            );
          },
        ),
  );
}

class _McpJsonImportDialog extends StatefulWidget {
  final GovernanceState gov;
  final VoidCallback onCancel;
  final void Function(String json, String conflictMode) onCommit;

  const _McpJsonImportDialog({
    required this.gov,
    required this.onCancel,
    required this.onCommit,
  });

  @override
  State<_McpJsonImportDialog> createState() => _McpJsonImportDialogState();
}

class _McpJsonImportDialogState extends State<_McpJsonImportDialog> {
  static const _sampleHint =
      '{\n'
      '  "mcpServers": {\n'
      '    "github": {\n'
      '      "command": "npx",\n'
      '      "args": ["-y", "@modelcontextprotocol/server-github"],\n'
      '      "env": { "GITHUB_TOKEN": "ghp_..." }\n'
      '    }\n'
      '  }\n'
      '}';

  final TextEditingController _jsonCtrl = TextEditingController();
  Timer? _debounceTimer;
  int _previewSeq = 0;
  String _lastTrimmedJson = '';

  String _conflictMode = 'skip';
  bool _isPreviewing = false;
  String? _syntaxError;
  String? _previewError;
  McpJsonImportResultView? _preview;
  String? _previewedJson;
  String? _previewedConflictMode;

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _jsonCtrl.dispose();
    super.dispose();
  }

  void _onJsonChanged(String raw) {
    final trimmed = raw.trim();
    if (trimmed == _lastTrimmedJson) return;
    _lastTrimmedJson = trimmed;
    _debounceTimer?.cancel();
    if (trimmed.isEmpty) {
      _previewSeq++;
      setState(() {
        _isPreviewing = false;
        _syntaxError = null;
        _previewError = null;
        _preview = null;
        _previewedJson = null;
        _previewedConflictMode = null;
      });
      return;
    }

    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<String, dynamic>) {
        _previewSeq++;
        setState(() {
          _isPreviewing = false;
          _syntaxError = 'JSON 根节点必须是对象（例如 { "mcpServers": { ... } }）';
          _previewError = null;
          _preview = null;
          _previewedJson = null;
          _previewedConflictMode = null;
        });
        return;
      }
    } on FormatException catch (e) {
      _previewSeq++;
      setState(() {
        _isPreviewing = false;
        _syntaxError = 'JSON 语法错误：${e.message}';
        _previewError = null;
        _preview = null;
        _previewedJson = null;
        _previewedConflictMode = null;
      });
      return;
    }

    _previewSeq++;
    setState(() {
      _isPreviewing = false;
      _syntaxError = null;
      _previewError = null;
    });

    _debounceTimer = Timer(const Duration(milliseconds: 220), () {
      if (!mounted) return;
      _runPreview(trimmed, _conflictMode);
    });
  }

  void _setConflictMode(String mode) {
    if (_conflictMode == mode) return;
    setState(() => _conflictMode = mode);
    final trimmed = _jsonCtrl.text.trim();
    if (trimmed.isNotEmpty && _syntaxError == null) {
      _debounceTimer?.cancel();
      _runPreview(trimmed, mode);
    }
  }

  Future<void> _runPreview(String jsonText, String conflictMode) async {
    final seq = ++_previewSeq;
    setState(() {
      _isPreviewing = true;
      _previewError = null;
    });
    try {
      final res = await context.read<GovernanceBloc>().previewMcpJsonImport(
        json: jsonText,
        conflictMode: conflictMode,
      );
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _isPreviewing = false;
        _preview = res;
        _previewedJson = jsonText;
        _previewedConflictMode = conflictMode;
        _previewError = null;
      });
    } catch (e) {
      if (!mounted || seq != _previewSeq) return;
      setState(() {
        _isPreviewing = false;
        _preview = null;
        _previewedJson = null;
        _previewedConflictMode = null;
        _previewError = formatHubError(e, fallbackPrefix: '解析预览失败');
      });
    }
  }

  bool get _canImport {
    if (widget.gov.isSaving || _isPreviewing) return false;
    if (_syntaxError != null || _previewError != null) return false;
    final preview = _preview;
    if (preview == null || !preview.valid) return false;
    final currentTrimmed = _jsonCtrl.text.trim();
    if (_previewedJson != currentTrimmed ||
        _previewedConflictMode != _conflictMode) {
      return false;
    }
    return preview.summary.actionableCount > 0;
  }

  String _primaryButtonLabel() {
    if (widget.gov.isSaving) return '导入中…';
    final count = _preview?.summary.actionableCount ?? 0;
    if (count > 0) return '导入 $count 个服务';
    return '导入服务';
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isSaving = widget.gov.isSaving;
    final preview = _preview;
    final entries = preview?.entries ?? const <McpJsonImportEntryView>[];
    final inlineError = _syntaxError ?? _previewError ?? widget.gov.saveError;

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
                      border: Border.all(color: tokens.borderSubtle),
                    ),
                    child: Icon(
                      FLucideIcons.terminal,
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
                            '导入 MCP JSON',
                            style: theme.typography.body.md.copyWith(
                              fontWeight: FontWeight.w600,
                              color: tokens.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '粘贴来自 Claude Code 或 Cursor 的标准 mcpServers JSON 配置',
                          style: theme.typography.body.xs.copyWith(
                            color: tokens.textTertiary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  AppIconButton(
                    key: const Key('shell.mcps.importJson.close'),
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
                    FTextField.multiline(
                      key: const Key('shell.mcps.importJson.input'),
                      enabled: !isSaving,
                      control: FTextFieldControl.managed(
                        controller: _jsonCtrl,
                        onChange: (v) => _onJsonChanged(v.text),
                      ),
                      label: const Text('MCP Servers JSON'),
                      hint: _sampleHint,
                      minLines: 7,
                      maxLines: 10,
                      style: () {
                        final monoStyle = buildMonoTextStyle();
                        return FTextFieldStyleDelta.delta(
                          contentTextStyle: .delta([
                            .all(
                              .delta(
                                fontFamily: monoStyle.fontFamily,
                                fontFamilyFallback:
                                    monoStyle.fontFamilyFallback,
                              ),
                            ),
                          ]),
                          hintTextStyle: .delta([
                            .all(
                              .delta(
                                fontFamily: monoStyle.fontFamily,
                                fontFamilyFallback:
                                    monoStyle.fontFamilyFallback,
                              ),
                            ),
                          ]),
                        );
                      }(),
                    ),
                    if (_syntaxError != null || _previewError != null) ...[
                      const SizedBox(height: 10),
                      _ImportAlertBanner(
                        key: const Key('shell.mcps.importJson.parseError'),
                        message: _syntaxError ?? _previewError!,
                      ),
                    ],
                    const SizedBox(height: 16),

                    // Preview header + Conflict mode segmented control
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 12,
                      runSpacing: 8,
                      children: [
                        Text(
                          _isPreviewing
                              ? '预览（解析中…）'
                              : preview != null
                              ? '预览（发现 ${preview.summary.total} 个服务）'
                              : '预览',
                          key: const Key('shell.mcps.importJson.previewTitle'),
                          style: theme.typography.body.sm.copyWith(
                            fontWeight: FontWeight.w600,
                            color: tokens.textPrimary,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            color: tokens.softCard,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusSm,
                            ),
                            border: Border.all(color: tokens.borderSubtle),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FButton(
                                key: const Key(
                                  'shell.mcps.importJson.mode.skip',
                                ),
                                variant: _conflictMode == 'skip'
                                    ? FButtonVariant.secondary
                                    : FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPress: isSaving
                                    ? null
                                    : () => _setConflictMode('skip'),
                                child: const Text('跳过已存在'),
                              ),
                              const SizedBox(width: 2),
                              FButton(
                                key: const Key(
                                  'shell.mcps.importJson.mode.overwrite',
                                ),
                                variant: _conflictMode == 'overwrite'
                                    ? FButtonVariant.secondary
                                    : FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                mainAxisSize: MainAxisSize.min,
                                onPress: isSaving
                                    ? null
                                    : () => _setConflictMode('overwrite'),
                                child: const Text('覆盖已存在'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),

                    // Preview list
                    Container(
                      key: const Key('shell.mcps.importJson.previewList'),
                      decoration: BoxDecoration(
                        color: tokens.elevated,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusMd,
                        ),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: entries.isEmpty
                          ? Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 16,
                                vertical: 20,
                              ),
                              child: Text(
                                _isPreviewing
                                    ? '正在解析配置并检查冲突…'
                                    : '粘贴 JSON 后将在此显示解析结果、传输协议、脱敏密钥键名与冲突状态。',
                                style: theme.typography.body.xs.copyWith(
                                  color: tokens.textTertiary,
                                ),
                              ),
                            )
                          : Column(
                              children: [
                                for (var i = 0; i < entries.length; i++) ...[
                                  if (i > 0) const AppDivider(),
                                  _PreviewEntryRow(entry: entries[i]),
                                ],
                              ],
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
                  if (inlineError != null &&
                      _syntaxError == null &&
                      _previewError == null) ...[
                    _ImportAlertBanner(
                      key: const Key('shell.mcps.importJson.error'),
                      message: inlineError,
                    ),
                    const SizedBox(height: 10),
                  ],
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 10,
                    children: [
                      Text(
                        '导入后密钥自动脱敏，默认权限为只读。',
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.textTertiary,
                        ),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          FButton(
                            key: const Key('shell.mcps.importJson.cancel'),
                            variant: FButtonVariant.outline,
                            size: FButtonSizeVariant.sm,
                            mainAxisSize: MainAxisSize.min,
                            onPress: isSaving ? null : widget.onCancel,
                            child: const Text('取消'),
                          ),
                          const SizedBox(width: 8),
                          FButton(
                            key: const Key('shell.mcps.importJson.submit'),
                            variant: FButtonVariant.primary,
                            size: FButtonSizeVariant.sm,
                            mainAxisSize: MainAxisSize.min,
                            onPress: _canImport
                                ? () => widget.onCommit(
                                    _previewedJson!,
                                    _previewedConflictMode!,
                                  )
                                : null,
                            child: Text(_primaryButtonLabel()),
                          ),
                        ],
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

class _PreviewEntryRow extends StatelessWidget {
  final McpJsonImportEntryView entry;

  const _PreviewEntryRow({required this.entry});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final transportLabel = entry.transport == null
        ? null
        : entry.isFromSse
        ? 'http (来自 sse)'
        : entry.transport!;

    final (
      String badgeText,
      Color badgeBg,
      Color badgeFg,
    ) = switch (entry.action) {
      'create' => ('新增', tokens.statusSuccessSurface, tokens.statusSuccess),
      'overwrite' => (
        '已存在 · 将覆盖',
        tokens.statusWarningSurface,
        tokens.statusWarning,
      ),
      'skip' => (
        '已存在 · 将跳过',
        tokens.statusWarningSurface,
        tokens.statusWarning,
      ),
      _ => ('无效', tokens.dangerSurface, tokens.dangerText),
    };

    return Padding(
      key: Key(
        'shell.mcps.importJson.row.${entry.id.isNotEmpty ? entry.id : entry.sourceKey}',
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      entry.id.isNotEmpty ? entry.id : entry.sourceKey,
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    if (transportLabel != null)
                      _MetaChip(label: transportLabel, bordered: true),
                    if (entry.envKeys.isNotEmpty)
                      _MetaChip(label: 'Env: ${entry.envKeys.join(', ')}'),
                    if (entry.headerKeys.isNotEmpty)
                      _MetaChip(
                        label: 'Header: ${entry.headerKeys.join(', ')}',
                      ),
                  ],
                ),
                if (entry.endpoint.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    entry.endpoint,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: buildMonoTextStyle(
                      base: theme.typography.body.xs,
                      color: tokens.textSecondary,
                    ),
                  ),
                ],
                if (entry.error != null && entry.error!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    entry.error!,
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.dangerText,
                    ),
                  ),
                ] else if (entry.notices.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    entry.notices.join(' · '),
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: badgeBg,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
            ),
            child: Text(
              badgeText,
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w500,
                color: badgeFg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  final String label;
  final bool bordered;

  const _MetaChip({required this.label, this.bordered = false});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: tokens.softCard,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        border: bordered ? Border.all(color: tokens.borderSubtle) : null,
      ),
      child: Text(
        label,
        style: theme.typography.body.xs.copyWith(
          fontSize: 11,
          color: tokens.textSecondary,
        ),
      ),
    );
  }
}

class _ImportAlertBanner extends StatelessWidget {
  final String message;

  const _ImportAlertBanner({super.key, required this.message});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: tokens.dangerSurface,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(
              FLucideIcons.circleAlert,
              size: 14,
              color: tokens.dangerText,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: context.theme.typography.body.xs.copyWith(
                color: tokens.dangerText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
