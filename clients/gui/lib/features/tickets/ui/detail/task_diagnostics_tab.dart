import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../state/ticket_detail_bloc.dart';
import '../shared/ticket_diagnostics_helpers.dart';
import '../shared/ticket_diagnostics_widgets.dart';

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

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final detail = widget.detail;
    final selected = widget.ticket;
    final runs = deduplicateRunEntries(detail.runEntries);
    final why = detail.why;

    return ListView(
      key: const Key('shell.execution.diagnosticsTab'),
      padding: const EdgeInsets.all(12),
      children: [
        if (why != null) ...[
          TicketRoutingWhyCard(
            key: const Key('shell.execution.diagnostics.why'),
            why: why,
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
        TicketQualityFeedbackBar(
          ticketId: selected.id,
          submittedLabels: detail.submittedFeedbackLabels,
          buttonKeyPrefix: 'shell.execution.feedback',
          confirmationMode: FeedbackConfirmationMode.genericBadge,
        ),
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
                  if (summarizeTraceData(entry.data) case final summary?) ...[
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
                    TicketRawJsonDisclosure(
                      data: entry.data,
                      expanded: _expandedRawSeqs.contains(entry.seq),
                      disclosureKey: ValueKey('diag-raw-${entry.seq}'),
                      onToggle: () => setState(() {
                        if (!_expandedRawSeqs.add(entry.seq)) {
                          _expandedRawSeqs.remove(entry.seq);
                        }
                      }),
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
    final isSolo = isDirectSoloRun(run);
    final isRunning = run.kind == 'assignment.started';
    final roleName = run.data['role']?.toString();
    final title = isSolo
        ? directExecutionRunTitle(roleName: roleName)
        : '${traceEventLabel(run.kind)}${run.assignmentId != null ? ' · ${run.assignmentId}' : ''}';
    final summary = summarizeTraceData(run.data);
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
              else
                TicketRunAnalysisPanel(
                  assignmentId: aid,
                  analysis: analysis,
                  stepsExpanded: _expandedRunSteps.contains(aid),
                  disclosureKeyPrefix: 'diag-steps',
                  onToggleSteps: () => setState(() {
                    if (!_expandedRunSteps.add(aid)) {
                      _expandedRunSteps.remove(aid);
                    }
                  }),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
