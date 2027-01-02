import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/async_state_widgets.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Shared inline loading indicator for an active hook dry-run in both
/// `HooksStage` cards and `HookEditorDialog`.
AsyncLoadingIndicator buildHookTestingIndicator(
  BuildContext context, {
  Key? key,
  double dimension = 13,
}) {
  final theme = context.theme;
  final tokens = context.visualTokens;
  return AsyncLoadingIndicator(
    key: key,
    label: '正在试运行$hookTabLabel…',
    size: SaSpinnerSize.sm,
    dimension: dimension,
    showLabel: true,
    labelStyle: theme.typography.body.xs.copyWith(color: tokens.textSecondary),
  );
}

/// Compact inline dry-run result panel shared by `HookEditorDialog` and
/// `HooksStage` hook cards. Displays outcome status, exit code, duration,
/// dry-run environment indicator, resolved `cwd`, error message, and bounded
/// monospace `stdout`/`stderr` output blocks.
class HookTestResultPanel extends StatelessWidget {
  final HookTestResultView result;

  const HookTestResultPanel({super.key, required this.result});

  String _formatDuration(int ms) {
    if (ms >= 1000) {
      return '${(ms / 1000).toStringAsFixed(ms % 1000 == 0 ? 0 : 1)}s';
    }
    return '${ms}ms';
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;

    final isTimedOut = result.timedOut || result.status == 'timed_out';
    final isSuccess = result.ok && !isTimedOut;

    final Color surfaceColor;
    final Color borderColor;
    final Color accentColor;
    final IconData statusIcon;
    final String statusTitle;

    if (isSuccess) {
      surfaceColor = tokens.statusSuccessSurface;
      borderColor = tokens.statusSuccessBorder;
      accentColor = tokens.statusSuccess;
      statusIcon = LucideIcons.circleCheck;
      statusTitle = '试运行通过';
    } else if (isTimedOut) {
      surfaceColor = tokens.statusWarningSurface;
      borderColor = tokens.statusWarningBorder;
      accentColor = tokens.statusWarning;
      statusIcon = LucideIcons.triangleAlert;
      statusTitle = '试运行超时';
    } else {
      surfaceColor = tokens.dangerSurface;
      borderColor = tokens.alertBorder;
      accentColor = tokens.dangerText;
      statusIcon = LucideIcons.circleAlert;
      statusTitle = '试运行失败';
    }

    final metaParts = <String>[
      if (result.exitCode != null)
        '退出码 ${result.exitCode}'
      else if (isTimedOut)
        '已超时',
      _formatDuration(result.durationMs),
    ];

    final hasStdout = result.stdout.trim().isNotEmpty;
    final hasStderr = result.stderr.trim().isNotEmpty;
    final hasError = !isSuccess && (result.error?.trim().isNotEmpty ?? false);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(statusIcon, size: 15, color: accentColor),
                  const SizedBox(width: 6),
                  Text(
                    statusTitle,
                    style: theme.typography.body.xs.copyWith(
                      fontWeight: FontWeight.w600,
                      color: accentColor,
                    ),
                  ),
                ],
              ),
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  Text(
                    metaParts.join(' · '),
                    style: buildMonoTextStyle(
                      base: theme.typography.body.xs,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: tokens.textSecondary,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      border: Border.all(color: borderColor),
                    ),
                    child: Text(
                      '试运行环境',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: accentColor,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (result.cwd.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              'cwd: ${result.cwd}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: buildMonoTextStyle(
                base: theme.typography.body.xs,
                color: tokens.textSecondary,
              ),
            ),
          ],
          if (hasError) ...[
            const SizedBox(height: 6),
            Text(
              result.error!.trim(),
              style: theme.typography.body.xs.copyWith(color: accentColor),
            ),
          ],
          if (hasStdout) ...[
            const SizedBox(height: 8),
            _StreamOutputBox(
              label: 'stdout',
              content: result.stdout.trimRight(),
            ),
          ],
          if (hasStderr) ...[
            const SizedBox(height: 8),
            _StreamOutputBox(
              label: 'stderr',
              content: result.stderr.trimRight(),
            ),
          ],
          if (!hasStdout && !hasStderr && isSuccess) ...[
            const SizedBox(height: 6),
            Text(
              '（无标准输出）',
              style: theme.typography.body.xs.copyWith(
                color: tokens.textTertiary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StreamOutputBox extends StatelessWidget {
  final String label;
  final String content;

  const _StreamOutputBox({required this.label, required this.content});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: tokens.codeBg,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: theme.typography.body.xs.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: tokens.textTertiary,
            ),
          ),
          const SizedBox(height: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 160),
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
        ],
      ),
    );
  }
}
