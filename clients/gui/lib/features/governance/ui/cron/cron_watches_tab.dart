import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/app_divider.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/search_result_status.dart';
import '../../../../core/widgets/stage_scaffold.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../../../../core/widgets/watch_cancel_controls.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../tickets/ui/shared/ticket_actions.dart';
import '../../state/governance_search_query.dart';
import '../shared/plan_selector_field.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Option A secondary tab inside `CronStage` displaying all runtime pending
/// one-shot wakeups (`ScheduledWakeupView`) and active external watches
/// (`ExternalWatchView`) with search, ETA, owner jump links, and cancel actions.
class CronWatchesTab extends StatefulWidget {
  final List<ScheduledWakeupView> wakeups;
  final List<ExternalWatchView> watches;
  final Set<String> cancellingWatchKeys;
  final VoidCallback onRefresh;
  final ValueChanged<String> onCancelWakeup;
  final ValueChanged<String> onCancelWatch;
  final DateTime? now;

  const CronWatchesTab({
    super.key,
    required this.wakeups,
    required this.watches,
    this.cancellingWatchKeys = const {},
    required this.onRefresh,
    required this.onCancelWakeup,
    required this.onCancelWatch,
    this.now,
  });

  @override
  State<CronWatchesTab> createState() => _CronWatchesTabState();
}

class _CronWatchesTabState extends State<CronWatchesTab> {
  String _searchQuery = '';

  String _ownerLabel(
    List<PlanSummary> plans,
    String ownerKind,
    String ownerId,
  ) {
    if (ownerKind == 'plan') {
      final planId = int.tryParse(ownerId);
      if (planId != null && planId > 0) {
        return '计划：${resolvePlanTitle(plans, planId)}';
      }
    }
    return formatWatchOwnerTarget(ownerKind, ownerId);
  }

  void _openOwner(BuildContext context, String ownerKind, String ownerId) {
    if (ownerKind == 'plan') {
      final planId = int.tryParse(ownerId);
      if (planId != null && planId > 0) {
        context.read<PlansBloc?>()?.add(PlanSelected(planId));
        context.read<ShellLayoutCubit?>()?.openWork(mode: 'plans');
      }
      return;
    }
    if (ownerKind == 'ticket' && ownerId.trim().isNotEmpty) {
      openTicketInRightPanel(context, ownerId.trim());
    }
  }

