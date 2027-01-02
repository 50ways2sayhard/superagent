import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/platform/system_fonts.dart';
import '../../../core/state/async_data_slice.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/async_state_widgets.dart';
import '../../../core/widgets/copyable_command_chip.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/list_page_scaffold.dart';
import '../../../core/widgets/semantic_heading.dart';
import '../../../core/widgets/stage_scaffold.dart';
import '../../../core/widgets/status_indicators.dart';
import '../../connect/state/connection_bloc.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../state/insights_bloc.dart';

import 'package:superagent_ui/superagent_ui.dart';

export '../state/insights_bloc.dart' show ObservabilitySubTab;

const _journalFilterOptions = <(String label, String prefix)>[
  ('全部', ''),
  ('工单', 'ticket.'),
  ('派单', 'assignment.'),
  ('排查', 'debug.'),
  ('控制', 'control.'),
];

const _queueFilterOptions = <(String label, String value)>[
  ('全部队列', 'all'),
  (effectQueueLabel, 'effect'),
  (outboxQueueLabel, 'outbox'),
];

const _queueStateFilterOptions = <(String label, String value)>[
  ('全部状态', 'all'),
  ('待处理', 'pending'),
  ('重试中', 'retrying'),
  ('已失败', 'dead'),
];

const int _initialVisibleTickets = 10;
const int _queuesPageStep = 20;
const int _journalPageStep = 40;

/// 系统健康、用量 KPI、异常一键恢复与管理员只读排查面板
class ObservabilityStage extends StatefulWidget {
  const ObservabilityStage({
    super.key,
    required this.conn,
    required this.insights,
    required this.scrollController,
    this.initialTab = ObservabilitySubTab.overview,
  });

  final HubConnectionState conn;
  final InsightsState insights;
  final ScrollController scrollController;
  final ObservabilitySubTab initialTab;

  @override
  State<ObservabilityStage> createState() => _ObservabilityStageState();
}

class _ObservabilityStageState extends State<ObservabilityStage> {
  static const _dismissUndoDuration = Duration(seconds: 5);

