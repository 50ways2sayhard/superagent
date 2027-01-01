import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/app_tooltip.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/list_page_scaffold.dart';
import '../../../../core/widgets/motion_preferences.dart';
import '../../../../core/widgets/structured_search_bar.dart';
import '../../../../core/widgets/watch_cancel_controls.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../tickets/ui/shared/ticket_actions.dart';
import '../../state/governance_search_query.dart';
import '../shared/plan_selector_field.dart';

/// Secondary tab inside `CronStage` displaying all runtime pending one-shot
/// wakeups (`ScheduledWakeupView`) and active external watches
/// (`ExternalWatchView`) as hairline-separated rows with ETA, owner jump links,
/// and cancel actions.
class CronWatchesTab extends StatefulWidget {
  final List<ScheduledWakeupView> wakeups;
  final List<ExternalWatchView> watches;
  final Set<String> cancellingWatchKeys;
  final VoidCallback onRefresh;
  final ValueChanged<String> onCancelWakeup;
  final ValueChanged<String> onCancelWatch;
  final DateTime? now;

  /// When `false`, hides the internal toolbar because the parent stage
  /// (`CronStage`) already hosts search & refresh in its unified toolbar.
  final bool showToolbar;

  /// Externally controlled search query when [showToolbar] is `false`.
  final String? searchQuery;

  /// Optional callback fired when clicking clear filters in controlled mode.
  final VoidCallback? onClearFilters;

