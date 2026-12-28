import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/ui_labels.dart';
import '../../state/ticket_detail_bloc.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/run_timing_bar.dart';
import '../../../../core/widgets/ticket_worker_chip.dart';
import '../../../../core/theme/app_visual_tokens.dart';

/// Opens the on-demand **Execution Log** modal dialog containing full worker/solo
/// run records, live step stream, raw trace timeline, and routing/feedback info.
Future<void> showExecutionLogDialog(
  BuildContext context, {
  required TicketSummary ticket,
  String initialTab = 'runs',
}) async {
  final detailBloc = context.read<TicketDetailBloc>();
  final toast = ActionToastScope.maybeOf(context);
  await showFDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (dialogCtx, style, animation) => BlocProvider.value(
      value: detailBloc,
      child: FDialog(
        style: style,
        animation: animation,
        constraints: responsiveDialogConstraints(
          dialogCtx,
          minWidth: 620,
          maxWidth: 820,
        ),
        builder: (_, _) => _ExecutionLogDialogBody(
          ticket: ticket,
          initialTab: initialTab,
          toast: toast,
        ),
      ),
    ),
  );
}

class _ExecutionLogDialogBody extends StatefulWidget {
  final TicketSummary ticket;
  final String initialTab;
  final ActionToastController? toast;

  const _ExecutionLogDialogBody({
    required this.ticket,
    required this.initialTab,
    required this.toast,
  });

  @override
  State<_ExecutionLogDialogBody> createState() =>
      _ExecutionLogDialogBodyState();
}

class _ExecutionLogDialogBodyState extends State<_ExecutionLogDialogBody> {
  late String _tab = widget.initialTab;
  final Set<int> _expandedRawSeqs = {};
  final Set<String> _expandedRunSteps = {};

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final detail = context.watch<TicketDetailBloc>().state;
    final selected = detail.ticket ?? widget.ticket;