  bool _canOpenOwner(String ownerKind, String ownerId) {
    if (ownerKind == 'plan') {
      final planId = int.tryParse(ownerId);
      return planId != null && planId > 0;
    }
    return ownerKind == 'ticket' && ownerId.trim().isNotEmpty;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final plans = maybeWatchPlans(context);
    final refNow = widget.now ?? DateTime.now();

    final pendingWakeups =
        widget.wakeups.where((w) => w.status == 'pending').toList()
          ..sort((a, b) => a.wakeAt.compareTo(b.wakeAt));
    final activeWatches = widget.watches
        .where((w) => w.status == 'active')
        .toList();

    final parsedQuery = parseWatchWakeupSearchQuery(_searchQuery);
    final filteredWakeups = pendingWakeups
        .where(
          (wu) => matchesWakeupSearchQuery(
            parsedQuery,
            wu,
            ownerTitle: wu.ownerKind == 'plan'
                ? resolvePlanTitle(plans, int.tryParse(wu.ownerId))
                : null,
          ),
        )
        .toList();
    final filteredWatches = activeWatches
        .where(
          (w) => matchesWatchSearchQuery(
            parsedQuery,
            w,
            ownerTitle: w.ownerKind == 'plan'
                ? resolvePlanTitle(plans, int.tryParse(w.ownerId))
                : null,
          ),
        )
        .toList();

    final totalCount = pendingWakeups.length + activeWatches.length;
    final filteredTotal = filteredWakeups.length + filteredWatches.length;
    final countLabel = parsedQuery.hasActiveFilters
        ? '活跃中 · $filteredTotal / $totalCount'
        : '活跃中 · $totalCount';

    return Column(
      key: const Key('shell.cron.watchesTab'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Toolbar matching PluginsStage rhythm
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: tokens.softCard,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
              ),
              child: Text(
                countLabel,
                key: const Key('shell.cron.watches.countPill'),
                style: theme.typography.body.xs.copyWith(
                  fontWeight: FontWeight.w500,
                  color: tokens.textPrimary,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 380),
                  child: StructuredSearchBar(
                    query: _searchQuery,
                    schema: kWatchWakeupSearchSchema,
                    facets: buildWatchWakeupSearchFacets(
                      pendingWakeups,
                      activeWatches,
                    ),
                    fieldKey: const Key('shell.cron.watches.search'),
                    clearButtonKey: const Key(
                      'shell.cron.watches.search.clear',
                    ),
                    filterToggleKey: const Key(
                      'shell.cron.watches.filterToggle',
                    ),
                    suggestionsKey: const Key('shell.cron.watches.suggestions'),
                    activeFiltersKey: const Key(
                      'shell.cron.watches.activeFilters',
                    ),
                    suggestionKeyPrefix: 'shell.cron.watches.suggestion',
                    chipKeyPrefix: 'shell.cron.watches.chip',
                    hint: '搜索复查或监听，或输入 type: owner:…',
                    onQueryChanged: (q) => setState(() => _searchQuery = q),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            AppIconButton(
              key: const Key('shell.cron.watches.refresh'),
              semanticLabel: '刷新监听与复查',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress: widget.onRefresh,
              child: const Icon(LucideIcons.refreshCw, size: 15),
            ),
          ],
        ),
        const SizedBox(height: 16),

        if (totalCount == 0)
          const StageEmptyCard(
            cardKey: Key('shell.cron.watches.empty'),
            icon: LucideIcons.bellRing,
            title: '暂无待触发复查或活跃监听',
            description:
                '当计划或工单会话等待 CI、外部变更或延迟检查时，会自动在此显示一次性复查与外部监听，方便统一查看和取消。',
          )
        else if (filteredTotal == 0)
          Container(
            key: const Key('shell.cron.watches.emptyFiltered'),
            width: double.infinity,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: tokens.softCard,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
              border: Border.all(color: tokens.borderSubtle),
            ),
            child: Column(
              children: [
                SearchResultStatus(
                  message: '未找到匹配的复查或监听',
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.textTertiary,
                  ),
                ),
                const SizedBox(height: 10),
                SaButton.custom(
                  key: const Key('shell.cron.watches.clearFilters'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => setState(() => _searchQuery = ''),
                  child: const Text('清除筛选'),
                ),
              ],
            ),
          )
        else ...[
          if (filteredWakeups.isNotEmpty) ...[
            Text(
              '待触发复查 · ${filteredWakeups.length}',
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                color: tokens.elevated,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
                border: Border.all(color: tokens.borderSubtle),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (var i = 0; i < filteredWakeups.length; i++) ...[
                    if (i > 0) const AppDivider(),
                    _WakeupRow(
                      wakeup: filteredWakeups[i],
                      scheduleLabel: formatWakeupSchedule(
                        filteredWakeups[i].wakeAt,
                        now: refNow,
                      ),
                      ownerLabel: _ownerLabel(
                        plans,
                        filteredWakeups[i].ownerKind,
                        filteredWakeups[i].ownerId,
                      ),
                      isCancelling: widget.cancellingWatchKeys.contains(
                        filteredWakeups[i].cancelKey,
                      ),
                      onOpenOwner:
                          _canOpenOwner(
                            filteredWakeups[i].ownerKind,
                            filteredWakeups[i].ownerId,
                          )
                          ? () => _openOwner(
                              context,
                              filteredWakeups[i].ownerKind,
                              filteredWakeups[i].ownerId,
                            )
                          : null,
                      onCancel: () =>
                          widget.onCancelWakeup(filteredWakeups[i].id),
                    ),
                  ],
                ],
              ),
            ),
          ],
          if (filteredWakeups.isNotEmpty && filteredWatches.isNotEmpty)
            const SizedBox(height: 18),
          if (filteredWatches.isNotEmpty) ...[
            Text(
              '活跃外部监听 · ${filteredWatches.length}',
              style: theme.typography.body.xs.copyWith(
                fontWeight: FontWeight.w600,
                color: tokens.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                color: tokens.elevated,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
                border: Border.all(color: tokens.borderSubtle),
              ),
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (var i = 0; i < filteredWatches.length; i++) ...[
                    if (i > 0) const AppDivider(),
                    _WatchRow(
                      watch: filteredWatches[i],
                      ownerLabel: _ownerLabel(
                        plans,
                        filteredWatches[i].ownerKind,
                        filteredWatches[i].ownerId,
                      ),
                      isCancelling: widget.cancellingWatchKeys.contains(
                        filteredWatches[i].cancelKey,
                      ),
                      onOpenOwner:
                          _canOpenOwner(
                            filteredWatches[i].ownerKind,
                            filteredWatches[i].ownerId,
                          )
                          ? () => _openOwner(
                              context,
                              filteredWatches[i].ownerKind,
                              filteredWatches[i].ownerId,
                            )
                          : null,
                      onCancel: () =>
                          widget.onCancelWatch(filteredWatches[i].id),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ],
    );
  }
}

class _WakeupRow extends StatelessWidget {
  final ScheduledWakeupView wakeup;
  final String scheduleLabel;
  final String ownerLabel;
  final bool isCancelling;
  final VoidCallback? onOpenOwner;
  final VoidCallback onCancel;

