import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../state/ticket_detail_bloc.dart';
import '../shared/ticket_diagnostics_helpers.dart';
import '../shared/ticket_diagnostics_widgets.dart';

import 'package:superagent_ui/superagent_ui.dart';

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

class _MemoizedRunItem {
  final TraceEntryView run;
  final bool isSolo;
  final bool isRunning;
  final String title;
  final String? summary;

  const _MemoizedRunItem({
    required this.run,
    required this.isSolo,
    required this.isRunning,
    required this.title,
    required this.summary,
  });
}

class _MemoizedTraceItem {
  final TraceEntryView entry;
  final String? summary;

  const _MemoizedTraceItem({required this.entry, required this.summary});
}

class _TaskDiagnosticsTabState extends State<TaskDiagnosticsTab> {
  final Set<String> _expandedRunSteps = {};
  List<_MemoizedRunItem> _runs = const [];
  List<_MemoizedTraceItem> _traceRows = const [];

  @override
  void initState() {
    super.initState();
    _rebuildCache();
  }

  @override
  void didUpdateWidget(covariant TaskDiagnosticsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ticket.id != widget.ticket.id) {
      _expandedRunSteps.clear();
      _rebuildCache();
      return;
    }
    if (!identical(oldWidget.detail.trace, widget.detail.trace)) {
      _rebuildCache();
    }
  }

  void _rebuildCache() {
    final trace = widget.detail.trace;
    final traceRows = <_MemoizedTraceItem>[];
    final rawRunEntries = <TraceEntryView>[];
    final summaryBySeq = <int, String?>{};
    final soloDurationBySeq = <int, int?>{};

    ({TraceEntryView entry, int index})? lastDispatchedAny;
    ({TraceEntryView entry, int index})? lastDispatchedNullRole;
    final lastDispatchedByRole =
        <String, ({TraceEntryView entry, int index})>{};

    for (var i = 0; i < trace.length; i++) {
      final entry = trace[i];
      final summary = summarizeTraceData(entry.data);
      summaryBySeq[entry.seq] = summary;
      traceRows.add(_MemoizedTraceItem(entry: entry, summary: summary));

      if (entry.kind == 'role.dispatched') {
        final rec = (entry: entry, index: i);
        lastDispatchedAny = rec;
        final entryRole = entry.data['role']?.toString();
        if (entryRole == null) {
          lastDispatchedNullRole = rec;
        } else {
          lastDispatchedByRole[entryRole] = rec;
        }
      }

      final isSolo = isDirectSoloRun(entry);
      if (isSolo) {
        soloDurationBySeq[entry.seq] = _resolveSoloDurationMs(
          entry,
          lastDispatchedAny: lastDispatchedAny,
          lastDispatchedNullRole: lastDispatchedNullRole,
          lastDispatchedByRole: lastDispatchedByRole,
        );
      }

      if (entry.kind == 'assignment.ended' ||
          entry.kind == 'assignment.started' ||
          isSolo) {
        rawRunEntries.add(entry);
      }
    }

    final dedupedRuns = deduplicateRunEntries(rawRunEntries);
    final memoRuns = <_MemoizedRunItem>[];
    for (final run in dedupedRuns) {
      final isSolo = isDirectSoloRun(run);
      final isRunning = run.kind == 'assignment.started';
      final roleName = run.data['role']?.toString();
      final title = isSolo
          ? directExecutionRunTitle(
              roleName: roleName,
              assignmentId: run.assignmentId,
            )
          : '${traceEventLabel(run.kind)}${run.assignmentId != null ? ' · ${run.assignmentId}' : ''}';
      final baseSummary = summaryBySeq[run.seq];
      final soloDurationMs = isSolo ? soloDurationBySeq[run.seq] : null;
      final summary = isSolo
          ? [
              ?baseSummary,
              if (soloDurationMs != null)
                '耗时: ${formatDurationHuman(soloDurationMs)}',
            ].join(' · ')
          : baseSummary;
      memoRuns.add(
        _MemoizedRunItem(
          run: run,
          isSolo: isSolo,
          isRunning: isRunning,
          title: title,
          summary: summary,
        ),
      );
    }

    _runs = memoRuns;
    _traceRows = traceRows;
  }

  int? _resolveSoloDurationMs(
    TraceEntryView run, {
    required ({TraceEntryView entry, int index})? lastDispatchedAny,
    required ({TraceEntryView entry, int index})? lastDispatchedNullRole,
    required Map<String, ({TraceEntryView entry, int index})>
    lastDispatchedByRole,
  }) {
    if (run.at <= 0) return null;
    final role = run.data['role']?.toString();
    TraceEntryView? dispatched;
    if (role == null) {
      dispatched = lastDispatchedAny?.entry;
    } else {
      final byRole = lastDispatchedByRole[role];
      final nullRole = lastDispatchedNullRole;
      if (byRole != null && nullRole != null) {
        dispatched = byRole.index > nullRole.index
            ? byRole.entry
            : nullRole.entry;
      } else {
        dispatched = byRole?.entry ?? nullRole?.entry;
      }
    }
    if (dispatched == null ||
        dispatched.seq >= run.seq ||
        dispatched.at <= 0 ||
        run.at <= dispatched.at) {
      return null;
    }
    return run.at - dispatched.at;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final detail = widget.detail;
    final selected = widget.ticket;
    final runs = _runs;
    final traceRows = _traceRows;
    final why = detail.why;

    return CustomScrollView(
      key: const Key('shell.execution.diagnosticsTab'),
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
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
                  ),
              ],
            ),
          ),
        ),
        if (runs.isNotEmpty)
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            sliver: SliverList.builder(
              itemCount: runs.length,
              itemBuilder: (context, index) => Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: _buildRunCard(context, runs[index], detail),
              ),
            ),
          ),
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          sliver: SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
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
                  onFeedbackSubmitted: (_, displayLabel) =>
                      ActionToastScope.maybeOf(context)
                          ?.showInfo('已提交反馈：$displayLabel'),
                ),
                const SizedBox(height: 14),
                Text(
                  '全过程 Trace (${traceRows.length})',
                  style: theme.typography.body.xs.copyWith(
                    fontWeight: FontWeight.w600,
                    color: tokens.textSecondary,
                  ),
                ),
                const SizedBox(height: 6),
              ],
            ),
          ),
        ),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          sliver: SliverList.builder(
            itemCount: traceRows.length,
            itemBuilder: (context, index) {
              final item = traceRows[index];
              return Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: _DiagnosticsTraceRow(
                  key: ValueKey('diag-trace-row-${item.entry.seq}'),
                  entry: item.entry,
                  summary: item.summary,
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildRunCard(
    BuildContext context,
    _MemoizedRunItem item,
    TicketDetailState detail,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final run = item.run;
    final isSolo = item.isSolo;
    final isRunning = item.isRunning;
    final title = item.title;
    final summary = item.summary;
    final aid = run.assignmentId;

    return SaCard(
      padding: EdgeInsets.zero,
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
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radius2xs,
                      ),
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
            if (summary != null && summary.isNotEmpty) ...[
              const SizedBox(height: 3),
              Text(
                summary,
                style: theme.typography.body.xs.copyWith(
                  color: tokens.textSecondary,
                ),
              ),
            ],
            if (isSolo) ...[
              const SizedBox(height: 6),
              Text(
                directExecutionNoLogHint,
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11,
                  color: theme.colors.mutedForeground,
                ),
              ),
            ] else if (aid != null) ...[
              const SizedBox(height: 8),
              _buildRunAnalysisSection(
                context,
                aid,
                detail,
                isRunning: isRunning,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildRunAnalysisSection(
    BuildContext context,
    String aid,
    TicketDetailState detail, {
    required bool isRunning,
  }) {
    final runDetail = detail.runDetails[aid];
    final loading = detail.loadingRunIds.contains(aid);
    final analysis = runDetail?.analysis;

    if (runDetail == null) {
      return SaButton.custom(
        key: Key('shell.execution.loadRunAnalysis.$aid'),
        variant: SaButtonVariant.outline,
        size: SaButtonSize.xs,
        mainAxisSize: MainAxisSize.min,
        onPressed: loading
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
      );
    }

    if (analysis == null) {
      final hasArchive = runDetail.data['archive'] != null;
      final reason = !hasArchive
          ? '该次执行无运行留档（可能已提前停止或未生成留档）'
          : runDetail.files.isEmpty
          ? '留档目录不存在或已清理，无法分析耗时与副作用'
          : '未解析到耗时或副作用数据（若刚更新服务端代码，请重启 Hub 后重试）';
      return _buildEmptyAnalysisRow(
        context,
        aid: aid,
        reason: reason,
        loading: loading,
      );
    }

    final tb = analysis.timingBreakdown;
    if (tb.totalMs <= 0 && analysis.effects.isEmpty && analysis.steps.isEmpty) {
      return _buildEmptyAnalysisRow(
        context,
        aid: aid,
        reason: '留档中无耗时或工具调用记录',
        loading: loading,
      );
    }

    return TicketRunAnalysisPanel(
      assignmentId: aid,
      analysis: analysis,
      stepsExpanded: _expandedRunSteps.contains(aid),
      disclosureKeyPrefix: 'diag-steps',
      onToggleSteps: () => setState(() {
        if (!_expandedRunSteps.add(aid)) {
          _expandedRunSteps.remove(aid);
        }
      }),
    );
  }

  Widget _buildEmptyAnalysisRow(
    BuildContext context, {
    required String aid,
    required String reason,
    required bool loading,
  }) {
    final theme = context.theme;
    return Row(
      key: Key('shell.execution.runAnalysisEmpty.$aid'),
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
          key: Key('shell.execution.reloadRunAnalysis.$aid'),
          enabled: !loading,
          disabledMouseCursor: SystemMouseCursors.basic,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          onTap: loading
              ? null
              : () => context.read<TicketDetailBloc>().add(
                  TicketRunDetailRequested(aid),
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
}

class _DiagnosticsTraceRow extends StatefulWidget {
  final TraceEntryView entry;
  final String? summary;

  const _DiagnosticsTraceRow({
    super.key,
    required this.entry,
    required this.summary,
  });

  @override
  State<_DiagnosticsTraceRow> createState() => _DiagnosticsTraceRowState();
}

class _DiagnosticsTraceRowState extends State<_DiagnosticsTraceRow> {
  bool _rawExpanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final entry = widget.entry;
    final summary = widget.summary;

    return Container(
      key: Key('shell.execution.trace.${entry.seq}'),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: tokens.card,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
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
          if (summary != null) ...[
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
              expanded: _rawExpanded,
              toggleKey: Key('shell.execution.traceRaw.${entry.seq}'),
              disclosureKey: ValueKey('diag-raw-${entry.seq}'),
              onToggle: () => setState(() => _rawExpanded = !_rawExpanded),
            ),
          ],
        ],
      ),
    );
  }
}
