import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../models/hub_models.dart';
import '../theme/app_visual_tokens.dart';
import '../ui_labels.dart';
import 'app_tooltip.dart';
import 'watch_cancel_controls.dart';

/// Shared compact chip strip displaying active [ExternalWatchView] and pending
/// [ScheduledWakeupView] entries owned by a Plan or Ticket.
class OwnerWatchChips extends StatelessWidget {
  final Key? stripKey;
  final List<ExternalWatchView> watches;
  final List<ScheduledWakeupView> wakeups;
  final Set<String> cancellingWatchKeys;
  final String cancelWatchKeyPrefix;
  final String cancelWakeupKeyPrefix;
  final ValueChanged<String>? onCancelWatch;
  final ValueChanged<String>? onCancelWakeup;
  final DateTime? now;

  const OwnerWatchChips({
    super.key,
    this.stripKey,
    this.watches = const [],
    this.wakeups = const [],
    this.cancellingWatchKeys = const {},
    required this.cancelWatchKeyPrefix,
    required this.cancelWakeupKeyPrefix,
    this.onCancelWatch,
    this.onCancelWakeup,
    this.now,
  });

  @override
  Widget build(BuildContext context) {
    if (watches.isEmpty && wakeups.isEmpty) {
      return const SizedBox.shrink();
    }
    // Hoist nullable callbacks before loops (Dart 3.13.7 AOT LICM guard).
    final cancelWatch = onCancelWatch;
    final cancelWakeup = onCancelWakeup;
    final refNow = now ?? DateTime.now();

    return Wrap(
      key: stripKey,
      spacing: 6,
      runSpacing: 6,
      children: [
        for (final w in watches)
          _OwnerWatchChip(
            icon: w.mode == 'mcp_poll'
                ? LucideIcons.refreshCw
                : LucideIcons.bellRing,
            label: '监听: ${w.label}',
            tooltip: [
              '${watchModeLabel(w.mode)} · ${watchTriggerModeLabel(w.triggerMode)}',
              if (w.integrationId.isNotEmpty) '来源：${w.integrationId}',
              if (w.lastError != null && w.lastError!.isNotEmpty)
                '最近异常：${w.lastError}',
            ].join('\n'),
            kind: 'watch',
            itemName: w.label,
            ownerLabel: formatWatchOwnerTarget(w.ownerKind, w.ownerId),
            canCancel: w.canCancel && cancelWatch != null,
            isCancelling: cancellingWatchKeys.contains(w.cancelKey),
            cancelKey: Key('$cancelWatchKeyPrefix.${w.id}'),
            cancelSemanticLabel: '取消监听 ${w.label}',
            onCancel: cancelWatch == null ? null : () => cancelWatch(w.id),
          ),
        for (final wu in wakeups)
          () {
            final eta = formatWakeupEtaCompact(wu.wakeAt, now: refNow);
            final schedule = formatWakeupSchedule(wu.wakeAt, now: refNow);
            final label = eta.isNotEmpty
                ? '复查: ${wu.wakeKey} · $eta'
                : '复查: ${wu.wakeKey}';
            final tooltip = [
              if (wu.about.trim().isNotEmpty) wu.about.trim(),
              if (schedule.isNotEmpty) schedule,
            ].join('\n');
            return _OwnerWatchChip(
              icon: LucideIcons.clock,
              label: label,
              tooltip: tooltip,
              kind: 'wakeup',
              itemName: wu.wakeKey,
              ownerLabel: formatWatchOwnerTarget(wu.ownerKind, wu.ownerId),
              canCancel: wu.canCancel && cancelWakeup != null,
              isCancelling: cancellingWatchKeys.contains(wu.cancelKey),
              cancelKey: Key('$cancelWakeupKeyPrefix.${wu.id}'),
              cancelSemanticLabel: '取消复查 ${wu.wakeKey}',
              onCancel: cancelWakeup == null ? null : () => cancelWakeup(wu.id),
            );
          }(),
      ],
    );
  }
}

class _OwnerWatchChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final String tooltip;
  final String kind;
  final String itemName;
  final String ownerLabel;
  final bool canCancel;
  final bool isCancelling;
  final Key cancelKey;
  final String cancelSemanticLabel;
  final VoidCallback? onCancel;

  const _OwnerWatchChip({
    required this.icon,
    required this.label,
    required this.tooltip,
    required this.kind,
    required this.itemName,
    required this.ownerLabel,
    required this.canCancel,
    required this.isCancelling,
    required this.cancelKey,
    required this.cancelSemanticLabel,
    this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final hasCancel = canCancel && onCancel != null;
    return Container(
      padding: EdgeInsets.only(left: 7, right: hasCancel ? 2 : 7),
      decoration: BoxDecoration(
        color: tokens.hover,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 11, color: tokens.textSecondary),
          const SizedBox(width: 4),
          Flexible(
            child: AppTooltip(
              message: tooltip,
              enabled: tooltip.trim().isNotEmpty,
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11,
                  color: tokens.textSecondary,
                ),
              ),
            ),
          ),
          if (hasCancel) ...[
            const SizedBox(width: 2),
            WatchCancelChipButton(
              cancelKey: cancelKey,
              canCancel: canCancel,
              isCancelling: isCancelling,
              kind: kind,
              itemName: itemName,
              ownerLabel: ownerLabel,
              semanticLabel: cancelSemanticLabel,
              onConfirmed: onCancel,
            ),
          ],
        ],
      ),
    );
  }
}
