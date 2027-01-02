import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../models/hub_models.dart';
import '../platform/system_fonts.dart';
import '../theme/app_theme.dart';
import 'action_feedback.dart';
import 'app_dialog.dart';
import 'layout_primitives.dart';
import 'semantic_heading.dart';

/// Maps a [HookRunView.status] wire value to its corresponding [SaBadgeVariant].
SaBadgeVariant hookRunStatusBadgeVariant(String status) {
  if (status == 'failed' || status == 'timed_out') {
    return SaBadgeVariant.error;
  }
  if (status == 'succeeded') {
    return SaBadgeVariant.neutral;
  }
  return SaBadgeVariant.outline;
}

/// Formats a hook run duration in milliseconds as seconds with one decimal place.
String formatHookRunDuration(int durationMs) =>
    '${(durationMs / 1000).toStringAsFixed(1)}s';

/// Loads and displays a hook run's log output in an accessible modal dialog.
///
/// Captures [ActionToastScope] prior to awaiting [loadLog] and guards opening
/// the dialog with `context.mounted` so unmount races cannot throw.
Future<void> showHookRunLogDialog(
  BuildContext context, {
  required String title,
  required Future<HookRunLogView?> Function() loadLog,
}) async {
  final toast = ActionToastScope.maybeOf(context);
  try {
    final log = await loadLog();
    if (!context.mounted) return;
    await showAppDialog<void>(
      context: context,
      builder: (dialogCtx) => Semantics(
        role: SemanticsRole.dialog,
        container: true,
        explicitChildNodes: true,
        scopesRoute: true,
        namesRoute: true,
        label: title,
        child: SaDialog.custom(
          constraints: responsiveDialogConstraints(
            dialogCtx,
            minWidth: 340,
            maxWidth: 640,
            maxHeight: 540,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SemanticHeading(
                  level: 2,
                  child: Text(
                    title,
                    style: dialogCtx.theme.typography.body.md.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: responsiveDialogMaxHeight(
                      dialogCtx,
                      maxHeight: 320,
                      reservedHeight: 140,
                    ),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      (log?.content.isNotEmpty ?? false)
                          ? log!.content
                          : '（无日志输出）',
                      style: buildMonoTextStyle(
                        base: dialogCtx.theme.typography.body.xs,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    SaButton.custom(
                      variant: SaButtonVariant.outline,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: () => Navigator.of(dialogCtx).pop(),
                      child: const Text('关闭'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  } catch (e) {
    toast?.showError(formatHubError(e, fallbackPrefix: '读取日志失败'));
  }
}

/// Shared execution-history row chrome for a [HookRunView].
///
/// Renders the status badge, caller-supplied [body], and responsive log/retry
/// actions via [CompactActionCluster]. When [onRetry] is null, the retry action
/// is omitted; when [onRetry] is non-null and [retryEnabled] is false, the
/// retry action remains visible in a disabled state.
class HookRunRow extends StatelessWidget {
  final HookRunView run;
  final Widget body;
  final VoidCallback? onViewLog;
  final VoidCallback? onRetry;
  final bool retryEnabled;
  final String? actionKeyPrefix;
  final Color? surfaceColor;
  final BoxDecoration? decoration;
  final EdgeInsetsGeometry padding;
  final double badgeSpacing;
  final double collapseBelowWidth;
  final bool promoteFirstActionToPrimary;

  const HookRunRow({
    super.key,
    required this.run,
    required this.body,
    required this.onViewLog,
    this.onRetry,
    this.retryEnabled = true,
    this.actionKeyPrefix,
    this.surfaceColor,
    this.decoration,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    this.badgeSpacing = 8,
    this.collapseBelowWidth = 420,
    this.promoteFirstActionToPrimary = true,
  });

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    final prefix = actionKeyPrefix;
    final runActions = <CompactActionItem>[
      if (run.logPath != null && onViewLog != null)
        CompactActionItem(
          key: prefix != null ? Key('$prefix.log') : null,
          label: '日志',
          icon: LucideIcons.fileText,
          onPress: onViewLog,
        ),
      if (onRetry != null)
        CompactActionItem(
          key: prefix != null ? Key('$prefix.retry') : null,
          label: '重试',
          icon: LucideIcons.rotateCcw,
          onPress: retryEnabled ? onRetry : null,
        ),
    ];

    final effectiveDecoration =
        decoration ??
        BoxDecoration(
          color: surfaceColor ?? sa.surface,
          borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
          border: Border.all(color: sa.outlineVariant),
        );

    return Container(
      padding: padding,
      decoration: effectiveDecoration,
      child: CompactActionCluster(
        collapseBelowWidth: collapseBelowWidth,
        overflowButtonKey: prefix != null ? Key('$prefix.moreMenu') : null,
        leading: Row(
          children: [
            SaBadge.custom(
              variant: hookRunStatusBadgeVariant(run.status),
              child: Text(run.statusLabel),
            ),
            SizedBox(width: badgeSpacing),
            Expanded(child: body),
          ],
        ),
        primaryAction: promoteFirstActionToPrimary && runActions.isNotEmpty
            ? runActions.first
            : null,
        secondaryActions: promoteFirstActionToPrimary
            ? (runActions.length > 1 ? runActions.sublist(1) : const [])
            : runActions,
      ),
    );
  }
}