  const CronWatchesTab({
    super.key,
    required this.wakeups,
    required this.watches,
    this.cancellingWatchKeys = const {},
    required this.onRefresh,
    required this.onCancelWakeup,
    required this.onCancelWatch,
    this.now,
    this.showToolbar = true,
    this.searchQuery,
    this.onClearFilters,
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
    final sa = context.saTokens;
    final reducedMotion = !shouldRunRepeatingMotion(context);
    final plans = maybeWatchPlans(context);
    final refNow = widget.now ?? DateTime.now();

    final pendingWakeups =
        widget.wakeups.where((w) => w.status == 'pending').toList()
          ..sort((a, b) => a.wakeAt.compareTo(b.wakeAt));
    final activeWatches = widget.watches
        .where((w) => w.status == 'active')
        .toList();

    final activeQuery = widget.searchQuery ?? _searchQuery;
    final parsedQuery = parseWatchWakeupSearchQuery(activeQuery);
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

    void clearFilters() {
      if (widget.onClearFilters != null) {
        widget.onClearFilters!();
      } else {
        setState(() => _searchQuery = '');
      }
    }

    Widget sectionHeading(String title) => Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: sa.outlineVariant)),
      ),
      child: Text(
        title,
        style: SaTypography.labelSm.copyWith(
          fontSize: 12,
          color: sa.onSurfaceVariant,
          fontWeight: SaTypography.weightMedium,
        ),
      ),
    );

    return Column(
      key: const Key('shell.cron.watchesTab'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showToolbar) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Flexible(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 160,
                    maxWidth: 300,
                  ),
                  child: StructuredSearchBar(
                    query: activeQuery,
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
              const Spacer(),
              Text(
                countLabel,
                key: const Key('shell.cron.watches.countPill'),
                style: buildMonoTextStyle(
                  fontSize: 11.5,
                  color: sa.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(width: 8),
              AppTooltip(
                message: '刷新监听与复查',
                child: FocusableInteractiveControl(
                  key: const Key('shell.cron.watches.refresh'),
                  semanticLabel: '刷新监听与复查',
                  borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                  onTap: widget.onRefresh,
                  builder: (_, hovered, focused) => SaAnimatedSurface(
                    baseColor: sa.surface,
                    color: hovered
                        ? sa.surfaceContainerHigh
                        : sa.surfaceContainer,
                    borderColor: focused ? sa.outline : sa.outlineVariant,
                    borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
                    width: 30,
                    height: 30,
                    child: Center(
                      child: Icon(
                        LucideIcons.refreshCw,
                        size: 13.5,
                        color: hovered ? sa.onSurface : sa.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
        ],

        if (totalCount == 0)
          const ListPageEmptyState(
            key: Key('shell.cron.watches.empty'),
            title: '暂无待触发复查或活跃监听',
            description: '当计划或工单会话等待 CI、外部变更或延迟检查时，会自动在此显示一次性复查与外部监听。',
          )
        else if (filteredTotal == 0)
          ListPageEmptyState(
            key: const Key('shell.cron.watches.emptyFiltered'),
            title: '未找到匹配的复查或监听',
            action: SaButton.custom(
              key: const Key('shell.cron.watches.clearFilters'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: clearFilters,
              child: const Text('清除筛选'),
            ),
          )
        else ...[
          if (filteredWakeups.isNotEmpty) ...[
            sectionHeading('待触发复查 · ${filteredWakeups.length}'),
            for (final wu in filteredWakeups)
              Container(
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: sa.outlineVariant)),
                ),
                child: _WakeupRow(
                  wakeup: wu,
                  reducedMotion: reducedMotion,
                  scheduleLabel: formatWakeupSchedule(wu.wakeAt, now: refNow),
                  ownerLabel: _ownerLabel(plans, wu.ownerKind, wu.ownerId),
                  isCancelling: widget.cancellingWatchKeys.contains(
                    wu.cancelKey,
                  ),
                  onOpenOwner: _canOpenOwner(wu.ownerKind, wu.ownerId)
                      ? () => _openOwner(context, wu.ownerKind, wu.ownerId)
                      : null,
                  onCancel: () => widget.onCancelWakeup(wu.id),
                ),
              ),
          ],
          if (filteredWakeups.isNotEmpty && filteredWatches.isNotEmpty)
            const SizedBox(height: 20),
          if (filteredWatches.isNotEmpty) ...[
            sectionHeading('活跃外部监听 · ${filteredWatches.length}'),
            for (final w in filteredWatches)
              Container(
                decoration: BoxDecoration(
                  border: Border(bottom: BorderSide(color: sa.outlineVariant)),
                ),
                child: _WatchRow(
                  watch: w,
                  reducedMotion: reducedMotion,
                  ownerLabel: _ownerLabel(plans, w.ownerKind, w.ownerId),
                  isCancelling: widget.cancellingWatchKeys.contains(
                    w.cancelKey,
                  ),
                  onOpenOwner: _canOpenOwner(w.ownerKind, w.ownerId)
                      ? () => _openOwner(context, w.ownerKind, w.ownerId)
                      : null,
                  onCancel: () => widget.onCancelWatch(w.id),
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
  final bool reducedMotion;
  final String scheduleLabel;
  final String ownerLabel;
  final bool isCancelling;
  final VoidCallback? onOpenOwner;
  final VoidCallback onCancel;

  const _WakeupRow({
    required this.wakeup,
    required this.reducedMotion,
    required this.scheduleLabel,
    required this.ownerLabel,
    required this.isCancelling,
    required this.onOpenOwner,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Padding(
      key: Key('shell.cron.wakeup.${wakeup.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: SaStatusDot(
              kind: SaStatusKind.pending,
              size: 7,
              reducedMotionOverride: reducedMotion,
            ),
          ),
          const SizedBox(width: 10),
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
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: SaTypography.weightMedium,
                        color: t.onSurface,
                        height: 1.35,
                      ),
                    ),
                    const SaBadge(
                      label: '一次性复查',
                      variant: SaBadgeVariant.neutral,
                    ),
                    if (wakeup.autoChainCount > 1)
                      SaBadge(
                        label: '第 ${wakeup.autoChainCount} 轮',
                        variant: SaBadgeVariant.neutral,
                      ),
                  ],
                ),
                if (wakeup.about.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    wakeup.about,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: t.onSurfaceVariant,
                      height: 1.35,
                    ),
                  ),
                ],
                const SizedBox(height: 3),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      scheduleLabel,
                      style: buildMonoTextStyle(
                        fontSize: 11.5,
                        color: t.onSurfaceVariant,
                      ),
                    ),
                    Text(
                      '·',
                      style: buildMonoTextStyle(
                        fontSize: 11.5,
                        color: t.onSurfaceVariant,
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
  final bool reducedMotion;
  final String ownerLabel;
  final bool isCancelling;
  final VoidCallback? onOpenOwner;
  final VoidCallback onCancel;

  const _WatchRow({
    required this.watch,
    required this.reducedMotion,
    required this.ownerLabel,
    required this.isCancelling,
    required this.onOpenOwner,
    required this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final tokens = context.visualTokens;
    final hasError = watch.lastError != null && watch.lastError!.isNotEmpty;
    return Padding(
      key: Key('shell.cron.watch.${watch.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: SaStatusDot(
              kind: hasError ? SaStatusKind.blocked : SaStatusKind.running,
              size: 7,
              reducedMotionOverride: reducedMotion,
            ),
          ),
          const SizedBox(width: 10),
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
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: SaTypography.weightMedium,
                        color: t.onSurface,
                        height: 1.35,
                      ),
                    ),
                    SaBadge(
                      label: watchModeLabel(watch.mode),
                      variant: SaBadgeVariant.neutral,
                    ),
                    SaBadge(
                      label: watchTriggerModeLabel(watch.triggerMode),
                      variant: SaBadgeVariant.neutral,
                    ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  '来源：${watch.integrationId}${watch.mode == 'mcp_poll' ? ' · 每 ${watch.intervalSec} 秒检测' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: t.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
                if (hasError) ...[
                  const SizedBox(height: 2),
                  Text(
                    '最近异常：${watch.lastError}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: tokens.dangerText,
                      height: 1.35,
                    ),
                  ),
                ],
                const SizedBox(height: 3),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (watch.lastPolledAt != null) ...[
                      Text(
                        '上次检测 ${formatTimestampShort(watch.lastPolledAt!)}',
                        style: buildMonoTextStyle(
                          fontSize: 11.5,
                          color: t.onSurfaceVariant,
                        ),
                      ),
                      Text(
                        '·',
                        style: buildMonoTextStyle(
                          fontSize: 11.5,
                          color: t.onSurfaceVariant,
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
    final tokens = context.visualTokens;
    final t = context.saTokens;
    if (onTap == null) {
      return Text(
        label,
        style: buildMonoTextStyle(fontSize: 11.5, color: t.onSurfaceVariant),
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
                  style: TextStyle(
                    fontSize: 11.5,
                    color: tokens.link,
                    fontWeight: FontWeight.w500,
                    height: 1.3,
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
