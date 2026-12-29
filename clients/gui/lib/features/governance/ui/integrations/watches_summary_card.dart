import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../state/governance_bloc.dart';

/// Shared summary card showing active external watches and scheduled wakeups.
class WatchesSummaryCard extends StatelessWidget {
  final List<ExternalWatchView> watches;
  final List<ScheduledWakeupView> wakeups;
  final bool isAdmin;

  const WatchesSummaryCard({
    super.key,
    required this.watches,
    this.wakeups = const [],
    required this.isAdmin,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    if (watches.isEmpty && wakeups.isEmpty) {
      return const SizedBox.shrink();
    }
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
              Icon(
                FLucideIcons.bellRing,
                size: 14,
                color: tokens.textSecondary,
              ),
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
                if (isAdmin)
                  FButton(
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () => context.read<GovernanceBloc>().add(
                      GovernanceWatchCancelled(id: w.id, kind: 'watch'),
                    ),
                    child: const Text('取消'),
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
                if (isAdmin)
                  FButton(
                    variant: FButtonVariant.ghost,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () => context.read<GovernanceBloc>().add(
                      GovernanceWatchCancelled(id: wu.id, kind: 'wakeup'),
                    ),
                    child: const Text('取消'),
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
