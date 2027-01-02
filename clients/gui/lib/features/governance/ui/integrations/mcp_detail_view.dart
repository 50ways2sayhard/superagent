import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_divider.dart';
import '../executors/executor_editor_card.dart';
import '../shared/governance_detail_chrome.dart';
import '../shared/governance_detail_lifecycle.dart';
import 'mcp_form_controller.dart';
import 'mcp_form_sections.dart';
import 'watches_summary_card.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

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
  return item.transport == 'http' ? LucideIcons.globe : LucideIcons.terminal;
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
  final void Function({
    IntegrationView? integration,
    List<String>? clearSecrets,
  })
  onTest;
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
  late final McpFormController _form = McpFormController(
    onFieldChanged: _handleFormFieldChanged,
  );

  bool _toolsExpanded = false;
  bool _testedHere = false;
  bool _lastTestedDraft = false;
  McpFormSnapshot? _lastTestedSnapshot;
  String? _formError;
  late McpFormSnapshot _baselineSnapshot;
  final GovernanceDetailSaveTracker _saveTracker = GovernanceDetailSaveTracker(
    expectedAction: 'integration.save',
  );
  late final GovernanceDetailDirtyGuard _dirtyGuard =
      GovernanceDetailDirtyGuard(
        isDirty: () => _isDirty,
        leaveTitle: '放弃未保存的 MCP 设置？',
        leaveDescription: '当前 MCP 服务有尚未保存的更改，离开后将丢失。',
        backDescription: '当前 MCP 服务有尚未保存的更改，返回列表后将丢失。',
      );

  static const int _collapsedToolLimit = 12;

  @override
  void initState() {
    super.initState();
    _loadFromIntegration(widget.integration);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dirtyGuard.attach(context);
  }

  @override
  void didUpdateWidget(covariant McpDetailView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.integration.id != widget.integration.id) {
      _testedHere = false;
      _lastTestedDraft = false;
      _lastTestedSnapshot = null;
      _toolsExpanded = false;
      _saveTracker.reset();
      _formError = null;
      _loadFromIntegration(widget.integration);
      return;
    }
    final outcome = _saveTracker.handleUpdate(
      saveSuccessNonce: widget.saveSuccessNonce,
      saveErrorNonce: widget.saveErrorNonce,
      lastSaveAction: widget.lastSaveAction,
      lastSaveTargetId: widget.lastSaveTargetId,
      fallbackPayloadChanged:
          oldWidget.integration.settings != widget.integration.settings ||
          oldWidget.integration.secretStatus !=
              widget.integration.secretStatus ||
          oldWidget.integration.name != widget.integration.name,
      wasBusy: oldWidget.isBusy,
      isBusy: widget.isBusy,
      previousSaveError: oldWidget.saveError,
      saveError: widget.saveError,
    );
    if (outcome == GovernanceSaveUpdateOutcome.reload) {
      _testedHere = false;
      _lastTestedDraft = false;
      _lastTestedSnapshot = null;
      _formError = null;
      _loadFromIntegration(widget.integration);
    }
  }

  @override
  void dispose() {
    _dirtyGuard.dispose();
    _form.dispose();
    super.dispose();
  }

  void _loadFromIntegration(IntegrationView item) {
    _form.loadFromIntegration(item);
    _baselineSnapshot = _form.snapshot();
  }

  bool get _isDirty => _form.snapshot() != _baselineSnapshot;

  void _clearStaleTestResult() {
    if (!_testedHere) return;
    if (_lastTestedSnapshot != _form.snapshot()) {
      _testedHere = false;
      _lastTestedDraft = false;
      _lastTestedSnapshot = null;
    }
  }

  void _handleFormFieldChanged() {
    if (!_testedHere) return;
    if (_lastTestedSnapshot != _form.snapshot()) {
      setState(() {
        _testedHere = false;
        _lastTestedDraft = false;
        _lastTestedSnapshot = null;
      });
    }
  }

  Future<void> _handleBack() =>
      _dirtyGuard.handleBack(context, onBack: widget.onBack);

  ({IntegrationView integration, List<String> clearSecrets})?
  _buildValidatedDraft() {
    final result = _form.validateAndBuildSettings();
    if (result.error != null) {
      setState(() {
        _formError = result.error;
        _testedHere = false;
        _lastTestedDraft = false;
        _lastTestedSnapshot = null;
      });
      return null;
    }
    return (
      integration: widget.integration.copyWith(
        name: result.name!,
        settings: result.settings!,
      ),
      clearSecrets: result.clearSecrets,
    );
  }

  void _handleTest() {
    final draft = _buildValidatedDraft();
    if (draft == null) return;
    final currentSnapshot = _form.snapshot();
    final isDraft = currentSnapshot != _baselineSnapshot;
    setState(() {
      _formError = null;
      _testedHere = true;
      _lastTestedDraft = isDraft;
      _lastTestedSnapshot = currentSnapshot;
    });
    if (isDraft) {
      widget.onTest(
        integration: draft.integration,
        clearSecrets: draft.clearSecrets,
      );
    } else {
      widget.onTest();
    }
  }

  void _handleSave() {
    final draft = _buildValidatedDraft();
    if (draft == null) return;

    setState(() {
      _formError = null;
      _saveTracker.beginSave(
        targetId: widget.integration.id,
        successNonce: widget.saveSuccessNonce,
        errorNonce: widget.saveErrorNonce,
      );
    });
    widget.onSave(draft.integration, draft.clearSecrets);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final item = widget.integration;
    final status = item.status;
    final isStdio = _form.isStdio;
    final kvRows = _form.activeKvRows;
    final kvPrefix = _form.activeKvPrefix;
    final kvTitle = _form.activeKvTitle;
    final isTesting = widget.testingIntegrationId == item.id;
    final testRes =
        _testedHere &&
            _formError == null &&
            _lastTestedSnapshot == _form.snapshot()
        ? widget.lastTestResult
        : null;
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
                          style: buildMonoTextStyle(
                            base: theme.typography.body.xs,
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
        GovernanceDetailTopBar(
          backButtonKey: const Key('shell.mcps.detail.back'),
          backLabel: 'MCP 工具',
          onBack: _handleBack,
          showMoreMenu: widget.isAdmin,
          moreMenuKey: const Key('shell.mcps.detail.moreMenu'),
          menuActions: [
            GovernanceDetailMenuAction(
              key: const Key('shell.mcps.detail.test'),
              icon: LucideIcons.plug,
              label: '测试连接',
              onPress: widget.isBusy || isTesting ? null : _handleTest,
            ),
            GovernanceDetailMenuAction(
              key: const Key('shell.mcps.detail.refresh'),
              icon: LucideIcons.refreshCw,
              label: '刷新工具列表',
              onPress: widget.onRefreshTools,
            ),
            GovernanceDetailMenuAction(
              key: const Key('shell.mcps.detail.delete'),
              destructive: true,
              icon: LucideIcons.trash2,
              label: '删除服务',
              onPress: widget.onDelete,
            ),
          ],
        ),
        const SizedBox(height: 12),

        // Hero card
        GovernanceDetailHeroCard(
          icon: mcpTransportIcon(item),
          active: item.enabled,
          switchKey: const Key('shell.mcps.detail.toggle'),
          switchLabel: '启用 ${item.name}',
          onSwitchChanged: widget.isAdmin && !widget.isBusy
              ? widget.onToggleEnabled
              : null,
          body: [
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
                style: buildMonoTextStyle(
                  base: theme.typography.body.xs,
                  color: tokens.textSecondary,
                ),
              ),
            ],
          ],
        ),

        // Inline save error banner directly below hero card
        if (widget.saveError != null && widget.saveError!.isNotEmpty) ...[
          const SizedBox(height: 12),
          GovernanceDetailSaveErrorBanner(
            bannerKey: const Key('shell.mcps.detail.saveErrorBanner'),
            message: widget.saveError!,
            isAdmin: widget.isAdmin,
            saveErrorAction: widget.saveErrorAction,
            retryActions: {
              'integration.save': _handleSave,
              'integration.sync': widget.onRefreshTools,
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
                  SaButton.custom(
                    key: const Key('shell.mcps.detail.reconnect'),
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: widget.isBusy ? null : widget.onRefreshTools,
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
          GovernanceDetailCard(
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
                      child: SaButton.custom(
                        key: const Key('shell.mcps.detail.toolsToggle'),
                        variant: SaButtonVariant.ghost,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () =>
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
        GovernanceDetailCard(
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
              if (_formError != null)
                GovernanceDetailInlineCallout(
                  key: const Key('shell.mcps.detail.formError'),
                  message: _formError!,
                  margin: const EdgeInsets.only(bottom: 12),
                ),
              SaTextField(
                key: const Key('shell.mcps.detail.name'),
                controller: _form.nameCtrl,
                labelWidget: const Text('显示名称'),
                hint: '例如：GitLab (gitlab.example.com)',
              ),
              const SizedBox(height: 12),
              SaSelect<String>(
                key: const Key('shell.mcps.detail.transport'),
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
                    setState(() {
                      _form.transport = v;
                      _clearStaleTestResult();
                    });
                  }
                },
              ),
              const SizedBox(height: 12),
              SaSelect<String>(
                key: const Key('shell.mcps.detail.accessMode'),
                labelWidget: const Text('工具权限'),
                descriptionWidget: Text(
                  _form.accessMode == 'read_only'
                      ? '只读模式会拦截写入类工具调用。'
                      : '读写模式允许已授权角色直接调用写入工具。',
                ),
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
                    setState(() {
                      _form.accessMode = v;
                      _clearStaleTestResult();
                    });
                  }
                },
              ),
              const SizedBox(height: 12),
              if (isStdio) ...[
                SaTextField(
                  key: const Key('shell.mcps.detail.command'),
                  controller: _form.commandCtrl,
                  labelWidget: const Text('启动命令'),
                  hint: '/opt/homebrew/bin/glab',
                ),
                const SizedBox(height: 12),
                SaTextField(
                  key: const Key('shell.mcps.detail.args'),
                  controller: _form.argsCtrl,
                  labelWidget: const Text('启动参数'),
                  hint: 'mcp serve',
                ),
              ] else
                SaTextField(
                  key: const Key('shell.mcps.detail.url'),
                  controller: _form.urlCtrl,
                  labelWidget: const Text('服务地址 URL'),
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
                onAdd: () => setState(() {
                  _form.addKvRow(kvRows);
                  _clearStaleTestResult();
                }),
                onRemove: (i) => setState(() {
                  _form.removeKvRow(kvRows, i, kvPrefix);
                  _clearStaleTestResult();
                }),
              ),
              const SizedBox(height: 12),
              const AppDivider(),
              const SizedBox(height: 4),
              McpAdvancedSettingsSection(
                keyPrefix: 'shell.mcps.detail',
                expanded: _form.advancedOpen,
                onToggle: () =>
                    setState(() => _form.advancedOpen = !_form.advancedOpen),
                allowedToolsCtrl: _form.allowedToolsCtrl,
                blockedToolsCtrl: _form.blockedToolsCtrl,
                timeoutCtrl: _form.timeoutCtrl,
                onFieldChanged: () => setState(() {}),
                wrapInSoftCard: false,
                fieldSpacing: 12,
                includeFieldKeys: true,
              ),

              if (testRes != null) ...[
                const SizedBox(height: 10),
                GovernanceDetailInlineCallout(
                  key: const Key('shell.mcps.detail.testResult'),
                  icon: testRes.ok
                      ? LucideIcons.circleCheck
                      : LucideIcons.circleAlert,
                  message: formatIntegrationTestCalloutMessage(
                    ok: testRes.ok,
                    summary: testRes.summary,
                    testedDraft: _lastTestedDraft,
                  ),
                  tone: testRes.ok
                      ? GovernanceDetailCalloutTone.success
                      : GovernanceDetailCalloutTone.danger,
                ),
              ],

              if (widget.isAdmin) ...[
                const SizedBox(height: 14),
                GovernanceDetailActionBar(
                  trailing: [
                    SaButton.custom(
                      key: const Key('shell.mcps.detail.testButton'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: widget.isBusy || isTesting
                          ? null
                          : _handleTest,
                      child: Text(isTesting ? '测试中…' : '测试连接'),
                    ),
                    SaButton.custom(
                      key: const Key('shell.integrations.editor.save'),
                      variant: SaButtonVariant.primary,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: widget.isBusy ? null : _handleSave,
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