  late ObservabilitySubTab _activeTab;
  bool _showAllTickets = false;
  String? _bundleCopiedHint;
  final Map<({String kind, int id}), Timer> _pendingDismissals = {};
  final Set<({String kind, int id})> _committedDismissals = {};
  VoidCallback? _activeUndoToastDismiss;
  InsightsBloc? _insightsBloc;
  bool _activated = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bloc = context.read<InsightsBloc>();
    _insightsBloc = bloc;
    if (!_activated) {
      _activated = true;
      final isAdmin = widget.conn.user?.admin == true;
      final effectiveTab =
          (!isAdmin && _activeTab == ObservabilitySubTab.diagnostics)
          ? ObservabilitySubTab.overview
          : _activeTab;
      bloc.add(InsightsObservabilityTabActivated(effectiveTab));
    }
  }

  ({String kind, int id})? _parseHealthTargetId(String? targetId) {
    if (targetId == null) return null;
    final sep = targetId.indexOf(':');
    if (sep <= 0 || sep >= targetId.length - 1) return null;
    final id = int.tryParse(targetId.substring(sep + 1));
    if (id == null) return null;
    return (kind: targetId.substring(0, sep), id: id);
  }

  @override
  void didUpdateWidget(covariant ObservabilityStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final activeKeys = {
      for (final item in widget.conn.hubStatus?.items ?? const [])
        if (item.healthActionKind != null && item.id != null)
          (kind: item.healthActionKind!, id: item.id!),
    };
    if (_pendingDismissals.isNotEmpty) {
      final vanished = [
        for (final k in _pendingDismissals.keys)
          if (!activeKeys.contains(k)) k,
      ];
      for (final k in vanished) {
        _pendingDismissals.remove(k)?.cancel();
      }
      if (vanished.isNotEmpty && _pendingDismissals.isEmpty) {
        _activeUndoToastDismiss?.call();
        _activeUndoToastDismiss = null;
      }
    }
    if (_committedDismissals.isNotEmpty) {
      final healthDismissFailed =
          widget.insights.saveErrorNonce != oldWidget.insights.saveErrorNonce &&
          widget.insights.lastSaveAction == 'health.dismiss';
      if (!widget.conn.isConnected ||
          (widget.conn.errorMessage != null &&
              widget.conn.errorMessage != oldWidget.conn.errorMessage)) {
        _committedDismissals.clear();
      } else if (healthDismissFailed) {
        final failedKey = _parseHealthTargetId(
          widget.insights.lastSaveTargetId,
        );
        if (failedKey != null) {
          _committedDismissals.remove(failedKey);
        } else {
          _committedDismissals.clear();
        }
      }
      _committedDismissals.removeWhere((k) => !activeKeys.contains(k));
    }
  }

  @override
  void dispose() {
    _activeUndoToastDismiss?.call();
    _activeUndoToastDismiss = null;
    final bloc = _insightsBloc;
    final activeBloc = (bloc != null && !bloc.isClosed) ? bloc : null;
    final pending = _pendingDismissals.entries.toList();
    _pendingDismissals.clear();
    _committedDismissals.clear();
    for (final entry in pending) {
      entry.value.cancel();
      activeBloc?.add(
        InsightsHealthItemDismissed(kind: entry.key.kind, id: entry.key.id),
      );
    }
    activeBloc?.add(const InsightsObservabilityStageDeactivated());
    super.dispose();
  }

  void _flushPendingDismissals(InsightsBloc bloc) {
    if (_pendingDismissals.isEmpty) return;
    _activeUndoToastDismiss?.call();
    _activeUndoToastDismiss = null;
    final activeBloc = !bloc.isClosed ? bloc : null;
    final pending = _pendingDismissals.entries.toList();
    _pendingDismissals.clear();
    for (final entry in pending) {
      entry.value.cancel();
      _committedDismissals.add(entry.key);
      activeBloc?.add(
        InsightsHealthItemDismissed(kind: entry.key.kind, id: entry.key.id),
      );
    }
  }

  void _scheduleHealthDismiss(BuildContext context, HubStatusItem item) {
    final kind = item.healthActionKind;
    final id = item.id;
    if (kind == null || id == null) return;
    final key = (kind: kind, id: id);
    if (_pendingDismissals.containsKey(key)) return;
    final bloc = context.read<InsightsBloc>();
    _insightsBloc = bloc;
    final toast = ActionToastScope.maybeOf(context);
    if (toast == null) {
      setState(() {
        _flushPendingDismissals(bloc);
        _committedDismissals.add(key);
      });
      if (!bloc.isClosed) {
        bloc.add(InsightsHealthItemDismissed(kind: key.kind, id: key.id));
      }
      return;
    }
    final timer = Timer(_dismissUndoDuration, () {
      _commitPendingDismiss(key, bloc);
    });
    setState(() {
      _flushPendingDismissals(bloc);
      _pendingDismissals[key] = timer;
    });
    _activeUndoToastDismiss = toast.showUndo(
      message: '已忽略「${healthKindLabel(item.kind)}」告警',
      duration: _dismissUndoDuration,
      onUndo: () => _undoPendingDismiss(key),
    );
  }

  void _undoPendingDismiss(({String kind, int id}) key) {
    final timer = _pendingDismissals.remove(key);
    timer?.cancel();
    if (_pendingDismissals.isEmpty) {
      _activeUndoToastDismiss = null;
    }
    if (timer != null && mounted) {
      setState(() {});
    }
  }

  void _commitPendingDismiss(({String kind, int id}) key, InsightsBloc bloc) {
    final timer = _pendingDismissals.remove(key);
    if (timer == null) return;
    if (_pendingDismissals.isEmpty) {
      _activeUndoToastDismiss = null;
    }
    if (mounted) {
      setState(() {
        _committedDismissals.add(key);
      });
    }
    if (!bloc.isClosed) {
      bloc.add(InsightsHealthItemDismissed(kind: key.kind, id: key.id));
    }
  }

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTab;
  }

  void _selectTab(ObservabilitySubTab next) {
    if (_activeTab == next) return;
    setState(() {
      _activeTab = next;
    });
    context.read<InsightsBloc>().add(InsightsObservabilityTabActivated(next));
    if (widget.scrollController.hasClients &&
        widget.scrollController.offset > 0) {
      widget.scrollController.jumpTo(0);
    }
  }

  void _openTicket(BuildContext context, String ticketId) {
    openTicketInRightPanel(context, ticketId);
  }

  Future<void> _copyExportedBundle(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() {
      _bundleCopiedHint = '已复制脱敏诊断包到剪贴板 (${text.length} 字符)';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final conn = widget.conn;
    final insights = widget.insights;
    final usage = insights.usage;
    final hubStatus = conn.hubStatus;
    final statusItems = hubStatus?.items ?? const [];
    final visibleStatusItems = statusItems.where((item) {
      final kind = item.healthActionKind;
      final id = item.id;
      if (kind == null || id == null) return true;
      final key = (kind: kind, id: id);
      return !_pendingDismissals.containsKey(key) &&
          !_committedDismissals.contains(key);
    }).toList();
    final isAdmin = conn.user?.admin == true;
    final effectiveTab =
        (!isAdmin && _activeTab == ObservabilitySubTab.diagnostics)
        ? ObservabilitySubTab.overview
        : _activeTab;
    final doctorAnomalies = isAdmin && insights.debugDoctor != null
        ? insights.debugDoctor!.failCount + insights.debugDoctor!.warnCount
        : 0;
    final anomalyCount = visibleStatusItems.length + doctorAnomalies;

    final showKpiSkeleton =
        (insights.isLoading && !insights.hasLoaded) ||
        (insights.isUsageLoading && !insights.hasUsageLoaded);
    final sortedTickets = [...usage.tickets]
      ..sort((a, b) => b.costUsd.compareTo(a.costUsd));
    final visibleTickets = _showAllTickets
        ? sortedTickets
        : sortedTickets.take(_initialVisibleTickets).toList();

    final sa = context.saTokens;
    final monoMuted = buildMonoTextStyle(
      fontSize: 11.5,
      height: 1.3,
      color: sa.onSurfaceVariant,
    );

    final subTabs = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SegmentedPillControl<ObservabilitySubTab>(
        key: const Key('shell.observability.subTabs'),
        selected: effectiveTab,
        onSelected: _selectTab,
        items: [
          const SegmentedPillItem<ObservabilitySubTab>(
            key: Key('shell.observability.tab.overview'),
            value: ObservabilitySubTab.overview,
            label: '概览与成本',
          ),
          SegmentedPillItem<ObservabilitySubTab>(
            key: const Key('shell.observability.tab.health'),
            value: ObservabilitySubTab.health,
            label: '健康与自检',
            trailing: anomalyCount > 0
                // live-region-static
                ? Container(
                    key: const Key('shell.observability.healthAnomalyBadge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 0.5,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.dangerSurface,
                      borderRadius: BorderRadius.circular(SaTokens.radiusFull),
                      border: Border.all(color: tokens.alertBorder),
                    ),
                    child: Text(
                      '$anomalyCount',
                      style: buildMonoTextStyle(
                        fontSize: 10,
                        color: tokens.dangerText,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ).copyWith(fontWeight: FontWeight.w700),
                    ),
                  )
                : null,
          ),
          if (isAdmin)
            const SegmentedPillItem<ObservabilitySubTab>(
              key: Key('shell.observability.tab.diagnostics'),
              value: ObservabilitySubTab.diagnostics,
              label: '队列与事件流',
            ),
        ],
      ),
    );

    return BlocListener<InsightsBloc, InsightsState>(
      listenWhen: (previous, current) =>
          previous.bundleExportNonce != current.bundleExportNonce &&
          current.lastExportedBundle != null,
      listener: (context, state) {
        final bundle = state.lastExportedBundle;
        if (bundle != null) {
          _copyExportedBundle(bundle);
        }
      },
      child: ListPageScaffold(
        title: '健康与用量',
        subtitle: '系统运行健康探针、Token 与成本用量以及只读排查工具。',
        metrics: [
          ListPageMetric(
            dotKind: anomalyCount > 0
                ? SaStatusKind.blocked
                : (hubStatus != null
                      ? SaStatusKind.verified
                      : SaStatusKind.idle),
            count: anomalyCount,
            label: anomalyCount > 0 ? '项异常告警' : '异常告警',
            countColor: anomalyCount > 0 ? sa.error : sa.secondary,
          ),
          ListPageMetric(
            count: usage.runs,
            label: '运行轮次',
            countColor: sa.onSurface,
          ),
          ListPageMetric(
            count: sortedTickets.length,
            label: '有消耗工单',
            countColor: sa.onSurface,
          ),
        ],
        summaryTrailing: Text(
          '\$${usage.costUsd.toStringAsFixed(4)} · ${formatTokenCount(usage.inputTokens + usage.outputTokens)} Token',
          style: monoMuted.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        filterBar: subTabs,
        bodyBuilder: (_, layout) => ListView(
          key: const Key('shell.observabilityStage'),
          controller: widget.scrollController,
          padding: EdgeInsets.fromLTRB(
            layout.outerPad,
            0,
            layout.outerPad,
            layout.outerPad,
          ),
          children: [
            ListPageScaffold.centered(
              1020,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (effectiveTab == ObservabilitySubTab.overview)
                    ..._buildOverviewTab(
                      context: context,
                      theme: theme,
                      usageSlice: insights.usageSlice,
                      showKpiSkeleton: showKpiSkeleton,
                      sortedTickets: sortedTickets,
                      visibleTickets: visibleTickets,
                    )
                  else if (effectiveTab == ObservabilitySubTab.health)
                    ..._buildHealthTab(
                      context: context,
                      theme: theme,
                      conn: conn,
                      insights: insights,
                      hubStatus: hubStatus,
                      statusItems: visibleStatusItems,
                      isAdmin: isAdmin,
                    )
                  else if (isAdmin)
                    ..._buildDiagnosticsTab(
                      context: context,
                      theme: theme,
                      insights: insights,
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildOverviewTab({
    required BuildContext context,
    required AppThemeData theme,
    required AsyncDataSlice<UsageSummaryView> usageSlice,
    required bool showKpiSkeleton,
    required List<TicketUsageItem> sortedTickets,
    required List<TicketUsageItem> visibleTickets,
  }) {
    final remainingCount = sortedTickets.length - _initialVisibleTickets;
    Widget buildUsageContent({
      required UsageSummaryView usage,
      required bool showSkeleton,
    }) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            key: const Key('shell.observability.usageSummary'),
            spacing: 10,
            runSpacing: 10,
            children: [
              _KpiCard(
                label: '运行轮次',
                value: '${usage.runs} 次',
                icon: LucideIcons.play,
                isLoading: showSkeleton,
                skeletonKey: const Key('shell.observability.kpiSkeleton.runs'),
                skeletonWidth: 64,
              ),
              _KpiCard(
                label: '输入 / 输出 Token',
                value:
                    '${formatTokenCount(usage.inputTokens)} / ${formatTokenCount(usage.outputTokens)}',
                icon: LucideIcons.cpu,
                isLoading: showSkeleton,
                skeletonKey: const Key(
                  'shell.observability.kpiSkeleton.tokens',
                ),
                skeletonWidth: 112,
              ),
              _KpiCard(
                label: '累计花费',
                value: '\$${usage.costUsd.toStringAsFixed(4)}',
                icon: LucideIcons.coins,
                isLoading: showSkeleton,
                skeletonKey: const Key('shell.observability.kpiSkeleton.cost'),
                skeletonWidth: 84,
              ),
              _KpiCard(
                label: '总耗时',
                value: formatDurationHuman(usage.durationMs),
                icon: LucideIcons.clock,
                isLoading: showSkeleton,
                skeletonKey: const Key(
                  'shell.observability.kpiSkeleton.duration',
                ),
                skeletonWidth: 76,
              ),
            ],
          ),
          if (sortedTickets.isNotEmpty) ...[
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '按工单消耗排行（共 ${sortedTickets.length} 个）',
                    key: const Key('shell.observability.ticketRankingHeading'),
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (sortedTickets.length > _initialVisibleTickets)
                  Text(
                    '已显示 ${visibleTickets.length} / ${sortedTickets.length}',
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Container(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(color: context.saTokens.outlineVariant),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final t in visibleTickets)
                    Container(
                      key: Key('shell.observability.ticketUsage.${t.ticketId}'),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(
                            color: context.saTokens.outlineVariant,
                          ),
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  t.title != null && t.title!.trim().isNotEmpty
                                      ? '${t.title!.trim()} (${t.ticketId})'
                                      : t.ticketId,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: SaTypography.weightMedium,
                                    color: context.saTokens.onSurface,
                                    height: 1.35,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${t.runs} 轮 · ${formatTokenCount(t.inputTokens + t.outputTokens)} Token · ${formatDurationHuman(t.durationMs)} · \$${t.costUsd.toStringAsFixed(4)}',
                                  style: buildMonoTextStyle(
                                    fontSize: 11.5,
                                    color: context.saTokens.onSurfaceVariant,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          SaButton.custom(
                            key: Key(
                              'shell.observability.jumpTicket.${t.ticketId}',
                            ),
                            variant: SaButtonVariant.ghost,
                            size: SaButtonSize.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPressed: () => _openTicket(context, t.ticketId),
                            child: const Text('查看工单 →'),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            if (sortedTickets.length > _initialVisibleTickets) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: SaButton.custom(
                  key: const Key('shell.observability.toggleAllTickets'),
                  variant: SaButtonVariant.outline,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => setState(() {
                    _showAllTickets = !_showAllTickets;
                  }),
                  child: Text(
                    _showAllTickets
                        ? '收起至前 $_initialVisibleTickets 个'
                        : '展开全部 ${sortedTickets.length} 个工单（剩余 $remainingCount 个）',
                  ),
                ),
              ),
            ],
          ],
        ],
      );
    }

    return [
      SemanticHeading(
        level: 2,
        child: Text(
          '用量概览',
          style: theme.typography.body.md.copyWith(fontWeight: FontWeight.w600),
        ),
      ),
      const SizedBox(height: 10),
      AsyncSliceSection<UsageSummaryView>(
        slice: usageSlice,
        isEmpty: (_) => !usageSlice.hasLoaded,
        errorTitle: '加载用量数据失败',
        staleErrorTitle: '用量数据刷新失败',
        errorCardKey: const Key('shell.observability.usageError'),
        retryButtonKey: const Key('shell.observability.usageRetry'),
        staleBannerKey: const Key('shell.observability.usageStaleError'),
        onRetry: () => context.read<InsightsBloc>().add(
          const InsightsUsageReloadRequested(),
        ),
        loadingBuilder: (_) =>
            buildUsageContent(usage: usageSlice.data, showSkeleton: true),
        emptyBuilder: (_) => buildUsageContent(
          usage: usageSlice.data,
          showSkeleton: showKpiSkeleton,
        ),
        contentBuilder: (_, data) =>
            buildUsageContent(usage: data, showSkeleton: showKpiSkeleton),
      ),
    ];
  }

  List<Widget> _buildHealthTab({
    required BuildContext context,
    required AppThemeData theme,
    required HubConnectionState conn,
    required InsightsState insights,
    required HubStatus? hubStatus,
    required List<HubStatusItem> statusItems,
    required bool isAdmin,
  }) {
    return [
      Wrap(
        spacing: 10,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SemanticHeading(
            level: 2,
            child: Text(
              hubStatus == null ? '系统健康状态' : '系统健康状态 (${statusItems.length})',
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (insights.isSaving)
            const StageSavingIndicator(
              key: Key('shell.observability.healthSavingIndicator'),
              label: '正在处理…',
            ),
        ],
      ),
      const SizedBox(height: 8),
      if (insights.isLoading && hubStatus == null)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 16),
          child: Center(child: AsyncLoadingIndicator(label: '正在加载系统健康状态…')),
        )
      else if (hubStatus == null)
        AsyncErrorCard(
          key: const Key('shell.observability.unavailableCard'),
          tone: AsyncCardTone.warning,
          inlineAction: true,
          title: '暂无法获取系统健康状态',
          message: !conn.hubReachable
              ? '无法连接到 Hub，请检查服务是否正在运行'
              : '暂未获取到 Hub 健康探针结果，请点击重新检查',
          retryLabel: '重新检查',
          retryButtonKey: const Key('shell.observability.retryHealth'),
          onRetry: () => context.read<ConnectionBloc?>()?.add(
            const ConnectionHealthCheckTicked(),
          ),
        )
      else if (statusItems.isEmpty)
        Container(
          key: const Key('shell.observability.healthyCard'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: context.saTokens.surfaceContainerLow,
            borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
            border: Border.all(color: context.saTokens.outlineVariant),
          ),
          child: Row(
            children: [
              const SaStatusDot(kind: SaStatusKind.verified, size: 7),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '系统运行正常 · 当前无超时或卡滞任务',
                  style: TextStyle(
                    fontSize: 13,
                    color: context.saTokens.onSurface,
                  ),
                ),
              ),
            ],
          ),
        )
      else
        for (final item in statusItems)
          _buildHealthAnomalyCard(
            context,
            item: item,
            conn: conn,
            insights: insights,
            theme: theme,
            isAdmin: isAdmin,
          ),
      if (isAdmin) ...[
        const SizedBox(height: 20),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Doctor 自检与诊断包',
              style: theme.typography.body.md.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            SaButton.custom(
              key: const Key('shell.observability.debugRefresh'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: insights.isDebugLoading
                  ? null
                  : () => context.read<InsightsBloc>().add(
                      const InsightsDebugRefreshed(),
                    ),
              child: Text(insights.isDebugLoading ? '刷新中...' : '刷新排查数据'),
            ),
            SaButton.custom(
              key: const Key('shell.observability.exportBundleMd'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: insights.isExportingBundle
                  ? null
                  : () => context.read<InsightsBloc>().add(
                      const InsightsDebugBundleExported(format: 'markdown'),
                    ),
              child: Text(
                insights.isExportingBundle ? '导出中...' : '复制脱敏诊断包 (Markdown)',
              ),
            ),
            SaButton.custom(
              key: const Key('shell.observability.exportBundleJson'),
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: insights.isExportingBundle
                  ? null
                  : () => context.read<InsightsBloc>().add(
                      const InsightsDebugBundleExported(format: 'json'),
                    ),
              child: const Text('复制 JSON'),
            ),
          ],
        ),
        if (_bundleCopiedHint != null) ...[
          const SizedBox(height: 8),
          Text(
            _bundleCopiedHint!,
            key: const Key('shell.observability.bundleCopiedHint'),
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.primary,
            ),
          ),
        ],
        const SizedBox(height: 12),
        _DoctorCard(
          doctor: insights.debugDoctor,
          error: insights.debugDoctorError,
          isLoading:
              insights.isLoading ||
              insights.isDebugDoctorLoading ||
              (insights.isDebugLoading && insights.debugDoctor == null),
          onRefresh: () => context.read<InsightsBloc>().add(
            const InsightsDebugRefreshed(
              includeQueues: false,
              includeJournal: false,
            ),
          ),
        ),
      ],
    ];
  }

  Widget _buildHealthAnomalyCard(
    BuildContext context, {
    required HubStatusItem item,
    required HubConnectionState conn,
    required InsightsState insights,
    required AppThemeData theme,
    required bool isAdmin,
  }) {
    final actions = <CompactActionItem>[
      if (item.ticketId != null)
        CompactActionItem(
          key: Key('shell.health.jump.${item.ticketId}'),
          label: '查看工单 →',
          icon: LucideIcons.arrowUpRight,
          variant: SaButtonVariant.ghost,
          onPress: () => _openTicket(context, item.ticketId!),
        ),
      if (isAdmin && item.kind == 'hub_paused')
        CompactActionItem(
          key: const Key('shell.health.resumeHub'),
          label: conn.isTogglingPause ? '恢复中…' : '恢复运行',
          icon: LucideIcons.play,
          isBusy: conn.isTogglingPause,
          variant: SaButtonVariant.outline,
          onPress: conn.isTogglingPause
              ? null
              : () => context.read<ConnectionBloc>().add(
                  const ConnectionPauseToggled(),
                ),
        ),
      if (isAdmin && item.canRetryOrDismiss) ...[
        CompactActionItem(
          key: Key('shell.health.retry.${item.id}'),
          label: '重试',
          icon: LucideIcons.rotateCcw,
          variant: SaButtonVariant.outline,
          onPress: insights.isSaving
              ? null
              : () => context.read<InsightsBloc>().add(
                  InsightsHealthItemRetried(
                    kind: item.healthActionKind!,
                    id: item.id!,
                  ),
                ),
        ),
        CompactActionItem(
          key: Key('shell.health.dismiss.${item.id}'),
          label: '忽略',
          icon: LucideIcons.eyeOff,
          variant: SaButtonVariant.ghost,
          onPress: insights.isSaving
              ? null
              : () => _scheduleHealthDismiss(context, item),
        ),
      ],
    ];

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SaCard(
        padding: EdgeInsets.zero,
        key: Key('shell.health.item.${item.id ?? item.kind}'),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: CompactActionCluster(
            collapseBelowWidth: 540,
            crossAxisAlignment: CrossAxisAlignment.start,
            actionSpacing: 6,
            overflowButtonKey: Key(
              'shell.health.item.${item.id ?? item.kind}.moreMenu',
            ),
            leading: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  LucideIcons.triangleAlert,
                  size: 16,
                  color: theme.colors.destructive,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        healthKindLabel(item.kind),
                        style: theme.typography.body.sm.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (item.title != null || item.ticketId != null)
                        Text(
                          '关联工单：${item.title ?? item.ticketId}${item.title != null && item.ticketId != null ? ' (${item.ticketId})' : ''}',
                          style: theme.typography.body.xs.copyWith(
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                      if (item.reason != null || item.error != null)
                        Text(
                          item.error ?? item.reason!,
                          style: theme.typography.body.xs,
                        ),
                    ],
                  ),
                ),
              ],
            ),
            primaryAction: actions.isNotEmpty ? actions.first : null,
            secondaryActions: actions.length > 1
                ? actions.sublist(1)
                : const [],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildDiagnosticsTab({
    required BuildContext context,
    required AppThemeData theme,
    required InsightsState insights,
  }) {
    return [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SemanticHeading(
            level: 2,
            child: Text(
              '队列与事件流排查',
              style: theme.typography.body.md.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          SaButton.custom(
            key: const Key('shell.observability.diagnosticsRefresh'),
            variant: SaButtonVariant.outline,
            size: SaButtonSize.xs,
            mainAxisSize: MainAxisSize.min,
            onPressed: insights.isDebugLoading
                ? null
                : () => context.read<InsightsBloc>().add(
                    const InsightsDebugRefreshed(includeDoctor: false),
                  ),
            child: Text(insights.isDebugLoading ? '刷新中...' : '刷新队列与事件流'),
          ),
        ],
      ),
      const SizedBox(height: 12),
      _QueuesCard(
        queues: insights.debugQueues,
        selectedQueue: insights.debugQueuesQueue,
        selectedState: insights.debugQueuesState,
        currentLimit: insights.debugQueuesLimit,
        isLoading:
            insights.isLoading ||
            insights.isDebugQueuesLoading ||
            (insights.isDebugLoading && insights.debugQueues == null),
        error: insights.debugQueuesError,
        onSelectQueue: (queue) => context.read<InsightsBloc>().add(
          InsightsDebugRefreshed(
            queuesQueue: queue,
            queuesLimit: InsightsState.defaultDebugQueuesLimit,
            includeDoctor: false,
            includeJournal: false,
          ),
        ),
        onSelectState: (state) => context.read<InsightsBloc>().add(
          InsightsDebugRefreshed(
            queuesState: state,
            queuesLimit: InsightsState.defaultDebugQueuesLimit,
            includeDoctor: false,
            includeJournal: false,
          ),
        ),
        onLoadMore: () => context.read<InsightsBloc>().add(
          InsightsDebugRefreshed(
            queuesLimit: insights.debugQueuesLimit + _queuesPageStep,
            includeDoctor: false,
            includeJournal: false,
          ),
        ),
        onRetry: () => context.read<InsightsBloc>().add(
          const InsightsDebugRefreshed(
            includeDoctor: false,
            includeJournal: false,
          ),
        ),
        onOpenTicket: (id) => _openTicket(context, id),
      ),
      const SizedBox(height: 16),
      _JournalSection(
        journal: insights.debugJournal,
        selectedPrefix: insights.debugJournalKindPrefix,
        selectedTicketId: insights.debugJournalTicketId,
        currentLimit: insights.debugJournalLimit,
        isLoading:
            insights.isLoading ||
            insights.isDebugJournalLoading ||
            (insights.isDebugLoading && insights.debugJournal == null),
        error: insights.debugJournalError,
        onSelectPrefix: (prefix) => context.read<InsightsBloc>().add(
          InsightsDebugRefreshed(
            journalKindPrefix: prefix,
            journalLimit: InsightsState.defaultDebugJournalLimit,
            includeDoctor: false,
            includeQueues: false,
          ),
        ),
        onApplyTicketId: (ticketId) => context.read<InsightsBloc>().add(
          InsightsDebugRefreshed(
            journalTicketId: ticketId,
            journalLimit: InsightsState.defaultDebugJournalLimit,
            includeDoctor: false,
            includeQueues: false,
          ),
        ),
        onLoadMore: () => context.read<InsightsBloc>().add(
          InsightsDebugRefreshed(
            journalLimit: insights.debugJournalLimit + _journalPageStep,
            includeDoctor: false,
            includeQueues: false,
          ),
        ),
        onRetry: () => context.read<InsightsBloc>().add(
          const InsightsDebugRefreshed(
            includeDoctor: false,
            includeQueues: false,
          ),
        ),
        onOpenTicket: (id) => _openTicket(context, id),
      ),
    ];
  }
}

class _DoctorCard extends StatelessWidget {
  const _DoctorCard({
    required this.doctor,
    this.error,
    this.isLoading = false,
    this.onRefresh,
  });

  final DebugDoctorView? doctor;
  final String? error;
  final bool isLoading;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final data = doctor;
    if (error != null && !isLoading) {
      return AsyncErrorCard(
        key: const Key('shell.observability.doctorCard'),
        tone: AsyncCardTone.error,
        inlineAction: true,
        title: 'Doctor 自检加载失败',
        message: error!,
        retryLabel: '重新检查',
        retryButtonKey: const Key('shell.observability.doctorRefresh'),
        onRetry: onRefresh,
      );
    }
    return SaCard(
      padding: EdgeInsets.zero,
      key: const Key('shell.observability.doctorCard'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (data == null && isLoading) ...[
              Row(
                key: const Key('shell.observability.doctorCard.loading'),
                children: [
                  const StatusIcon(tone: StatusTone.muted, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Doctor 自检加载中…',
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              ExcludeSemantics(
                child: SkeletonPulse(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonBar(width: 240, height: 12, tokens: tokens),
                      const SizedBox(height: 6),
                      SkeletonBar(width: 180, height: 12, tokens: tokens),
                    ],
                  ),
                ),
              ),
            ] else if (data == null) ...[
              Row(
                key: const Key('shell.observability.doctorCard.unavailable'),
                children: [
                  const StatusIcon(tone: StatusTone.muted, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Doctor 自检暂不可用',
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                        color: tokens.textSecondary,
                      ),
                    ),
                  ),
                  if (onRefresh != null) ...[
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(
                        minWidth: AppVisualTokens.minTargetSize,
                        minHeight: AppVisualTokens.minTargetSize,
                      ),
                      child: SaButton.custom(
                        key: const Key('shell.observability.doctorRefresh'),
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: onRefresh,
                        child: const Text('重新检查'),
                      ),
                    ),
                  ],
                ],
              ),
            ] else ...[
              Row(
                children: [
                  Icon(
                    data.ok
                        ? LucideIcons.circleCheck
                        : LucideIcons.triangleAlert,
                    size: 16,
                    color: data.ok
                        ? statusToneColors(StatusTone.success, tokens).color
                        : statusToneColors(StatusTone.attention, tokens).color,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Doctor 自检 · ${data.ok ? '全部通过' : '存在异常'} (OK ${data.okCount} · WARN ${data.warnCount} · FAIL ${data.failCount})',
                      style: theme.typography.body.sm.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              if (data.checks.isNotEmpty) ...[
                const SizedBox(height: 8),
                for (final c in data.checks) _DoctorCheckRow(check: c),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

const Set<String> _knownDoctorCliExecutables = {
  'superagent',
  'claude',
  'codex',
  'pi',
  'npm',
  'npx',
  'git',
  'node',
  'brew',
  'chmod',
};

final RegExp _doctorHintInvocationPrefixRe = RegExp(
  r'\b(?:run|with)\s+$',
  caseSensitive: false,
);

/// Extracts unique runnable CLI invocations from backticked spans in a doctor
/// [hint], filtering out bare tool/package names (such as `` `claude` ``,
/// `` `codex` ``, or `` `pi` `` in installation lists).
List<String> extractDoctorHintCommands(String? hint) {
  if (hint == null || hint.isEmpty) return const [];
  final matches = RegExp(r'`([^`]+)`').allMatches(hint);
  final seen = <String>{};
  final result = <String>[];
  for (final m in matches) {
    final cmd = m.group(1)?.trim() ?? '';
    if (cmd.isEmpty) continue;
    final tokens = cmd.split(RegExp(r'\s+'));
    final isMultiTokenKnownCli =
        tokens.length >= 2 &&
        _knownDoctorCliExecutables.contains(tokens.first.toLowerCase());
    final prefix = hint.substring(0, m.start);
    final isExplicitInvocation = _doctorHintInvocationPrefixRe.hasMatch(prefix);
    if (!isMultiTokenKnownCli && !isExplicitInvocation) continue;
    if (seen.add(cmd)) {
      result.add(cmd);
    }
  }
  return result;
}

String _doctorQueueLabel(String key) => switch (key) {
  'effect' => effectQueueLabel,
  'outbox' => outboxQueueLabel,
  _ => key,
};

String _doctorQueueStateLabel(String key) => switch (key) {
  'pending' => '待处理',
  'retrying' => '重试中',
  'dead' => '已失败',
  _ => key,
};

String? _formatDoctorListItem(Object? item) {
  if (item == null) return null;
  if (item is Map) {
    final planSlug = (item['planSlug'] as String?)?.trim();
    final stepKey = (item['stepKey'] as String?)?.trim();
    final assignmentId = ((item['assignmentId'] ?? item['id']) as String?)
        ?.trim();
    final ticketId = (item['ticketId'] as String?)?.trim();
    if (stepKey != null && stepKey.isNotEmpty) {
      final stepLabel = planSlug != null && planSlug.isNotEmpty
          ? '$planSlug/$stepKey'
          : stepKey;
      return ticketId != null && ticketId.isNotEmpty
          ? '$stepLabel ($ticketId)'
          : stepLabel;
    }
    if (assignmentId != null && assignmentId.isNotEmpty) {
      return ticketId != null && ticketId.isNotEmpty
          ? '$assignmentId ($ticketId)'
          : assignmentId;
    }
    if (ticketId != null && ticketId.isNotEmpty) {
      return ticketId;
    }
    for (final fallbackKey in const ['name', 'agent', 'job']) {
      final v = (item[fallbackKey] as String?)?.trim();
      if (v != null && v.isNotEmpty) return v;
    }
    final kv = <String>[];
    for (final e in item.entries) {
      final v = e.value;
      if (v == null || v is Map || v is List) continue;
      final s = v.toString().trim();
      if (s.isNotEmpty) kv.add('${e.key}: $s');
      if (kv.length >= 2) break;
    }
    return kv.isEmpty ? null : kv.join(', ');
  }
  final str = item.toString().trim();
  return str.isEmpty ? null : str;
}

/// Formats structured doctor [details] into a compact single-line summary.
String? formatDoctorDetailsSummary(Map<String, dynamic>? details) {
  if (details == null || details.isEmpty) return null;
  final parts = <String>[];
  for (final entry in details.entries) {
    final key = entry.key;
    final value = entry.value;
    if (value == null) continue;
    if (key == 'runtimes' && value is List) {
      final runtimeParts = <String>[];
      for (final item in value.whereType<Map>()) {
        final agent = (item['agent'] as String?)?.trim();
        if (agent == null || agent.isEmpty) continue;
        final available = item['available'] == true;
        final auth = (item['authStatus'] as String?)?.trim();
        final err = (item['error'] as String?)?.trim();
        if (!available) {
          runtimeParts.add(
            '$agent: ${err?.isNotEmpty == true ? err : "missing"}',
          );
        } else if (auth != null && auth.isNotEmpty) {
          runtimeParts.add('$agent: $auth');
        } else {
          runtimeParts.add('$agent: available');
        }
      }
      if (runtimeParts.isNotEmpty) {
        parts.add('runtimes: ${runtimeParts.join(', ')}');
      }
    } else if (value is List) {
      const maxItems = 5;
      final formatted = <String>[];
      for (final item in value) {
        final label = _formatDoctorListItem(item);
        if (label != null) formatted.add(label);
      }
      if (formatted.isNotEmpty) {
        final shown = formatted.take(maxItems).join(', ');
        final suffix = formatted.length > maxItems
            ? ' (+${formatted.length - maxItems})'
            : '';
        parts.add('$key: $shown$suffix');
      }
    } else if (value is Map) {
      if (value.isEmpty) continue;
      final isNumericCountMap = value.values.every((v) => v is num);
      if (isNumericCountMap) {
        final nonZero = <String>[];
        for (final sub in value.entries) {
          final count = sub.value as num;
          if (count > 0) {
            nonZero.add('${_doctorQueueStateLabel('${sub.key}')} $count');
          }
        }
        if (nonZero.isNotEmpty) {
          parts.add('${_doctorQueueLabel(key)}: ${nonZero.join(' / ')}');
        }
      } else {
        final kv = <String>[];
        for (final sub in value.entries) {
          final v = sub.value;
          if (v == null || v is Map || v is List) continue;
          final s = v.toString().trim();
          if (s.isNotEmpty) kv.add('${sub.key}: $s');
          if (kv.length >= 3) break;
        }
        if (kv.isNotEmpty) {
          parts.add('$key: ${kv.join(', ')}');
        }
      }
    } else {
      final str = value.toString().trim();
      if (str.isNotEmpty) {
        parts.add('$key: $str');
      }
    }
    if (parts.length >= 4) break;
  }
  return parts.isEmpty ? null : parts.join(' · ');
}

class _DoctorCheckRow extends StatelessWidget {
  final DebugDoctorCheck check;

  const _DoctorCheckRow({required this.check});

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isFail = check.severity == 'fail';
    final isWarn = check.severity == 'warn';
    final isOk = check.severity == 'ok';
    final severityColor = isFail
        ? theme.colors.destructive
        : isWarn
        ? tokens.statusWarning
        : isOk
        ? tokens.statusSuccess
        : theme.colors.mutedForeground;
    final hint = check.hint;
    final showHint = !isOk && hint != null && hint.isNotEmpty;
    final commands = showHint
        ? extractDoctorHintCommands(hint)
        : const <String>[];
    final detailsSummary = isOk
        ? null
        : formatDoctorDetailsSummary(check.details);

    return Padding(
      key: Key('shell.observability.doctor.check.${check.id}'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '[${check.severity.toUpperCase()}] ',
                style: theme.typography.body.xs.copyWith(
                  fontWeight: FontWeight.w600,
                  color: severityColor,
                ),
              ),
              Expanded(
                child: Text(
                  '${check.id}: ${check.summary}',
                  style: theme.typography.body.xs,
                ),
              ),
            ],
          ),
          if (detailsSummary != null)
            Padding(
              padding: const EdgeInsets.only(left: 16, top: 3),
              child: Text(
                detailsSummary,
                key: Key('shell.observability.doctor.details.${check.id}'),
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11,
                  color: theme.colors.mutedForeground,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          if (showHint)
            // live-region-static
            Container(
              key: Key('shell.observability.doctor.hint.${check.id}'),
              width: double.infinity,
              margin: const EdgeInsets.only(left: 16, top: 6),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: isFail
                    ? tokens.dangerSurface
                    : tokens.statusWarningSurface,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
                border: Border(
                  left: BorderSide(
                    color: isFail
                        ? theme.colors.destructive
                        : tokens.statusWarning,
                    width: 2.5,
                  ),
                ),
              ),
              child: Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  Text.rich(
                    TextSpan(
                      children: [
                        TextSpan(
                          text: '修复建议: ',
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                            color: isFail
                                ? tokens.dangerText
                                : tokens.statusWarning,
                          ),
                        ),
                        TextSpan(
                          text: hint,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11,
                            color: isFail
                                ? tokens.dangerText
                                : tokens.statusWarning,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (commands.isNotEmpty)
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (var i = 0; i < commands.length; i++)
                          CopyableCommandChip(
                            key: Key(
                              'shell.observability.doctor.copyCmd.${check.id}.$i',
                            ),
                            command: commands[i],
                          ),
                      ],
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

int _matchingQueueTotal(DebugQueuesView data, String queue, String state) {
  int countFor(DebugQueueCountsView c) => switch (state) {
    'pending' => c.pending,
    'retrying' => c.retrying,
    'dead' => c.dead,
    _ => c.pending + c.retrying + c.dead,
  };
  return switch (queue) {
    'effect' => countFor(data.effectCounts),
    'outbox' => countFor(data.outboxCounts),
    _ => countFor(data.effectCounts) + countFor(data.outboxCounts),
  };
}

class _QueuesCard extends StatelessWidget {
  const _QueuesCard({
    required this.queues,
    required this.selectedQueue,
    required this.selectedState,
    required this.currentLimit,
    required this.isLoading,
    required this.error,
    required this.onSelectQueue,
    required this.onSelectState,
    required this.onLoadMore,
    required this.onRetry,
    required this.onOpenTicket,
  });

  final DebugQueuesView? queues;
  final String selectedQueue;
  final String selectedState;
  final int currentLimit;
  final bool isLoading;
  final String? error;
  final ValueChanged<String> onSelectQueue;
  final ValueChanged<String> onSelectState;
  final VoidCallback onLoadMore;
  final VoidCallback onRetry;
  final void Function(String ticketId) onOpenTicket;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final data = queues;
    final activeItems = data == null
        ? const <DebugQueueItemView>[]
        : [...data.effects, ...data.outbox];
    final matchingTotal = data == null
        ? 0
        : _matchingQueueTotal(data, selectedQueue, selectedState);
    final displayTotal = math.max(matchingTotal, activeItems.length);
    final hasMore = data != null && matchingTotal > activeItems.length;

    return SaCard(
      padding: EdgeInsets.zero,
      key: const Key('shell.observability.queuesCard'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    observabilityQueuesTitle,
                    style: theme.typography.body.sm.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (data != null)
                  Text(
                    '已加载 ${activeItems.length} / 共 $displayTotal 项',
                    key: const Key('shell.observability.queuesCount'),
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (label, value) in _queueFilterOptions)
                  SaButton.custom(
                    key: Key('shell.observability.queueFilter.$value'),
                    variant: selectedQueue == value
                        ? SaButtonVariant.primary
                        : SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: isLoading ? null : () => onSelectQueue(value),
                    child: Text(label),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (label, value) in _queueStateFilterOptions)
                  SaButton.custom(
                    key: Key('shell.observability.queueStateFilter.$value'),
                    variant: selectedState == value
                        ? SaButtonVariant.primary
                        : SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: isLoading ? null : () => onSelectState(value),
                    child: Text(label),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (isLoading && data == null) ...[
              Column(
                key: const Key('shell.observability.queuesCard.loading'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '队列数据加载中…',
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ExcludeSemantics(
                    child: SkeletonPulse(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SkeletonBar(width: 280, height: 12, tokens: tokens),
                          const SizedBox(height: 6),
                          SkeletonBar(width: 220, height: 12, tokens: tokens),
                          const SizedBox(height: 6),
                          SkeletonBar(width: 190, height: 12, tokens: tokens),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ] else if (error != null) ...[
              AsyncErrorCard(
                key: const Key('shell.observability.queuesCard.error'),
                tone: AsyncCardTone.error,
                inlineAction: true,
                title: '队列监控加载失败',
                message: error!,
                retryLabel: '重试',
                retryButtonKey: const Key('shell.observability.queuesRetry'),
                onRetry: onRetry,
              ),
            ] else if (data == null)
              Text(
                '暂无队列数据',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              )
            else ...[
              Text(
                formatQueueCountsSummary(
                  effectPending: data.effectCounts.pending,
                  effectRetrying: data.effectCounts.retrying,
                  effectDead: data.effectCounts.dead,
                  outboxPending: data.outboxCounts.pending,
                  outboxRetrying: data.outboxCounts.retrying,
                  outboxDead: data.outboxCounts.dead,
                ),
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              ),
              if (activeItems.isEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  selectedQueue == 'all' && selectedState == 'all'
                      ? '当前队列无积压或死信项'
                      : '当前筛选条件下无匹配队列项',
                  style: theme.typography.body.xs,
                ),
              ] else ...[
                const SizedBox(height: 8),
                for (final item in activeItems)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      key: Key(
                        'shell.observability.queueItem.${item.queue}.${item.id}',
                      ),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '[${queueKindLabel(item.queue)}/${queueStateLabel(item.state)}] #${item.id}${item.kind != null ? ' ${queueItemKindLabel(item.kind!)}' : ''} · 重试 ${item.attempts} 次${item.overdueMs > 0 ? ' · 超时 ${formatDurationHuman(item.overdueMs)}' : ''}',
                                style: theme.typography.body.xs.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              if (item.lastError != null &&
                                  item.lastError!.isNotEmpty)
                                Text(
                                  item.lastError!,
                                  style: theme.typography.body.xs.copyWith(
                                    color: theme.colors.destructive,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        if (item.ticketId != null && item.ticketId!.isNotEmpty)
                          SaButton.custom(
                            variant: SaButtonVariant.ghost,
                            size: SaButtonSize.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPressed: () => onOpenTicket(item.ticketId!),
                            child: const Text('查看工单 →'),
                          ),
                      ],
                    ),
                  ),
                if (hasMore) ...[
                  const SizedBox(height: 4),
                  SaButton.custom(
                    key: const Key('shell.observability.queuesLoadMore'),
                    variant: SaButtonVariant.outline,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: isLoading ? null : onLoadMore,
                    child: Text(
                      isLoading
                          ? '加载中...'
                          : '加载更多队列项（已显示 ${activeItems.length} / $displayTotal）',
                    ),
                  ),
                ],
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _JournalSection extends StatefulWidget {
  const _JournalSection({
    required this.journal,
    required this.selectedPrefix,
    required this.selectedTicketId,
    required this.currentLimit,
    required this.isLoading,
    required this.error,
    required this.onSelectPrefix,
    required this.onApplyTicketId,
    required this.onLoadMore,
    required this.onRetry,
    required this.onOpenTicket,
  });

  final DebugJournalView? journal;
  final String selectedPrefix;
  final String selectedTicketId;
  final int currentLimit;
  final bool isLoading;
  final String? error;
  final void Function(String prefix) onSelectPrefix;
  final void Function(String ticketId) onApplyTicketId;
  final VoidCallback onLoadMore;
  final VoidCallback onRetry;
  final void Function(String ticketId) onOpenTicket;

  @override
  State<_JournalSection> createState() => _JournalSectionState();
}

class _JournalSectionState extends State<_JournalSection> {
  late final TextEditingController _ticketIdCtrl;
  final Set<int> _expandedSeqs = <int>{};

  @override
  void initState() {
    super.initState();
    _ticketIdCtrl = TextEditingController(text: widget.selectedTicketId);
  }

  @override
  void didUpdateWidget(covariant _JournalSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selectedTicketId != widget.selectedTicketId &&
        _ticketIdCtrl.text.trim() != widget.selectedTicketId) {
      _ticketIdCtrl.text = widget.selectedTicketId;
    }
  }

  @override
  void dispose() {
    _ticketIdCtrl.dispose();
    super.dispose();
  }

  void _applyTicketFilter() {
    widget.onApplyTicketId(_ticketIdCtrl.text.trim());
  }

  void _clearTicketFilter() {
    _ticketIdCtrl.clear();
    widget.onApplyTicketId('');
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final journal = widget.journal;
    final entries = journal?.entries ?? const <TraceEntryView>[];
    final total = journal?.total ?? 0;
    final displayTotal = math.max(total, entries.length);
    final hasMore = journal != null && total > entries.length;
    final hasActiveTicketText =
        _ticketIdCtrl.text.trim().isNotEmpty ||
        widget.selectedTicketId.isNotEmpty;

    return Column(
      key: const Key('shell.observability.journalSection'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                formatObservabilityJournalHeading(total: journal?.total),
                style: theme.typography.body.sm.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (journal != null)
              Text(
                '已加载 ${entries.length} / 共 $displayTotal 条',
                key: const Key('shell.observability.journalCount'),
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (label, prefix) in _journalFilterOptions)
              SaButton.custom(
                key: Key(
                  'shell.observability.journalFilter.${prefix.isEmpty ? 'all' : prefix}',
                ),
                variant: widget.selectedPrefix == prefix
                    ? SaButtonVariant.primary
                    : SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: widget.isLoading
                    ? null
                    : () => widget.onSelectPrefix(prefix),
                child: Text(label),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240),
              child: Semantics(
                label: '按工单 ID 筛选',
                child: SaTextField(
                  key: const Key('shell.observability.journalTicketFilter'),
                  controller: _ticketIdCtrl,
                  onChanged: (_) => setState(() {}),
                  hint: '按工单 ID 筛选（如 T-101）',
                  onSubmitted: (_) {
                    if (!widget.isLoading) _applyTicketFilter();
                  },
                ),
              ),
            ),
            SaButton.custom(
              key: const Key('shell.observability.journalTicketApply'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: widget.isLoading ? null : _applyTicketFilter,
              child: const Text('筛选工单'),
            ),
            if (hasActiveTicketText)
              SaButton.custom(
                key: const Key('shell.observability.journalTicketClear'),
                variant: SaButtonVariant.ghost,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: widget.isLoading ? null : _clearTicketFilter,
                child: const Text('清除'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        if (widget.isLoading && journal == null)
          SaCard(
            padding: EdgeInsets.zero,
            key: const Key('shell.observability.journalSection.loading'),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '事件流加载中…',
                    style: theme.typography.body.xs.copyWith(
                      color: tokens.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 8),
                  ExcludeSemantics(
                    child: SkeletonPulse(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SkeletonBar(width: 280, height: 12, tokens: tokens),
                          const SizedBox(height: 6),
                          SkeletonBar(width: 240, height: 12, tokens: tokens),
                          const SizedBox(height: 6),
                          SkeletonBar(width: 200, height: 12, tokens: tokens),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          )
        else if (widget.error != null)
          AsyncErrorCard(
            key: const Key('shell.observability.journalSection.error'),
            tone: AsyncCardTone.error,
            inlineAction: true,
            title: '事件流加载失败',
            message: widget.error!,
            retryLabel: '重试',
            retryButtonKey: const Key('shell.observability.journalRetry'),
            onRetry: widget.onRetry,
          )
        else if (entries.isEmpty)
          SaCard(
            padding: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                '暂无匹配的脱敏事件记录',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              ),
            ),
          )
        else ...[
          for (final e in entries)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _buildJournalEntryCard(context, theme, tokens, e),
            ),
          if (hasMore) ...[
            const SizedBox(height: 4),
            SaButton.custom(
              key: const Key('shell.observability.journalLoadMore'),
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: widget.isLoading ? null : widget.onLoadMore,
              child: Text(
                widget.isLoading
                    ? '加载中...'
                    : '加载更多事件（已显示 ${entries.length} / $displayTotal）',
              ),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildJournalEntryCard(
    BuildContext context,
    AppThemeData theme,
    AppVisualTokens tokens,
    TraceEntryView e,
  ) {
    final isExpanded = _expandedSeqs.contains(e.seq);
    return SaCard(
      padding: EdgeInsets.zero,
      key: Key('shell.observability.journalEntry.${e.seq}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '#${e.seq} · ${traceEventLabel(e.kind)}${e.ticketId != null ? ' · ${e.ticketId}' : ''}${e.assignmentId != null ? ' · ${e.assignmentId}' : ''}',
                        style: theme.typography.body.xs.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (e.data.isNotEmpty && !isExpanded)
                        Text(
                          e.data.entries
                              .take(4)
                              .map((kv) => '${kv.key}=${kv.value}')
                              .join(' · '),
                          style: theme.typography.body.xs.copyWith(
                            color: theme.colors.mutedForeground,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                if (e.data.isNotEmpty)
                  SaButton.custom(
                    key: Key(
                      'shell.observability.journalEntry.toggle.${e.seq}',
                    ),
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: () => setState(() {
                      if (isExpanded) {
                        _expandedSeqs.remove(e.seq);
                      } else {
                        _expandedSeqs.add(e.seq);
                      }
                    }),
                    child: Text(
                      isExpanded ? '收起详情' : '展开详情 (${e.data.length})',
                    ),
                  ),
                if (e.ticketId != null && e.ticketId!.isNotEmpty)
                  SaButton.custom(
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPressed: () => widget.onOpenTicket(e.ticketId!),
                    child: const Text('查看工单 →'),
                  ),
              ],
            ),
            if (isExpanded && e.data.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                key: Key('shell.observability.journalEntry.details.${e.seq}'),
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: tokens.hover,
                  borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final kv in e.data.entries)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: Text(
                          '${kv.key}: ${kv.value}',
                          style: theme.typography.body.xs.copyWith(
                            color: tokens.textPrimary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _KpiCard extends StatelessWidget {
  final String label;
  final String value;
  final IconData icon;
  final bool isLoading;
  final Key? skeletonKey;
  final double skeletonWidth;

  const _KpiCard({
    required this.label,
    required this.value,
    required this.icon,
    this.isLoading = false,
    this.skeletonKey,
    this.skeletonWidth = 92,
  });

  @override
  Widget build(BuildContext context) {
    final sa = context.saTokens;
    return Container(
      width: 224,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: sa.surfaceContainerLow,
        borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
        border: Border.all(color: sa.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 13.5, color: sa.onSurfaceVariant),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  color: sa.onSurfaceVariant,
                  height: 1.3,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (isLoading)
            KpiValueSkeleton(key: skeletonKey, width: skeletonWidth)
          else
            Text(
              value,
              style: buildMonoTextStyle(
                fontSize: 17,
                color: sa.onSurface,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
        ],
      ),
    );
  }
}