    return Padding(
      key: const Key('shell.executionLogDialog'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: SizedBox(
        height: responsiveDialogMaxHeight(
          context,
          maxHeight: 600,
          reservedHeight: 38,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: context.visualTokens.hairline),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(FLucideIcons.scrollText, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '执行日志 · ${selected.displayTitle}',
                          style: theme.typography.body.md.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      // Who actually ran the latest run, next to the ticket id so
                      // every tab sees it; a ticket nothing has run on shows none.
                      if (selected.worker case final worker?) ...[
                        TicketWorkerChip(
                          key: Key('shell.executionLog.worker.${selected.id}'),
                          worker: worker,
                        ),
                        const SizedBox(width: 6),
                      ],
                      FBadge(
                        variant: FBadgeVariant.outline,
                        child: Text(selected.id),
                      ),
                      const SizedBox(width: 6),
                      AppIconButton(
                        key: const Key('shell.executionLog.close'),
                        semanticLabel: '关闭',
                        variant: FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        onPress: () => Navigator.of(context).pop(),
                        child: const Icon(FLucideIcons.x, size: 15),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      FButton(
                        key: const Key('shell.executionLog.tab.runs'),
                        variant: _tab == 'runs'
                            ? FButtonVariant.secondary
                            : FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => setState(() => _tab = 'runs'),
                        child: Text('执行记录 (${detail.runEntries.length})'),
                      ),
                      FButton(
                        key: const Key('shell.executionLog.tab.trace'),
                        variant: _tab == 'trace'
                            ? FButtonVariant.secondary
                            : FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => setState(() => _tab = 'trace'),
                        child: Text('全过程 (${detail.trace.length})'),
                      ),
                      FButton(
                        key: const Key('shell.executionLog.tab.meta'),
                        variant: _tab == 'meta'
                            ? FButtonVariant.secondary
                            : FButtonVariant.ghost,
                        size: FButtonSizeVariant.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => setState(() => _tab = 'meta'),
                        child: const Text('路由与反馈'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: switch (_tab) {
                'trace' => _buildTraceTab(context, detail),
                'meta' => _buildMetaTab(context, selected, detail),
                _ => _buildRunsTab(context, detail),
              },
            ),
          ],
        ),
      ),
    );
  }

  String? _summarizeTraceData(Map<String, dynamic> data) {
    if (data.isEmpty) return null;
    final parts = <String>[];
    if (data['role'] != null) parts.add('角色: ${data['role']}');
    if (data['profile'] != null) parts.add('执行器: ${data['profile']}');
    if (data['outcome'] != null) {
      parts.add('结果: ${data['outcome']}');
    } else if (data['status'] != null) {
      parts.add('状态: ${data['status']}');
    }
    if (data['failure'] != null) parts.add('失败类型: ${data['failure']}');
    if (data['verdict'] != null) parts.add('结论: ${data['verdict']}');
    if (data['reason'] != null) parts.add('原因: ${data['reason']}');
    if (data['durationMs'] is num) {
      parts.add(
        '耗时: ${formatDurationHuman((data['durationMs'] as num).toInt())}',
      );
    }
    if (data['costUsd'] is num) {
      parts.add('费用: \$${(data['costUsd'] as num).toStringAsFixed(4)}');
    }
    if (parts.isNotEmpty) return parts.join(' · ');
    return null;
  }

  bool _isSoloDirectRun(TraceEntryView e) =>
      e.kind == 'role.reported' && e.data['direct'] == true;

  int? _soloDirectDurationMs(TraceEntryView run, List<TraceEntryView> trace) {
    if (run.at <= 0) return null;
    final role = run.data['role']?.toString();
    TraceEntryView? dispatched;
    for (final entry in trace) {
      if (entry.seq >= run.seq) break;
      if (entry.kind != 'role.dispatched') continue;
      final entryRole = entry.data['role']?.toString();
      if (role != null && entryRole != null && entryRole != role) continue;
      dispatched = entry;
    }
    if (dispatched == null || dispatched.at <= 0 || run.at <= dispatched.at) {
      return null;
    }
    return run.at - dispatched.at;
  }

  Widget _buildRunsTab(BuildContext context, TicketDetailState detail) {
    final theme = context.theme;
    final endedIds = {
      for (final e in detail.runEntries)
        if (e.kind == 'assignment.ended' && e.assignmentId != null)
          e.assignmentId!,
    };
    final seenStartedIds = <String>{};
    final runs = <TraceEntryView>[];
    for (final e in detail.runEntries) {
      final aid = e.assignmentId;
      if (e.kind == 'assignment.started' && aid != null) {
        if (endedIds.contains(aid) || !seenStartedIds.add(aid)) continue;
      }
      runs.add(e);
    }

    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        Text(
          '执行记录 (${runs.length})',
          style: theme.typography.body.xs.copyWith(
            fontWeight: FontWeight.w600,
            color: theme.colors.mutedForeground,
          ),
        ),
        const SizedBox(height: 8),
        if (runs.isEmpty)
          Text(
            '当前工单暂无执行记录',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          )
        else
          for (final run in runs)
            () {
              final isSolo = _isSoloDirectRun(run);
              final roleName = run.data['role']?.toString();
              final title = isSolo
                  ? directExecutionRunTitle(
                      roleName: roleName,
                      assignmentId: run.assignmentId,
                    )
                  : '${traceEventLabel(run.kind)}${run.assignmentId != null ? " · ${run.assignmentId}" : ""}';
              final baseSummary = _summarizeTraceData(run.data);
              final soloDurationMs = isSolo
                  ? _soloDirectDurationMs(run, detail.trace)
                  : null;
              final summary = isSolo
                  ? [
                      ?baseSummary,
                      if (soloDurationMs != null)
                        '耗时: ${formatDurationHuman(soloDurationMs)}',
                    ].join(' · ')
                  : (baseSummary ??
                        (run.kind == 'assignment.started'
                            ? '执行器正在运行中…'
                            : '暂无摘要'));

              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FCard(
                  key: Key('shell.inspector.run.${run.seq}'),
                  child: Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                title,
                                style: theme.typography.body.xs.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (run.at > 0)
                              Text(
                                formatTimestampShort(run.at),
                                style: theme.typography.body.xs.copyWith(
                                  fontSize: 11,
                                  color: theme.colors.mutedForeground,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          summary.isEmpty ? '暂无摘要' : summary,
                          style: theme.typography.body.xs.copyWith(
                            color: theme.colors.mutedForeground,
                          ),
                        ),
                        if (isSolo) ...[
                          const SizedBox(height: 6),
                          Text(
                            directExecutionNoLogHint,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              color: theme.colors.mutedForeground,
                            ),
                          ),
                        ] else if (run.assignmentId != null &&
                            (run.kind == 'assignment.ended' ||
                                run.kind == 'assignment.started')) ...[
                          const SizedBox(height: 8),
                          _buildRunAnalysisSection(
                            context,
                            run.assignmentId!,
                            detail,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            }(),
        if (detail.activity.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            '实时步骤流 (${detail.activity.length})',
            style: theme.typography.body.xs.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colors.mutedForeground,
            ),
          ),
          const SizedBox(height: 6),
          for (final a in detail.activity)
            () {
              final target = a.meta?.target?.trim();
              final status = a.meta?.status;
              final dur = a.meta?.durationMs;
              final errDetail = a.meta?.detail?.trim();
              final display = a.isTool && target != null && target.isNotEmpty
                  ? '${a.toolName}  $target'
                  : a.text;
              final isErr = status == 'error';
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: context.visualTokens.card,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: isErr
                          ? context.visualTokens.alertBorder
                          : context.visualTokens.borderSubtle,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            a.isThinking
                                ? FLucideIcons.sparkles
                                : a.isTodo
                                ? FLucideIcons.listChecks
                                : a.isTool
                                ? FLucideIcons.wrench
                                : FLucideIcons.messageSquare,
                            size: 12,
                            color: isErr
                                ? theme.colors.destructive
                                : theme.colors.mutedForeground,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: SelectableText(
                              display,
                              style: theme.typography.body.xs.copyWith(
                                fontFamily: a.isTool ? 'monospace' : null,
                                fontSize: 11,
                                color: isErr ? theme.colors.destructive : null,
                              ),
                            ),
                          ),
                          if (dur != null && dur >= 100) ...[
                            const SizedBox(width: 6),
                            Text(
                              formatDurationHuman(dur),
                              style: theme.typography.body.xs.copyWith(
                                fontFamily: 'monospace',
                                fontSize: 10,
                                color: theme.colors.mutedForeground,
                              ),
                            ),
                          ],
                        ],
                      ),
                      if (isErr && errDetail != null && errDetail.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(left: 18, top: 3),
                          child: SelectableText(
                            errDetail,
                            style: theme.typography.body.xs.copyWith(
                              fontFamily: 'monospace',
                              fontSize: 10.5,
                              color: theme.colors.destructive,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            }(),
        ],
      ],
    );
  }

