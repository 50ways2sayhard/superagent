import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/form_error_banner.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/live_status_region.dart';
import '../../../../core/widgets/person_source_avatar.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../state/governance_bloc.dart';
import 'plugin_logs_dialog.dart';
import '../../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/widgets/app_dialog.dart';

Future<PluginInstallResultView?> showPluginInstallDialog(BuildContext context) {
  final govBloc = context.read<GovernanceBloc>();
  return showAppDialog<PluginInstallResultView>(
    context: context,
    barrierDismissible: true,
    builder: (dialogCtx) => BlocProvider.value(
      value: govBloc,
      child: Semantics(
        role: SemanticsRole.dialog,
        container: true,
        explicitChildNodes: true,
        scopesRoute: true,
        namesRoute: true,
        label: '安装插件',
        child: SaDialog.custom(
          constraints: responsiveDialogConstraints(
            dialogCtx,
            minWidth: 480,
            maxWidth: 680,
          ),
          child: const _PluginInstallDialogBody(),
        ),
      ),
    ),
  );
}

enum _InstallStage { source, preview, result }

class _PluginInstallDialogBody extends StatefulWidget {
  const _PluginInstallDialogBody();

  @override
  State<_PluginInstallDialogBody> createState() =>
      _PluginInstallDialogBodyState();
}

class _PluginInstallDialogBodyState extends State<_PluginInstallDialogBody> {
  final _sourceCtrl = TextEditingController();
  final _refCtrl = TextEditingController();
  _InstallStage _stage = _InstallStage.source;
  String _mode = 'managed';
  bool _busy = false;
  bool _runPrerequisites = false;
  bool _runSetup = true;
  String? _error;
  PluginInstallPreviewView? _preview;
  PluginInstallResultView? _result;

  @override
  void dispose() {
    _sourceCtrl.dispose();
    _refCtrl.dispose();
    super.dispose();
  }