  const _WakeupRow({
    required this.wakeup,
    required this.scheduleLabel,
    required this.ownerLabel,
    required this.isCancelling,
    required this.onOpenOwner,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Padding(
      key: Key('shell.cron.wakeup.${wakeup.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: tokens.softCard,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            ),
            alignment: Alignment.center,
            child: Icon(LucideIcons.clock, size: 18, color: tokens.textPrimary),
          ),
          const SizedBox(width: 14),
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
                      wakeup.wakeKey,
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    _SubtleTag(label: '一次性复查'),
                    if (wakeup.autoChainCount > 1)
                      _SubtleTag(label: '第 ${wakeup.autoChainCount} 轮'),
                  ],
                ),
                if (wakeup.about.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    wakeup.about,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                ],
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      scheduleLabel,
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11.5,
                        color: tokens.textTertiary,
                      ),
                    ),
                    Text(
                      '·',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11.5,
                        color: tokens.textTertiary,
                      ),
                    ),
                    _OwnerLink(
                      controlKey: Key(
                        'shell.cron.wakeup.openOwner.${wakeup.id}',
                      ),
                      label: ownerLabel,
                      onTap: onOpenOwner,
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (wakeup.canCancel) ...[
            const SizedBox(width: 12),
            WatchCancelButton(
              buttonKey: Key('shell.cron.wakeup.cancel.${wakeup.id}'),
              canCancel: wakeup.canCancel,
              isCancelling: isCancelling,
              kind: 'wakeup',
              itemName: wakeup.wakeKey,
              ownerLabel: ownerLabel,
              onConfirmed: onCancel,
            ),
          ],
        ],
      ),
    );
  }
}

class _WatchRow extends StatelessWidget {
  final ExternalWatchView watch;
  final String ownerLabel;
  final bool isCancelling;
  final VoidCallback? onOpenOwner;
  final VoidCallback onCancel;

  const _WatchRow({
    required this.watch,
    required this.ownerLabel,
    required this.isCancelling,
    required this.onOpenOwner,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final hasError = watch.lastError != null && watch.lastError!.isNotEmpty;
    return Padding(
      key: Key('shell.cron.watch.${watch.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: tokens.softCard,
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusMd),
            ),
            alignment: Alignment.center,
            child: Icon(
              watch.mode == 'mcp_poll'
                  ? LucideIcons.refreshCw
                  : LucideIcons.bellRing,
              size: 18,
              color: hasError ? tokens.dangerText : tokens.textPrimary,
            ),
          ),
          const SizedBox(width: 14),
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
                      watch.label,
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textPrimary,
                      ),
                    ),
                    _SubtleTag(label: watchModeLabel(watch.mode)),
                    _SubtleTag(label: watchTriggerModeLabel(watch.triggerMode)),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '来源：${watch.integrationId}${watch.mode == 'mcp_poll' ? ' · 每 ${watch.intervalSec} 秒检测' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.body.xs.copyWith(
                    color: tokens.textSecondary,
                  ),
                ),
                if (hasError) ...[
                  const SizedBox(height: 3),
                  Text(
                    '最近异常：${watch.lastError}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.dangerText,
                    ),
                  ),
                ],
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (watch.lastPolledAt != null) ...[
                      Text(
                        '上次检测 ${formatTimestampShort(watch.lastPolledAt!)}',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11.5,
                          color: tokens.textTertiary,
                        ),
                      ),
                      Text(
                        '·',
                        style: theme.typography.body.xs.copyWith(
                          fontSize: 11.5,
                          color: tokens.textTertiary,
                        ),
                      ),
                    ],
                    _OwnerLink(
                      controlKey: Key('shell.cron.watch.openOwner.${watch.id}'),
                      label: ownerLabel,
                      onTap: onOpenOwner,
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (watch.canCancel) ...[
            const SizedBox(width: 12),
            WatchCancelButton(
              buttonKey: Key('shell.cron.watch.cancel.${watch.id}'),
              canCancel: watch.canCancel,
              isCancelling: isCancelling,
              kind: 'watch',
              itemName: watch.label,
              ownerLabel: ownerLabel,
              onConfirmed: onCancel,
            ),
          ],
        ],
      ),
    );
  }
}

class _SubtleTag extends StatelessWidget {
  final String label;

  const _SubtleTag({required this.label});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: tokens.softCard,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      ),
      child: Text(
        label,
        style: theme.typography.body.xs.copyWith(
          fontSize: 10.5,
          color: tokens.textSecondary,
        ),
      ),
    );
  }
}

class _OwnerLink extends StatelessWidget {
  final Key controlKey;
  final String label;
  final VoidCallback? onTap;

  const _OwnerLink({
    required this.controlKey,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    if (onTap == null) {
      return Text(
        label,
        style: theme.typography.body.xs.copyWith(
          fontSize: 11.5,
          color: tokens.textTertiary,
        ),
      );
    }
    return FocusableInteractiveControl(
      key: controlKey,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      semanticLabel: '打开$label',
      onTap: onTap,
      child: MinTargetBox(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 11.5,
                    color: tokens.link,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(width: 2),
              Icon(LucideIcons.arrowUpRight, size: 11, color: tokens.link),
            ],
          ),
        ),
      ),
    );
  }
}