  Widget _buildRunAnalysisSection(
    BuildContext context,
    String assignmentId,
    TicketDetailState detail,
  ) {
    final theme = context.theme;
    final runDetail = detail.runDetails[assignmentId];
    final analysis = runDetail?.analysis;
    final loading = detail.loadingRunIds.contains(assignmentId);

    if (runDetail == null) {
      return FButton(
        key: Key('shell.inspector.loadRunAnalysis.$assignmentId'),
        variant: FButtonVariant.outline,
        size: FButtonSizeVariant.xs,
        mainAxisSize: MainAxisSize.min,
        onPress: loading
            ? null
            : () => context.read<TicketDetailBloc>().add(
                TicketRunDetailRequested(assignmentId),
              ),
        child: Text(loading ? '正在分析执行留档…' : '加载耗时与副作用分析'),
      );
    }

    if (analysis == null) {
      final hasArchive = runDetail.data['archive'] != null;
      final reason = !hasArchive
          ? '该次执行无运行留档（可能已提前停止或未生成留档）'
          : runDetail.files.isEmpty
          ? '留档目录不存在或已清理，无法分析耗时与副作用'
          : '未解析到耗时或副作用数据（若刚更新服务端代码，请重启 Hub 后重试）';
      return Row(
        key: Key('shell.inspector.runAnalysisEmpty.$assignmentId'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              reason,
              style: theme.typography.body.xs.copyWith(
                fontSize: 11,
                color: theme.colors.mutedForeground,
              ),
            ),
          ),
          const SizedBox(width: 8),
          FocusableInteractiveControl(
            enabled: !loading,
            disabledMouseCursor: SystemMouseCursors.basic,
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            onTap: loading
                ? null
                : () => context.read<TicketDetailBloc>().add(
                    TicketRunDetailRequested(assignmentId),
                  ),
            child: Text(
              loading ? '加载中…' : '重新加载',
              style: theme.typography.body.xs.copyWith(
                fontSize: 11,
                color: theme.colors.primary,
              ),
            ),
          ),
        ],
      );
    }

    final tb = analysis.timingBreakdown;
    final stepsExpanded = _expandedRunSteps.contains(assignmentId);
    if (tb.totalMs <= 0 && analysis.effects.isEmpty && analysis.steps.isEmpty) {
      return Text(
        '留档中无耗时或工具调用记录',
        key: Key('shell.inspector.runAnalysisEmpty.$assignmentId'),
        style: theme.typography.body.xs.copyWith(
          fontSize: 11,
          color: theme.colors.mutedForeground,
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (tb.totalMs > 0) ...[
          RunTimingBar(
            key: Key('shell.inspector.runTiming.$assignmentId'),
            timing: tb,
            monospaceLegend: true,
          ),
          const SizedBox(height: 6),
        ],
        if (analysis.effects.isNotEmpty) ...[
          Text(
            '副作用 (${analysis.effects.length})',
            style: theme.typography.body.xs.copyWith(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: theme.colors.mutedForeground,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            key: Key('shell.inspector.runEffects.$assignmentId'),
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final eff in analysis.effects)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: eff.failed
                        ? context.visualTokens.dangerSurface
                        : context.visualTokens.hover,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: eff.failed
                          ? context.visualTokens.alertBorder
                          : context.visualTokens.borderSubtle,
                    ),
                  ),
                  child: Text(
                    '${eff.kind}: ${eff.target}${eff.count > 1 ? " ×${eff.count}" : ""}${eff.failed ? " [失败]" : ""}',
                    style: theme.typography.body.xs.copyWith(
                      fontFamily: 'monospace',
                      fontSize: 10.5,
                      color: eff.failed
                          ? context.visualTokens.dangerText
                          : theme.colors.foreground,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
        ],
        if (analysis.steps.isNotEmpty) ...[
          FocusableInteractiveControl(
            key: Key('shell.inspector.runStepsToggle.$assignmentId'),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            expanded: stepsExpanded,
            onTap: () {
              setState(() {
                if (!_expandedRunSteps.add(assignmentId)) {
                  _expandedRunSteps.remove(assignmentId);
                }
              });
            },
            child: Text(
              stepsExpanded
                  ? '收起步骤明细 (${analysis.stepCount})'
                  : '展开步骤明细 (${analysis.stepCount})',
              style: theme.typography.body.xs.copyWith(
                fontSize: 11,
                color: theme.colors.primary,
              ),
            ),
          ),
          AnimatedDisclosure(
            key: ValueKey('log-steps-$assignmentId'),
            expanded: stepsExpanded,
            builder: (_) => Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final step in analysis.steps)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        '${step.index}. [${step.kind}] ${step.label}${step.failed ? " (失败)" : ""}',
                        style: theme.typography.body.xs.copyWith(
                          fontFamily: 'monospace',
                          fontSize: 10.5,
                          color: step.failed
                              ? theme.colors.destructive
                              : theme.colors.mutedForeground,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTraceTab(BuildContext context, TicketDetailState detail) {
    final theme = context.theme;
    final trace = detail.trace;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        if (trace.isEmpty)
          Text(
            '暂无过程记录',
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          )
        else
          for (final entry in trace)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Container(
                key: Key('shell.inspector.trace.${entry.seq}'),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: context.visualTokens.borderSubtle),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '${traceEventLabel(entry.kind)} (#${entry.seq})',
                            style: theme.typography.body.xs.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        if (entry.at > 0)
                          Text(
                            formatTimestampShort(entry.at),
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11,
                              color: theme.colors.mutedForeground,
                            ),
                          ),
                      ],
                    ),
                    if (_summarizeTraceData(entry.data)
                        case final summary?) ...[
                      const SizedBox(height: 3),
                      Text(
                        summary,
                        style: theme.typography.body.xs.copyWith(
                          color: theme.colors.mutedForeground,
                        ),
                      ),
                    ],
                    if (entry.data.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      FocusableInteractiveControl(
                        key: Key('shell.inspector.traceRaw.${entry.seq}'),
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        expanded: _expandedRawSeqs.contains(entry.seq),
                        onTap: () {
                          setState(() {
                            if (!_expandedRawSeqs.add(entry.seq)) {
                              _expandedRawSeqs.remove(entry.seq);
                            }
                          });
                        },
                        child: Text(
                          _expandedRawSeqs.contains(entry.seq)
                              ? '收起原始数据'
                              : '查看原始数据',
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11,
                            color: theme.colors.primary,
                          ),
                        ),
                      ),
                      AnimatedDisclosure(
                        key: ValueKey('log-raw-${entry.seq}'),
                        expanded: _expandedRawSeqs.contains(entry.seq),
                        builder: (_) => Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: SelectableText(
                            const JsonEncoder.withIndent('  ')
                                .convert(entry.data),
                            style: theme.typography.body.xs.copyWith(
                              fontFamily: 'monospace',
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Widget _buildMetaTab(
    BuildContext context,
    TicketSummary selected,
    TicketDetailState detail,
  ) {
    final theme = context.theme;
    final why = detail.why;
    return ListView(
      padding: const EdgeInsets.symmetric(vertical: 12),
      children: [
        if (why != null) ...[
          FCard(
            key: const Key('shell.inspector.whyCard'),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '分单结论：${whyOutcomeLabel(why.outcome)}',
                    style: theme.typography.body.xs.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (why.reason != null && why.reason!.trim().isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text('判断依据：${why.reason}', style: theme.typography.body.xs),
                  ],
                  if (why.note != null && why.note!.trim().isNotEmpty)
                    Text('说明：${why.note}', style: theme.typography.body.xs),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
        FCard(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '工单基本信息',
                  style: theme.typography.body.xs.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                SelectableText(
                  '工单编号：${selected.id}',
                  style: theme.typography.body.xs,
                ),
                Text(
                  '标题：${selected.displayTitle}',
                  style: theme.typography.body.xs,
                ),
                Text(
                  '所属项目：${selected.projectLabel}',
                  style: theme.typography.body.xs,
                ),
                Text(
                  '当前状态：${selected.displayPhaseLabel}',
                  style: theme.typography.body.xs,
                ),
                if (selected.endedReason != null)
                  Text(
                    '结束说明：${selected.endedReason}',
                    style: theme.typography.body.xs,
                  ),
                if (selected.phase.isArchived)
                  Text(
                    '已归档：${selected.archivedBy ?? "系统"}${selected.archivedReason != null ? " (${selected.archivedReason})" : ""}',
                    style: theme.typography.body.xs,
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        FCard(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '结果质量反馈（用于优化后续分单与执行）',
                  style: theme.typography.body.xs.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final label in const [
                      'correct',
                      'false_wake',
                      'missed_wake',
                      'bad_output',
                    ])
                      () {
                        final submitted = detail.submittedFeedbackLabels
                            .contains(label);
                        final displayLabel = feedbackLabelText(label);
                        return FButton(
                          key: Key('shell.feedback.$label'),
                          variant: submitted
                              ? FButtonVariant.primary
                              : FButtonVariant.outline,
                          size: FButtonSizeVariant.xs,
                          mainAxisSize: MainAxisSize.min,
                          prefix: submitted
                              ? const Icon(FLucideIcons.check, size: 12)
                              : null,
                          onPress: () {
                            context.read<TicketDetailBloc>().add(
                              TicketFeedbackSubmitted(
                                ref: selected.id,
                                label: label,
                              ),
                            );
                            widget.toast?.showInfo('已提交反馈：$displayLabel');
                          },
                          child: Text(displayLabel),
                        );
                      }(),
                  ],
                ),
                if (detail.lastFeedbackLabel != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    '已记录反馈：${feedbackLabelText(detail.lastFeedbackLabel!)}',
                    key: const Key('shell.feedback.confirmation'),
                    style: theme.typography.body.xs.copyWith(
                      color: theme.colors.primary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
