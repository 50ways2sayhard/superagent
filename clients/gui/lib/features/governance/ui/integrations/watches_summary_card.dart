import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/watch_cancel_controls.dart';
import '../../state/governance_bloc.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Shared summary card showing active external watches and scheduled wakeups.
class WatchesSummaryCard extends StatelessWidget {
  final List<ExternalWatchView> watches;
  final List<ScheduledWakeupView> wakeups;
  final bool isAdmin;
  final Set<String>? cancellingWatchKeys;
  final ValueChanged<String>? onCancelWatch;
  final ValueChanged<String>? onCancelWakeup;

  const WatchesSummaryCard({
    super.key,
    required this.watches,
    this.wakeups = const [],
    this.isAdmin = false,
    this.cancellingWatchKeys,
    this.onCancelWatch,
    this.onCancelWakeup,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    if (watches.isEmpty && wakeups.isEmpty) {
      return const SizedBox.shrink();
    }
    final hasGovBloc = context.read<GovernanceBloc?>() != null;
    final effectiveCancellingKeys =
        cancellingWatchKeys ??
        (hasGovBloc
            ? context.select<GovernanceBloc, Set<String>>(
                (b) => b.state.cancellingWatchKeys,
              )
            : const <String>{});
    final cancelWatch = onCancelWatch;
    final cancelWakeup = onCancelWakeup;
    final heading = watches.isNotEmpty && wakeups.isNotEmpty
        ? '活跃监听与定时复查（${watches.length + wakeups.length}）'
        : wakeups.isNotEmpty
        ? '待触发复查（${wakeups.length}）'
        : '活跃监听（${watches.length}）';
    return Container(
      key: const Key('shell.integrations.watchesSummary'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.softCard,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.bellRing, size: 14, color: tokens.textSecondary),
              const SizedBox(width: 6),
              Text(
                heading,
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final w in watches) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    '[${watchModeLabel(w.mode)}] ${w.label} · ${w.integrationId} → ${formatWatchOwnerTarget(w.ownerKind, w.ownerId)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
                if (w.canCancel)
                  WatchCancelButton(
                    buttonKey: Key('shell.integrations.watch.cancel.${w.id}'),
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    canCancel: w.canCancel,
                    isCancelling: effectiveCancellingKeys.contains(w.cancelKey),
                    kind: 'watch',
                    itemName: w.label,
                    ownerLabel: formatWatchOwnerTarget(w.ownerKind, w.ownerId),
                    onConfirmed: cancelWatch != null
                        ? () => cancelWatch(w.id)
                        : hasGovBloc
                        ? () => context.read<GovernanceBloc>().add(
                            GovernanceWatchCancelled(id: w.id, kind: 'watch'),
                          )
                        : null,
                  ),
              ],
            ),
            const SizedBox(height: 4),
          ],
          for (final wu in wakeups) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    '[复查] ${wu.wakeKey}: ${wu.about} → ${formatWatchOwnerTarget(wu.ownerKind, wu.ownerId)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                ),
                if (wu.canCancel)
                  WatchCancelButton(
                    buttonKey: Key('shell.integrations.wakeup.cancel.${wu.id}'),
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    canCancel: wu.canCancel,
                    isCancelling: effectiveCancellingKeys.contains(
                      wu.cancelKey,
                    ),
                    kind: 'wakeup',
                    itemName: wu.wakeKey,
                    ownerLabel: formatWatchOwnerTarget(
                      wu.ownerKind,
                      wu.ownerId,
                    ),
                    onConfirmed: cancelWakeup != null
                        ? () => cancelWakeup(wu.id)
                        : hasGovBloc
                        ? () => context.read<GovernanceBloc>().add(
                            GovernanceWatchCancelled(id: wu.id, kind: 'wakeup'),
                          )
                        : null,
                  ),
              ],
            ),
            const SizedBox(height: 4),
          ],
        ],
      ),
    );
  }
}
