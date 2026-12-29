import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/action_feedback.dart';
import '../../../core/widgets/async_state_widgets.dart';
import '../../../core/widgets/stage_scaffold.dart';
import '../../../core/widgets/status_indicators.dart';
import '../../connect/state/connection_bloc.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../state/insights_bloc.dart';

const _journalFilterOptions = <(String label, String prefix)>[
  ('全部', ''),
  ('工单', 'ticket.'),
  ('派单', 'assignment.'),
  ('排查', 'debug.'),
  ('控制', 'control.'),
];

/// 系统健康、用量 KPI、异常一键恢复与管理员只读排查面板
class ObservabilityStage extends StatefulWidget {
  const ObservabilityStage({
    super.key,
    required this.conn,
    required this.insights,
    required this.scrollController,
  });

  final HubConnectionState conn;
  final InsightsState insights;
  final ScrollController scrollController;

  @override
  State<ObservabilityStage> createState() => _ObservabilityStageState();
}

class _ObservabilityStageState extends State<ObservabilityStage> {
  static const _dismissUndoDuration = Duration(seconds: 5);

  String? _bundleCopiedHint;
  final Map<({String kind, int id}), Timer> _pendingDismissals = {};
  final Set<({String kind, int id})> _committedDismissals = {};
  InsightsBloc? _insightsBloc;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _insightsBloc = context.read<InsightsBloc>();
  }

  @override
  void didUpdateWidget(covariant ObservabilityStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_committedDismissals.isNotEmpty) {
      if (widget.conn.errorMessage != null &&
          widget.conn.errorMessage != oldWidget.conn.errorMessage) {
        _committedDismissals.clear();
      } else {
        final activeKeys = {
          for (final item in widget.conn.hubStatus?.items ?? const [])
            if (item.healthActionKind != null && item.id != null)
              (kind: item.healthActionKind!, id: item.id!),
        };
        _committedDismissals.removeWhere((k) => !activeKeys.contains(k));
      }
    }
  }

  @override
  void dispose() {
    final bloc = _insightsBloc;
    final pending = _pendingDismissals.entries.toList();
    _pendingDismissals.clear();
    _committedDismissals.clear();
    for (final entry in pending) {
      entry.value.cancel();
      if (bloc != null && !bloc.isClosed) {
        bloc.add(
          InsightsHealthItemDismissed(kind: entry.key.kind, id: entry.key.id),
        );
      }
    }
    super.dispose();
  }

  void _scheduleHealthDismiss(BuildContext context, HubStatusItem item) {
    final kind = item.healthActionKind;
    final id = item.id;
    if (kind == null || id == null) return;
    final key = (kind: kind, id: id);
    if (_pendingDismissals.containsKey(key)) return;
    final bloc = context.read<InsightsBloc>();
    _insightsBloc = bloc;
    final timer = Timer(_dismissUndoDuration, () {
      _commitPendingDismiss(key, bloc);
    });
    setState(() {
      _pendingDismissals[key] = timer;
    });
    ActionToastScope.maybeOf(context)?.showUndo(
      message: '已忽略「${healthKindLabel(item.kind)}」告警',
      duration: _dismissUndoDuration,
      onUndo: () => _undoPendingDismiss(key),
    );
  }

  void _undoPendingDismiss(({String kind, int id}) key) {
    final timer = _pendingDismissals.remove(key);
    timer?.cancel();
    if (timer != null && mounted) {
      setState(() {});
    }
  }

  void _commitPendingDismiss(({String kind, int id}) key, InsightsBloc bloc) {
    final timer = _pendingDismissals.remove(key);
    if (timer == null) return;
    if (mounted) {
      setState(() {
        _committedDismissals.add(key);
      });
    }
    if (!bloc.isClosed) {
      bloc.add(InsightsHealthItemDismissed(kind: key.kind, id: key.id));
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
    final showKpiSkeleton = insights.isLoading && !insights.hasLoaded;
    final sortedTickets = [...usage.tickets]
      ..sort((a, b) => b.costUsd.compareTo(a.costUsd));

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
      child: StageScrollBody(
        scrollKey: const Key('shell.observabilityStage'),
        controller: widget.scrollController,
        children: [
          Text(
            '用量概览',
            style: theme.typography.body.md.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            key: const Key('shell.observability.usageSummary'),
            spacing: 10,
            runSpacing: 10,
            children: [
              _KpiCard(
                label: '运行轮次',
                value: '${usage.runs} 次',
                icon: FLucideIcons.play,
                isLoading: showKpiSkeleton,
                skeletonKey: const Key('shell.observability.kpiSkeleton.runs'),
                skeletonWidth: 64,
              ),
              _KpiCard(
                label: '输入 / 输出 Token',
                value:
                    '${formatTokenCount(usage.inputTokens)} / ${formatTokenCount(usage.outputTokens)}',
                icon: FLucideIcons.cpu,
                isLoading: showKpiSkeleton,
                skeletonKey: const Key(
                  'shell.observability.kpiSkeleton.tokens',
                ),
                skeletonWidth: 112,
              ),
              _KpiCard(
                label: '累计花费',
                value: '\$${usage.costUsd.toStringAsFixed(4)}',
                icon: FLucideIcons.coins,
                isLoading: showKpiSkeleton,
                skeletonKey: const Key('shell.observability.kpiSkeleton.cost'),
                skeletonWidth: 84,
              ),
              _KpiCard(
                label: '总耗时',
                value: formatDurationHuman(usage.durationMs),
                icon: FLucideIcons.clock,
                isLoading: showKpiSkeleton,
                skeletonKey: const Key(
                  'shell.observability.kpiSkeleton.duration',
                ),
                skeletonWidth: 76,
              ),
            ],
          ),
          if (sortedTickets.isNotEmpty) ...[
            const SizedBox(height: 18),
            Text(
              '按工单消耗排行',
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 8),
            for (final t in sortedTickets.take(10))
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: FCard(
                  key: Key('shell.observability.ticketUsage.${t.ticketId}'),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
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
                                style: theme.typography.body.sm.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              Text(
                                '${t.runs} 轮 · ${formatTokenCount(t.inputTokens + t.outputTokens)} Token · ${formatDurationHuman(t.durationMs)} · \$${t.costUsd.toStringAsFixed(4)}',
                                style: theme.typography.body.xs.copyWith(
                                  color: theme.colors.mutedForeground,
                                ),
                              ),
                            ],
                          ),
                        ),
                        FButton(
                          key: Key(
                            'shell.observability.jumpTicket.${t.ticketId}',
                          ),
                          variant: FButtonVariant.ghost,
                          size: FButtonSizeVariant.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPress: () => _openTicket(context, t.ticketId),
                          child: const Text('查看工单 →'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
          const SizedBox(height: 20),
          Text(
            hubStatus == null
                ? '系统健康状态'
                : '系统健康状态 (${visibleStatusItems.length})',
            style: theme.typography.body.sm.copyWith(
              fontWeight: FontWeight.w600,
            ),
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
          else if (visibleStatusItems.isEmpty)
            FCard(
              key: const Key('shell.observability.healthyCard'),
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Icon(
                      FLucideIcons.circleCheck,
                      size: 18,
                      color: theme.colors.primary,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        '系统运行正常 · 当前无超时或卡滞任务',
                        style: theme.typography.body.sm,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            for (final item in visibleStatusItems)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FCard(
                  key: Key('shell.health.item.${item.id ?? item.kind}'),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          FLucideIcons.triangleAlert,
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
                        if (item.ticketId != null)
                          FButton(
                            key: Key('shell.health.jump.${item.ticketId}'),
                            variant: FButtonVariant.ghost,
                            size: FButtonSizeVariant.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPress: () => _openTicket(context, item.ticketId!),
                            child: const Text('查看工单 →'),
                          ),
                        if (isAdmin && item.kind == 'hub_paused') ...[
                          const SizedBox(width: 6),
                          FButton(
                            key: const Key('shell.health.resumeHub'),
                            variant: FButtonVariant.outline,
                            size: FButtonSizeVariant.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPress: () => context.read<ConnectionBloc>().add(
                              const ConnectionPauseToggled(),
                            ),
                            child: const Text('恢复运行'),
                          ),
                        ],
                        if (isAdmin && item.canRetryOrDismiss) ...[
                          const SizedBox(width: 6),
                          FButton(
                            key: Key('shell.health.retry.${item.id}'),
                            variant: FButtonVariant.outline,
                            size: FButtonSizeVariant.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPress: () => context.read<InsightsBloc>().add(
                              InsightsHealthItemRetried(
                                kind: item.healthActionKind!,
                                id: item.id!,
                              ),
                            ),
                            child: const Text('重试'),
                          ),
                          const SizedBox(width: 4),
                          FButton(
                            key: Key('shell.health.dismiss.${item.id}'),
                            variant: FButtonVariant.ghost,
                            size: FButtonSizeVariant.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPress: () =>
                                _scheduleHealthDismiss(context, item),
                            child: const Text('忽略'),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
          if (isAdmin) ...[
            const SizedBox(height: 24),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '只读排查工具',
                  style: theme.typography.body.md.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                FButton(
                  key: const Key('shell.observability.debugRefresh'),
                  variant: FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: insights.isDebugLoading
                      ? null
                      : () => context.read<InsightsBloc>().add(
                          const InsightsDebugRefreshed(),
                        ),
                  child: Text(insights.isDebugLoading ? '刷新中...' : '刷新排查数据'),
                ),
                FButton(
                  key: const Key('shell.observability.exportBundleMd'),
                  variant: FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: insights.isExportingBundle
                      ? null
                      : () => context.read<InsightsBloc>().add(
                          const InsightsDebugBundleExported(format: 'markdown'),
                        ),
                  child: Text(
                    insights.isExportingBundle
                        ? '导出中...'
                        : '复制脱敏诊断包 (Markdown)',
                  ),
                ),
                FButton(
                  key: const Key('shell.observability.exportBundleJson'),
                  variant: FButtonVariant.ghost,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: insights.isExportingBundle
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
              isLoading: insights.isLoading || insights.isDebugLoading,
              onRefresh: () => context.read<InsightsBloc>().add(
                const InsightsDebugRefreshed(),
              ),
            ),
            const SizedBox(height: 12),
            _QueuesCard(
              queues: insights.debugQueues,
              onOpenTicket: (id) => _openTicket(context, id),
            ),
            const SizedBox(height: 16),
            _JournalSection(
              journal: insights.debugJournal,
              selectedPrefix: insights.debugJournalKindPrefix,
              isLoading: insights.isDebugLoading,
              onSelectPrefix: (prefix) => context.read<InsightsBloc>().add(
                InsightsDebugRefreshed(journalKindPrefix: prefix),
              ),
              onOpenTicket: (id) => _openTicket(context, id),
            ),
          ],
        ],
      ),
    );
  }
}

class _DoctorCard extends StatelessWidget {
  const _DoctorCard({
    required this.doctor,
    this.isLoading = false,
    this.onRefresh,
  });

  final DebugDoctorView? doctor;
  final bool isLoading;
  final VoidCallback? onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final data = doctor;
    return FCard(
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
                      child: FButton(
                        key: const Key('shell.observability.doctorRefresh'),
                        variant: FButtonVariant.outline,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: onRefresh,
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
                        ? FLucideIcons.circleCheck
                        : FLucideIcons.triangleAlert,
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
                for (final c in data.checks)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '[${c.severity.toUpperCase()}] ',
                          style: theme.typography.body.xs.copyWith(
                            fontWeight: FontWeight.w600,
                            color: c.severity == 'fail'
                                ? theme.colors.destructive
                                : c.severity == 'warn'
                                ? theme.colors.foreground
                                : theme.colors.mutedForeground,
                          ),
                        ),
                        Expanded(
                          child: Text(
                            '${c.id}: ${c.summary}',
                            style: theme.typography.body.xs,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _QueuesCard extends StatelessWidget {
  const _QueuesCard({required this.queues, required this.onOpenTicket});

  final DebugQueuesView? queues;
  final void Function(String ticketId) onOpenTicket;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final data = queues;
    final activeItems = data == null
        ? const <DebugQueueItemView>[]
        : [...data.effects, ...data.outbox];

    return FCard(
      key: const Key('shell.observability.queuesCard'),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              observabilityQueuesTitle,
              style: theme.typography.body.sm.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            if (data == null)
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
                Text('当前队列无积压或死信项', style: theme.typography.body.xs),
              ] else ...[
                const SizedBox(height: 8),
                for (final item in activeItems.take(10))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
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
                          FButton(
                            variant: FButtonVariant.ghost,
                            size: FButtonSizeVariant.xs,
                            mainAxisSize: MainAxisSize.min,
                            onPress: () => onOpenTicket(item.ticketId!),
                            child: const Text('查看工单 →'),
                          ),
                      ],
                    ),
                  ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _JournalSection extends StatelessWidget {
  const _JournalSection({
    required this.journal,
    required this.selectedPrefix,
    required this.isLoading,
    required this.onSelectPrefix,
    required this.onOpenTicket,
  });

  final DebugJournalView? journal;
  final String selectedPrefix;
  final bool isLoading;
  final void Function(String prefix) onSelectPrefix;
  final void Function(String ticketId) onOpenTicket;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final entries = journal?.entries ?? const <TraceEntryView>[];
    return Column(
      key: const Key('shell.observability.journalSection'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          formatObservabilityJournalHeading(total: journal?.total),
          style: theme.typography.body.sm.copyWith(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (label, prefix) in _journalFilterOptions)
              FButton(
                key: Key(
                  'shell.observability.journalFilter.${prefix.isEmpty ? 'all' : prefix}',
                ),
                variant: selectedPrefix == prefix
                    ? FButtonVariant.primary
                    : FButtonVariant.outline,
                size: FButtonSizeVariant.xs,
                mainAxisSize: MainAxisSize.min,
                onPress: isLoading ? null : () => onSelectPrefix(prefix),
                child: Text(label),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (entries.isEmpty)
          FCard(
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
        else
          for (final e in entries.take(20))
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: FCard(
                key: Key('shell.observability.journalEntry.${e.seq}'),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  child: Row(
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
                            if (e.data.isNotEmpty)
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
                      if (e.ticketId != null && e.ticketId!.isNotEmpty)
                        FButton(
                          variant: FButtonVariant.ghost,
                          size: FButtonSizeVariant.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPress: () => onOpenTicket(e.ticketId!),
                          child: const Text('查看工单 →'),
                        ),
                    ],
                  ),
                ),
              ),
            ),
      ],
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
    final theme = context.theme;
    return SizedBox(
      width: 210,
      child: FCard(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, size: 14, color: theme.colors.mutedForeground),
                  const SizedBox(width: 6),
                  Text(
                    label,
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.mutedForeground,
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
                  style: theme.typography.body.md.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
