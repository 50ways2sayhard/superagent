import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/live_status_region.dart';
import '../../../../core/widgets/semantic_heading.dart';
import '../../state/governance_bloc.dart';
import '../../../../core/platform/system_fonts.dart';

import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/widgets/app_dialog.dart';

Future<void> showPluginLogsDialog(
  BuildContext context, {
  required String pluginId,
}) async {
  final govBloc = context.read<GovernanceBloc>();
  await showAppDialog<void>(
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
        label: '安装日志 · $pluginId',
        child: SaDialog.custom(
          constraints: responsiveDialogConstraints(
            dialogCtx,
            minWidth: 460,
            maxWidth: 680,
          ),
          child: _PluginLogsDialogBody(pluginId: pluginId),
        ),
      ),
    ),
  );
}

class _PluginLogsDialogBody extends StatefulWidget {
  final String pluginId;

  const _PluginLogsDialogBody({required this.pluginId});

  @override
  State<_PluginLogsDialogBody> createState() => _PluginLogsDialogBodyState();
}

class _PluginLogsDialogBodyState extends State<_PluginLogsDialogBody> {
  bool _loading = true;
  PluginLogsView? _logs;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await context.read<GovernanceBloc>().readPluginInstallLog(
        id: widget.pluginId,
      );
      if (!mounted) return;
      setState(() {
        _logs = res;
        _error = res.ok ? null : (res.error ?? '无法读取安装日志');
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = formatHubError(e, fallbackPrefix: '读取安装日志失败');
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final maxHeight = responsiveDialogMaxHeight(
      context,
      maxHeight: 620,
      viewportFraction: 0.82,
    );
    final logs = _logs;
    final content = logs?.content ?? '';

    return ConstrainedBox(
      key: const Key('shell.plugins.logsDialog'),
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  LucideIcons.scrollText,
                  size: 16,
                  color: tokens.textPrimary,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SemanticHeading(
                    level: 2,
                    child: Text(
                      '安装日志 · ${widget.pluginId}',
                      style: theme.typography.body.md.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                  ),
                ),
                if (logs?.truncated == true)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.statusWarningSurface,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusSm,
                      ),
                    ),
                    child: Text(
                      '已截断末尾',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 10.5,
                        color: tokens.statusWarning,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
              ],
            ),
            if (logs?.logPath != null) ...[
              const SizedBox(height: 6),
              Text(
                logs!.logPath!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: buildMonoTextStyle(
                  base: theme.typography.body.xs,
                  color: tokens.textTertiary,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Flexible(
              child: _loading
                  ? const Padding(
                      padding: EdgeInsets.all(28),
                      child: Center(
                        child: AsyncLoadingIndicator(
                          label: '正在加载安装日志…',
                          showLabel: true,
                        ),
                      ),
                    )
                  : _error != null
                  ? Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: tokens.dangerSurface,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusMd,
                        ),
                      ),
                      child: LiveStatusRegion(
                        label: _error!,
                        kind: LiveStatusKind.alert,
                        child: Text(
                          _error!,
                          style: theme.typography.body.xs.copyWith(
                            color: tokens.dangerText,
                          ),
                        ),
                      ),
                    )
                  : content.trim().isEmpty
                  ? Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(24),
                      decoration: BoxDecoration(
                        color: tokens.softCard,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusMd,
                        ),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      child: Text(
                        '暂无安装日志',
                        textAlign: TextAlign.center,
                        style: theme.typography.body.xs.copyWith(
                          color: tokens.textTertiary,
                        ),
                      ),
                    )
                  : Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: tokens.softCard,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusMd,
                        ),
                        border: Border.all(color: tokens.borderSubtle),
                      ),
                      child: SingleChildScrollView(
                        child: SelectableText(
                          content,
                          style: buildMonoTextStyle(
                            base: theme.typography.body.xs,
                            height: 1.45,
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                    ),
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                SaButton.custom(
                  key: const Key('shell.plugins.logs.refresh'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: _loading ? null : _load,
                  leading: const Icon(LucideIcons.refreshCw, size: 12),
                  child: const Text('刷新'),
                ),
                const SizedBox(width: 8),
                SaButton.custom(
                  key: const Key('shell.plugins.logs.copy'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: content.isEmpty
                      ? null
                      : () {
                          Clipboard.setData(ClipboardData(text: content));
                          ActionToastScope.maybeOf(context)
                              ?.showInfo('已复制安装日志');
                        },
                  leading: const Icon(LucideIcons.copy, size: 12),
                  child: const Text('复制'),
                ),
                const SizedBox(width: 8),
                SaButton.custom(
                  variant: SaButtonVariant.primary,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('关闭'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
