import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'action_feedback.dart';
import 'focusable_interactive_control.dart';
import 'layout_primitives.dart';

/// Opens a destructive confirmation dialog naming the target watch or wakeup
/// and its owner before dispatching a cancellation mutation.
Future<bool> confirmWatchCancellation(
  BuildContext context, {
  required String kind,
  required String itemName,
  required String ownerLabel,
}) {
  final isWakeup = kind == 'wakeup';
  final displayName = itemName.trim().isEmpty
      ? (isWakeup ? '未命名复查' : '未命名监听')
      : itemName.trim();
  final ownerSuffix = ownerLabel.trim().isEmpty
      ? ''
      : '（归属：${ownerLabel.trim()}）';
  return showConfirmActionDialog(
    context,
    title: isWakeup ? '取消复查「$displayName」？' : '取消监听「$displayName」？',
    description: isWakeup
        ? '取消后将停止该一次性复查的定时触发$ownerSuffix，且无法撤销。'
        : '取消后将停止该外部监听的触发$ownerSuffix，且无法撤销。',
    confirmLabel: '确认取消',
    cancelLabel: '返回',
    destructive: true,
  );
}

/// Shared guarded cancel button for watch and wakeup rows across governance
/// surfaces (`CronWatchesTab`, `WatchesSummaryCard`).
///
/// Renders nothing when [canCancel] is `false` or [onConfirmed] is `null`.
/// While [isCancelling] is `true`, renders a disabled button with a compact
/// `FCircularProgress` indicator. Otherwise prompts with
/// [confirmWatchCancellation] before invoking [onConfirmed].
class WatchCancelButton extends StatelessWidget {
  final Key? buttonKey;
  final bool canCancel;
  final bool isCancelling;
  final String kind;
  final String itemName;
  final String ownerLabel;
  final VoidCallback? onConfirmed;
  final FButtonVariant variant;
  final FButtonSizeVariant size;

  const WatchCancelButton({
    super.key,
    this.buttonKey,
    required this.canCancel,
    required this.isCancelling,
    required this.kind,
    required this.itemName,
    required this.ownerLabel,
    required this.onConfirmed,
    this.variant = FButtonVariant.outline,
    this.size = FButtonSizeVariant.xs,
  });

  Future<void> _handlePress(BuildContext context) async {
    final callback = onConfirmed;
    if (!canCancel || isCancelling || callback == null) return;
    final confirmed = await confirmWatchCancellation(
      context,
      kind: kind,
      itemName: itemName,
      ownerLabel: ownerLabel,
    );
    if (!confirmed || !context.mounted) return;
    callback();
  }

  @override
  Widget build(BuildContext context) {
    if (!canCancel || onConfirmed == null) {
      return const SizedBox.shrink();
    }
    return FButton(
      key: buttonKey,
      variant: variant,
      size: size,
      mainAxisSize: MainAxisSize.min,
      onPress: isCancelling ? null : () => _handlePress(context),
      child: isCancelling
          ? const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                ExcludeSemantics(
                  child: SizedBox(
                    width: 12,
                    height: 12,
                    child: FCircularProgress(
                      size: FCircularProgressSizeVariant.xs,
                    ),
                  ),
                ),
                SizedBox(width: 6),
                Text('取消中'),
              ],
            )
          : const Text('取消'),
    );
  }
}

/// Shared compact guarded cancel icon control for inline watch/wakeup chips
/// (`OwnerWatchChips`).
class WatchCancelChipButton extends StatelessWidget {
  final Key cancelKey;
  final bool canCancel;
  final bool isCancelling;
  final String kind;
  final String itemName;
  final String ownerLabel;
  final String semanticLabel;
  final VoidCallback? onConfirmed;

  const WatchCancelChipButton({
    super.key,
    required this.cancelKey,
    required this.canCancel,
    required this.isCancelling,
    required this.kind,
    required this.itemName,
    required this.ownerLabel,
    required this.semanticLabel,
    required this.onConfirmed,
  });

  Future<void> _handleTap(BuildContext context) async {
    final callback = onConfirmed;
    if (!canCancel || isCancelling || callback == null) return;
    final confirmed = await confirmWatchCancellation(
      context,
      kind: kind,
      itemName: itemName,
      ownerLabel: ownerLabel,
    );
    if (!confirmed || !context.mounted) return;
    callback();
  }

  @override
  Widget build(BuildContext context) {
    if (!canCancel || onConfirmed == null) {
      return const SizedBox.shrink();
    }
    final tokens = context.visualTokens;
    return FocusableInteractiveControl(
      key: cancelKey,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      semanticLabel: isCancelling ? '正在$semanticLabel' : semanticLabel,
      onTap: isCancelling ? null : () => _handleTap(context),
      child: MinTargetBox(
        child: isCancelling
            ? const ExcludeSemantics(
                child: SizedBox(
                  width: 12,
                  height: 12,
                  child: FCircularProgress(
                    size: FCircularProgressSizeVariant.xs,
                  ),
                ),
              )
            : Icon(FLucideIcons.x, size: 12, color: tokens.textTertiary),
      ),
    );
  }
}
