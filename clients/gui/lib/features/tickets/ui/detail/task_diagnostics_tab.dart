import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/run_timing_bar.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../state/ticket_detail_bloc.dart';

/// Inline diagnostics view (Run Analysis for both running and ended runs,
/// Trace timeline with raw JSON toggle, Why routing summary, and Feedback).
class TaskDiagnosticsTab extends StatefulWidget {
  final TicketSummary ticket;
  final TicketDetailState detail;

  const TaskDiagnosticsTab({
    super.key,
    required this.ticket,
    required this.detail,
  });

  @override
  State<TaskDiagnosticsTab> createState() => _TaskDiagnosticsTabState();
}

class _TaskDiagnosticsTabState extends State<TaskDiagnosticsTab> {
  final Set<int> _expandedRawSeqs = {};
  final Set<String> _expandedRunSteps = {};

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
    return parts.isNotEmpty ? parts.join(' · ') : null;
  }

  List<TraceEntryView> _dedupedRuns(TicketDetailState detail) {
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
    return runs;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final detail = widget.detail;
    final selected = widget.ticket;
    final runs = _dedupedRuns(detail);
    final why = detail.why;

    return ListView(
      key: const Key('shell.execution.diagnosticsTab'),
      padding: const EdgeInsets.all(12),
      children: [
        if (why != null) ...[
          FCard(
            key: const Key('shell.execution.diagnostics.why'),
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
          const SizedBox(height: 12),
        ],
        Text(
          '执行记录与副作用 (${runs.length})',
          style: theme.typography.body.xs.copyWith(
            fontWeight: FontWeight.w600,
            color: tokens.textSecondary,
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
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _buildRunCard(context, run, detail),
            ),
        const SizedBox(height: 10),
        Text(
          '质量反馈',
          style: theme.typography.body.xs.copyWith(
            fontWeight: FontWeight.w600,
            color: tokens.textSecondary,
          ),
        ),
        const SizedBox(height: 6),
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
                final submitted = detail.submittedFeedbackLabels.contains(
                  label,
                );
                return FButton(
                  key: Key('shell.execution.feedback.$label'),
                  variant: submitted
                      ? FButtonVariant.primary
                      : FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  prefix: submitted
                      ? const Icon(FLucideIcons.check, size: 12)
                      : null,
                  onPress: () => context.read<TicketDetailBloc>().add(
                    TicketFeedbackSubmitted(ref: selected.id, label: label),
                  ),
                  child: Text(feedbackLabelText(label)),
                );
              }(),
          ],
        ),
        if (detail.submittedFeedbackLabels.isNotEmpty) ...[
          const SizedBox(height: 6),
          Row(
            key: const Key('shell.feedback.confirmation'),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(FLucideIcons.check, size: 12, color: theme.colors.primary),
              const SizedBox(width: 4),
              Text(
                '已记录反馈',
                style: theme.typography.body.xs.copyWith(
                  color: theme.colors.primary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 14),
        Text(
          '全过程 Trace (${detail.trace.length})',
          style: theme.typography.body.xs.copyWith(
            fontWeight: FontWeight.w600,
            color: tokens.textSecondary,
          ),
        ),
        const SizedBox(height: 6),
        for (final entry in detail.trace)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Container(
              key: Key('shell.execution.trace.${entry.seq}'),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: tokens.card,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: tokens.borderSubtle),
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
                            fontSize: 10.5,
                            color: tokens.textTertiary,
                          ),
                        ),
                    ],
                  ),
                  if (_summarizeTraceData(entry.data) case final summary?) ...[
                    const SizedBox(height: 2),
                    Text(
                      summary,
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textSecondary,
                      ),
                    ),
                  ],
                  if (entry.data.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    FocusableInteractiveControl(
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusXs,
                      ),
                      expanded: _expandedRawSeqs.contains(entry.seq),
                      onTap: () => setState(() {
                        if (!_expandedRawSeqs.add(entry.seq)) {
                          _expandedRawSeqs.remove(entry.seq);
                        }
                      }),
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
                      key: ValueKey('diag-raw-${entry.seq}'),
                      expanded: _expandedRawSeqs.contains(entry.seq),
                      builder: (_) => Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: SelectableText(
                          const JsonEncoder.withIndent('  ')
                              .convert(entry.data),
                          style: theme.typography.body.xs.copyWith(
                            fontFamily: 'monospace',
                            fontSize: 10.5,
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

  Widget _buildRunCard(
    BuildContext context,
    TraceEntryView run,
    TicketDetailState detail,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isSolo = run.kind == 'role.reported' && run.data['direct'] == true;
    final isRunning = run.kind == 'assignment.started';
    final roleName = run.data['role']?.toString();
    final title = isSolo
        ? directExecutionRunTitle(roleName: roleName)
        : '${traceEventLabel(run.kind)}${run.assignmentId != null ? ' · ${run.assignmentId}' : ''}';
    final summary = _summarizeTraceData(run.data);
    final aid = run.assignmentId;
    final runDetail = aid != null ? detail.runDetails[aid] : null;
    final loading = aid != null && detail.loadingRunIds.contains(aid);
    final analysis = runDetail?.analysis;

    return FCard(
      key: Key('shell.execution.run.${run.seq}'),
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
                if (isRunning) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.statusSuccessSurface,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      '运行中',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: statusToneColors(StatusTone.live, tokens).text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                if (run.at > 0)
                  Text(
                    formatTimestampShort(run.at),
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 10.5,
                      color: tokens.textTertiary,
                    ),
                  ),
              ],
            ),
            if (summary != null) ...[
              const SizedBox(height: 3),
              Text(
                summary,
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textSecondary,
                ),
              ),
            ],
            if (!isSolo && aid != null) ...[
              const SizedBox(height: 8),
              if (analysis == null)
                FButton(
                  key: Key('shell.execution.loadRunAnalysis.$aid'),
                  variant: FButtonVariant.outline,
                  size: FButtonSizeVariant.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPress: loading
                      ? null
                      : () => context.read<TicketDetailBloc>().add(
                          TicketRunDetailRequested(aid),
                        ),
                  child: Text(
                    loading
                        ? '正在分析…'
                        : isRunning
                        ? '刷新实时分析'
                        : '加载耗时与副作用分析',
                  ),
                )
              else ...[
                if (analysis.timingBreakdown.totalMs > 0)
                  RunTimingBar(
                    key: Key('shell.inspector.runTiming.$aid'),
                    timing: analysis.timingBreakdown,
                  ),
                if (analysis.effects.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    key: Key('shell.inspector.runEffects.$aid'),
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
                                ? tokens.dangerSurface
                                : tokens.hover,
                            borderRadius: BorderRadius.circular(4),
                            border: Border.all(
                              color: eff.failed
                                  ? tokens.alertBorder
                                  : tokens.borderSubtle,
                            ),
                          ),
                          child: Text(
                            '${eff.kind}: ${eff.target}${eff.count > 1 ? ' ×${eff.count}' : ''}${eff.failed ? ' [失败]' : ''}',
                            style: theme.typography.body.xs.copyWith(
                              fontFamily: 'monospace',
                              fontSize: 10.5,
                              color: eff.failed
                                  ? theme.colors.destructive
                                  : theme.colors.foreground,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
                if (analysis.steps.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  FocusableInteractiveControl(
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    expanded: _expandedRunSteps.contains(aid),
                    onTap: () => setState(() {
                      if (!_expandedRunSteps.add(aid)) {
                        _expandedRunSteps.remove(aid);
                      }
                    }),
                    child: Text(
                      _expandedRunSteps.contains(aid)
                          ? '收起步骤明细 (${analysis.stepCount})'
                          : '展开步骤明细 (${analysis.stepCount})',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: theme.colors.primary,
                      ),
                    ),
                  ),
                  AnimatedDisclosure(
                    key: ValueKey('diag-steps-$aid'),
                    expanded: _expandedRunSteps.contains(aid),
                    builder: (_) => Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final step in analysis.steps)
                            Text(
                              '${step.index}. [${step.kind}] ${step.label}${step.failed ? ' (失败)' : ''}',
                              style: theme.typography.body.xs.copyWith(
                                fontFamily: 'monospace',
                                fontSize: 10.5,
                                color: step.failed
                                    ? theme.colors.destructive
                                    : tokens.textSecondary,
                              ),
                            ),
                        ],
                      ),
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