  Future<void> _previewInstall() async {
    final source = _sourceCtrl.text.trim();
    if (source.isEmpty) {
      setState(() => _error = '请输入插件来源路径、归档、github: 或 npm:');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ref = _refCtrl.text.trim();
      final preview = await context.read<GovernanceBloc>().previewPluginInstall(
        source: source,
        mode: _mode,
        ref: ref.isEmpty ? null : ref,
      );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _runPrerequisites = false;
        _runSetup = true;
        _stage = _InstallStage.preview;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = formatHubError(e, fallbackPrefix: '预览插件清单失败');
        _busy = false;
      });
    }
  }

  Future<void> _confirmInstall() async {
    final preview = _preview;
    if (preview == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ref = _refCtrl.text.trim();
      final res = await context.read<GovernanceBloc>().installPlugin(
        source: _sourceCtrl.text.trim(),
        mode: _mode,
        ref: ref.isEmpty ? null : ref,
        force: preview.alreadyInstalled,
        runPrerequisites: _runPrerequisites,
        runSetup: _runSetup,
      );
      if (!mounted) return;
      setState(() {
        _result = res;
        _stage = _InstallStage.result;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = formatHubError(e, fallbackPrefix: '安装插件失败');
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final maxHeight = responsiveDialogMaxHeight(
      context,
      maxHeight: 720,
      viewportFraction: 0.86,
    );

    return ConstrainedBox(
      key: const Key('shell.plugins.installDialog'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  LucideIcons.packagePlus,
                  size: 17,
                  color: tokens.textPrimary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SemanticHeading(
                    level: 2,
                    child: Text(
                      switch (_stage) {
                        _InstallStage.source => '从来源安装插件',
                        _InstallStage.preview => '安装确认',
                        _InstallStage.result => '安装完成',
                      },
                      style: theme.typography.body.md.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (_error != null) ...[
              FormErrorBanner(
                message: _error!,
                padding: const EdgeInsets.all(10),
                margin: const EdgeInsets.only(bottom: 12),
                borderRadius: AppVisualTokens.radiusMd,
              ),
            ],
            switch (_stage) {
              _InstallStage.source => _buildSourceStage(context),
              _InstallStage.preview => _buildPreviewStage(context),
              _InstallStage.result => _buildResultStage(context),
            },
          ],
        ),
      ),
    );
  }

  Widget _buildSourceStage(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '支持本地目录、.tgz 压缩包、GitHub 仓库（github:owner/repo）或 npm 包，安装前将预览依赖与准备步骤。',
          style: theme.typography.body.xs.copyWith(color: tokens.textSecondary),
        ),
        const SizedBox(height: 12),
        SaTextField(
          key: const Key('shell.plugins.install.sourceField'),
          controller: _sourceCtrl,
          labelWidget: const Text('插件来源 *'),
          hint: '本地路径、.tgz 归档、github:owner/repo 或 npm:<pkg>',
        ),
        const SizedBox(height: 10),
        SaTextField(
          key: const Key('shell.plugins.install.refField'),
          controller: _refCtrl,
          labelWidget: const Text('Git Ref（可选）'),
          hint: '可选分支 / Tag，如 v1.0.0',
        ),
        const SizedBox(height: 12),
        Text(
          '安装模式',
          style: theme.typography.body.xs.copyWith(
            fontWeight: FontWeight.w500,
            color: tokens.textPrimary,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            SaButton.custom(
              key: const Key('shell.plugins.install.mode.managed'),
              variant: _mode == 'managed'
                  ? SaButtonVariant.primary
                  : SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: () => setState(() => _mode = 'managed'),
              child: const Text('标准安装'),
            ),
            SaButton.custom(
              key: const Key('shell.plugins.install.mode.link'),
              variant: _mode == 'link'
                  ? SaButtonVariant.primary
                  : SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: () => setState(() => _mode = 'link'),
              child: const Text('本地开发链接'),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          _mode == 'link' ? '直接引用本地目录，卸载时不会删除源码。' : '将插件复制到本地插件目录。',
          style: theme.typography.body.xs.copyWith(color: tokens.textTertiary),
        ),
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            SaButton.custom(
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            SaButton.custom(
              key: const Key('shell.plugins.install.previewButton'),
              variant: SaButtonVariant.primary,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: _busy ? null : _previewInstall,
              leading: const Icon(LucideIcons.eye, size: 12),
              child: Text(_busy ? '预览中…' : '预览插件清单'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildPreviewStage(BuildContext context) {
    final preview = _preview;
    if (preview == null) return const SizedBox.shrink();
    final theme = context.theme;
    final tokens = context.visualTokens;
    final plugin = preview.plugin;
    final compatError = preview.compatibilityError;
    final hasInstallableMissing = preview.missingPrerequisites.any(
      (p) => p.installCommand != null && p.installCommand!.isNotEmpty,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: tokens.softCard,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            border: Border.all(color: tokens.borderSubtle),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SourceAvatarBadge(
                source: plugin.sourceName ?? plugin.id,
                avatar: plugin.display?.avatar,
                accentColorHex: plugin.display?.accentColor,
                size: 36,
                shape: BoxShape.rectangle,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      plugin.version != null
                          ? '${plugin.name} v${plugin.version}'
                          : plugin.name,
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    if (plugin.description != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        plugin.description!,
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
        ),
        if (compatError != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: tokens.dangerSurface,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            ),
            child: LiveStatusRegion(
              label: '不兼容：$compatError',
              kind: LiveStatusKind.alert,
              child: Text(
                '不兼容：$compatError',
                style: theme.typography.body.xs.copyWith(
                  color: tokens.dangerText,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
        if (preview.alreadyInstalled) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: tokens.statusWarningSurface,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            ),
            child: Text(
              '已安装 ${preview.existingVersion ?? ''}，确认将覆盖更新。',
              style: theme.typography.body.xs.copyWith(
                color: tokens.statusWarning,
              ),
            ),
          ),
        ],
        if (preview.prerequisites.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            '系统前置依赖（${preview.prerequisites.length}）',
            style: theme.typography.body.xs.copyWith(
              fontWeight: FontWeight.w600,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          for (final p in preview.prerequisites) ...[
            _PrerequisitePreviewRow(item: p),
            const SizedBox(height: 6),
          ],
          if (hasInstallableMissing) ...[
            const SizedBox(height: 4),
            SaCheckbox(
              key: const Key('shell.plugins.install.runPrereqsCheckbox'),
              value: _runPrerequisites,
              onChanged: (raw) {
                final v = raw ?? false;
                setState(() => _runPrerequisites = v);
              },
              labelWidget: const Text('由 SuperAgent 代为执行缺失的系统前置安装命令'),
            ),
          ],
        ],
        if (preview.setupSteps.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            '插件准备步骤（${preview.setupSteps.length}）',
            style: theme.typography.body.xs.copyWith(
              fontWeight: FontWeight.w600,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          for (final step in preview.setupSteps) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              margin: const EdgeInsets.only(bottom: 5),
              decoration: BoxDecoration(
                color: tokens.softCard,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                border: Border.all(color: tokens.borderSubtle),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    step.label,
                    style: theme.typography.body.xs.copyWith(
                      fontWeight: FontWeight.w500,
                      color: tokens.textPrimary,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    step.commandLine,
                    style: buildMonoTextStyle(
                      base: theme.typography.body.xs,
                      color: tokens.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 4),
          SaCheckbox(
            key: const Key('shell.plugins.install.runSetupCheckbox'),
            value: _runSetup,
            onChanged: (raw) {
              final v = raw ?? false;
              setState(() => _runSetup = v);
            },
            labelWidget: const Text('执行插件目录内准备步骤'),
          ),
        ],
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            SaButton.custom(
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _stage = _InstallStage.source;
                      _error = null;
                    }),
              child: const Text('返回修改'),
            ),
            const SizedBox(width: 8),
            SaButton.custom(
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: _busy ? null : () => Navigator.of(context).pop(),
              child: const Text('取消'),
            ),
            const SizedBox(width: 8),
            SaButton.custom(
              key: const Key('shell.plugins.install.confirmButton'),
              variant: SaButtonVariant.primary,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: _busy || compatError != null ? null : _confirmInstall,
              child: Text(_busy ? '安装中…' : '确认安装'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildResultStage(BuildContext context) {
    final result = _result;
    if (result == null) return const SizedBox.shrink();
    final theme = context.theme;
    final tokens = context.visualTokens;
    final selfCheck = result.selfCheck;
    final hasLogs =
        result.installLogPath != null || result.plugin.id.isNotEmpty;

    final resultMessage = result.ok
        ? '已安装 ${result.plugin.name}${result.plugin.version != null ? ' v${result.plugin.version}' : ''}'
        : '安装失败：${result.error ?? '未知错误'}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: result.ok
                ? tokens.statusSuccessSurface
                : tokens.dangerSurface,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
          ),
          child: LiveStatusRegion(
            label: resultMessage,
            kind: result.ok ? LiveStatusKind.status : LiveStatusKind.alert,
            child: Text(
              resultMessage,
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
                color: result.ok ? tokens.statusSuccess : tokens.dangerText,
              ),
            ),
          ),
        ),
        if (selfCheck != null) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: selfCheck.ok
                  ? tokens.softCard
                  : tokens.statusWarningSurface,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Text(
              '自检结果：${selfCheck.summary}',
              style: theme.typography.body.xs.copyWith(
                color: selfCheck.ok
                    ? tokens.textSecondary
                    : tokens.statusWarning,
              ),
            ),
          ),
        ],
        if (result.logs.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(
            '执行步骤日志',
            style: theme.typography.body.xs.copyWith(
              fontWeight: FontWeight.w600,
              color: tokens.textPrimary,
            ),
          ),
          const SizedBox(height: 5),
          for (final step in result.logs) ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              margin: const EdgeInsets.only(bottom: 4),
              decoration: BoxDecoration(
                color: tokens.softCard,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              ),
              child: Text(
                '${step.ok ? 'OK' : 'FAIL'} · ${step.label} (${step.durationMs}ms)',
                style: buildMonoTextStyle(
                  base: theme.typography.body.xs,
                  color: step.ok ? tokens.textSecondary : tokens.dangerText,
                ),
              ),
            ),
          ],
        ],
        const SizedBox(height: 16),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (hasLogs && result.plugin.id.isNotEmpty) ...[
              SaButton.custom(
                key: const Key('shell.plugins.install.viewLogsButton'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: () =>
                    showPluginLogsDialog(context, pluginId: result.plugin.id),
                leading: const Icon(LucideIcons.scrollText, size: 12),
                child: const Text('查看完整日志'),
              ),
              const SizedBox(width: 8),
            ],
            SaButton.custom(
              key: const Key('shell.plugins.install.doneButton'),
              variant: SaButtonVariant.primary,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: () => Navigator.of(context).pop(result),
              child: const Text('完成'),
            ),
          ],
        ),
      ],
    );
  }
}

class _PrerequisitePreviewRow extends StatelessWidget {
  final PluginPrerequisiteStatusView item;

  const _PrerequisitePreviewRow({required this.item});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final ok = item.status == 'ok';
    final installCmd = item.installCommand;
    final versionParts = <String>[
      if (item.detectedVersion != null) '当前 ${item.detectedVersion}',
      if (item.minVersion != null) '需 >= ${item.minVersion}',
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: ok ? tokens.softCard : tokens.statusWarningSurface,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        border: Border.all(
          color: ok ? tokens.borderSubtle : tokens.statusWarningBorder,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                ok ? LucideIcons.circleCheck : LucideIcons.triangleAlert,
                size: 13,
                color: ok ? tokens.statusSuccess : tokens.statusWarning,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '${item.label} (${item.command})',
                  style: theme.typography.body.xs.copyWith(
                    fontWeight: FontWeight.w500,
                    color: tokens.textPrimary,
                  ),
                ),
              ),
              if (versionParts.isNotEmpty)
                Text(
                  versionParts.join(' · '),
                  style: buildMonoTextStyle(
                    base: theme.typography.body.xs,
                    color: tokens.textTertiary,
                  ),
                ),
            ],
          ),
          if (!ok && installCmd != null) ...[
            const SizedBox(height: 5),
            Row(
              children: [
                Expanded(
                  child: SelectableText(
                    installCmd,
                    style: buildMonoTextStyle(
                      base: theme.typography.body.xs,
                      color: tokens.statusWarning,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                AppIconButton(
                  semanticLabel: '复制安装命令',
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  onPress: () {
                    Clipboard.setData(ClipboardData(text: installCmd));
                    ActionToastScope.maybeOf(context)?.showInfo('已复制安装命令');
                  },
                  child: const Icon(LucideIcons.copy, size: 12),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
