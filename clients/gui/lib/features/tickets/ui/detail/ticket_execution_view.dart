import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/role_avatar.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../../core/widgets/ticket_worker_chip.dart';
import '../../../governance/state/governance_bloc.dart';
import '../../state/ticket_detail_bloc.dart';
import 'task_diagnostics_tab.dart';
import 'ticket_session_progress.dart';
import 'worker_stream_tab.dart';
import 'workspace_todo_checklist.dart';

enum _ExecutionViewMode { live, raw, diagnostics }

enum _ExecutionStepFilter { all, key, errors }

typedef _ToolStats = ({int read, int write, int shell, int error});
typedef _AssignmentMeta = ({
  String? profile,
  String? agent,
  bool running,
  int? durationMs,
});

sealed class _ExecutionTimelineItem {
  const _ExecutionTimelineItem();
}

final class _SummaryRowItem extends _ExecutionTimelineItem {
  final String text;
  const _SummaryRowItem(this.text);
}

final class _SegmentHeaderItem extends _ExecutionTimelineItem {
  final String assignmentId;
  final _AssignmentMeta? info;
  final Key segmentKey;
  final bool nested;
  final bool isFirstNested;

  const _SegmentHeaderItem({
    required this.assignmentId,
    required this.info,
    required this.segmentKey,
    required this.nested,
    required this.isFirstNested,
  });
}

final class _StepRowItem extends _ExecutionTimelineItem {
  final TicketActivity activity;
  final bool live;
  final bool nested;

  const _StepRowItem({
    required this.activity,
    required this.live,
    required this.nested,
  });
}

final class _SegmentSpacerItem extends _ExecutionTimelineItem {
  final bool nested;

  const _SegmentSpacerItem({required this.nested});
}

/// First-class `执行过程` view hosted inside Right Panel:
/// - **L1**: Sticky execution summary header, unclamped scrollable timeline grouped
///   by Role vs Worker assignment segments, and inline live run analysis.
/// - **L2**: Pinned Todo checklist, full readable progress text, expandable diff/command
///   inputs, sanitized successful tool outputs, auto-expanded errors, and collapsible
///   thinking/reasoning prose (collapsed by default).
/// - **L3**: On-demand incremental raw run stream tail (`原始输出`).
class TicketExecutionView extends StatefulWidget {
  final TicketSummary ticket;
  final TicketDetailState detail;
  final GovernanceState gov;
  final bool isVisible;
  final String? monoFontFamily;
  final double monoFontSize;

  const TicketExecutionView({
    super.key,
    required this.ticket,
    required this.detail,
    required this.gov,
    this.isVisible = true,
    this.monoFontFamily,
    this.monoFontSize = defaultMonoFontSize,
  });

  @override
  State<TicketExecutionView> createState() => _TicketExecutionViewState();
}

class _TicketExecutionViewState extends State<TicketExecutionView> {
  final ScrollController _liveScrollController = ScrollController();
  TicketDetailBloc? _detailBloc;
  bool _reportedDiagnosticsVisible = false;
  _ExecutionViewMode _mode = _ExecutionViewMode.live;
  _ExecutionStepFilter _filter = _ExecutionStepFilter.all;
  String? _streamAssignmentId;
  bool _todoExpanded = true;
  bool _autoFollow = true;
  bool _settledExpanded = false;
  int _lastActivityLength = 0;
  bool _programmaticScroll = false;

  _ToolStats _stats = (read: 0, write: 0, shell: 0, error: 0);
  int? _cachedElapsedMs;
  List<TodoProgressItem> _todos = const [];
  String _summaryLine = '';
  Map<String, _AssignmentMeta> _cachedAssignmentMeta = const {};
  bool _hasFilteredSteps = false;
  List<_ExecutionTimelineItem> _timelineItems = const [];

  @override
  void initState() {
    super.initState();
    _lastActivityLength = widget.detail.activity.length;
    _liveScrollController.addListener(_handleScroll);
    _rebuildAllCaches();
  }

  void _syncDiagnosticsVisibility() {
    final nextVisible =
        widget.isVisible && _mode == _ExecutionViewMode.diagnostics;
    if (nextVisible == _reportedDiagnosticsVisible) return;
    _reportedDiagnosticsVisible = nextVisible;
    _detailBloc?.add(TicketDiagnosticsVisibilityChanged(nextVisible));
  }

  void _setMode(_ExecutionViewMode nextMode) {
    if (_mode == nextMode) return;
    setState(() => _mode = nextMode);
    _syncDiagnosticsVisibility();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _detailBloc = context.read<TicketDetailBloc?>();
    _syncDiagnosticsVisibility();
  }

  @override
  void didUpdateWidget(covariant TicketExecutionView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ticket.id != widget.ticket.id) {
      _mode = _ExecutionViewMode.live;
      _syncDiagnosticsVisibility();
      _filter = _ExecutionStepFilter.all;
      _streamAssignmentId = null;
      _autoFollow = true;
      _settledExpanded = false;
      _lastActivityLength = widget.detail.activity.length;
      _rebuildAllCaches();
      return;
    }
    if (oldWidget.isVisible != widget.isVisible) {
      _syncDiagnosticsVisibility();
    }

    final activityChanged = !identical(
      oldWidget.detail.activity,
      widget.detail.activity,
    );
    final traceChanged = !identical(
      oldWidget.detail.trace,
      widget.detail.trace,
    );
    final workingChanged =
        oldWidget.ticket.phase.isWorking != widget.ticket.phase.isWorking;

    if (activityChanged) {
      _recomputeActivityCaches();
    }
    if (traceChanged) {
      _cachedAssignmentMeta = _assignmentMeta();
    }
    if (activityChanged || traceChanged || workingChanged) {
      _cachedElapsedMs = _elapsedMs();
      _rebuildTimelineItems();
    }

    final nextLen = widget.detail.activity.length;
    final appended = nextLen > _lastActivityLength;
    _lastActivityLength = nextLen;
    if (appended && _mode == _ExecutionViewMode.live && _autoFollow) {
      _scheduleScrollToBottom();
    }
  }

  void _rebuildAllCaches() {
    _recomputeActivityCaches();
    _cachedAssignmentMeta = _assignmentMeta();
    _cachedElapsedMs = _elapsedMs();
    _rebuildTimelineItems();
  }

  void _recomputeActivityCaches() {
    final activities = widget.detail.activity;
    _stats = _toolStats(activities);
    _todos = _latestTodos(activities);
    _summaryLine = ticketSessionSummaryLine(activities);
  }

  void _rebuildTimelineItems() {
    final allActivities = widget.detail.activity;
    final filtered = _filteredActivities(allActivities);
    _hasFilteredSteps = filtered.isNotEmpty;
    if (filtered.isEmpty) {
      _timelineItems = const [];
      return;
    }

    final isTicketWorking = widget.ticket.phase.isWorking;
    final showSummaryRow =
        !isTicketWorking && _filter == _ExecutionStepFilter.all;
    final showSteps =
        isTicketWorking ||
        _filter != _ExecutionStepFilter.all ||
        _settledExpanded;

    final items = <_ExecutionTimelineItem>[];
    if (showSummaryRow) {
      items.add(_SummaryRowItem(_summaryLine));
    }
    if (showSteps) {
      final groups = _groupByAssignment(filtered);
      final seenAssignments = <String>{};
      var isFirstNested = showSummaryRow;
      for (final (gIdx, group) in groups.indexed) {
        final segKey = Key(
          seenAssignments.add(group.assignmentId)
              ? 'shell.execution.segment.${group.assignmentId}'
              : 'shell.execution.segment.${group.assignmentId}.${group.items.first.id}',
        );
        items.add(
          _SegmentHeaderItem(
            assignmentId: group.assignmentId,
            info: _cachedAssignmentMeta[group.assignmentId],
            segmentKey: segKey,
            nested: showSummaryRow,
            isFirstNested: isFirstNested,
          ),
        );
        isFirstNested = false;
        for (final (iIdx, act) in group.items.indexed) {
          items.add(
            _StepRowItem(
              activity: act,
              live:
                  isTicketWorking &&
                  gIdx == groups.length - 1 &&
                  iIdx == group.items.length - 1,
              nested: showSummaryRow,
            ),
          );
        }
        items.add(_SegmentSpacerItem(nested: showSummaryRow));
      }
    }
    _timelineItems = items;
  }

  void _setFilter(_ExecutionStepFilter next) {
    if (_filter == next) return;
    setState(() {
      _filter = next;
      _rebuildTimelineItems();
    });
  }

  void _toggleSettledExpanded() {
    setState(() {
      _settledExpanded = !_settledExpanded;
      _rebuildTimelineItems();
    });
  }

  void _jumpToBottomNow() {
    if (!_liveScrollController.hasClients) return;
    _programmaticScroll = true;
    try {
      _liveScrollController.jumpTo(
        _liveScrollController.position.maxScrollExtent,
      );
    } finally {
      _programmaticScroll = false;
    }
  }

  void _scheduleScrollToBottom({int remainingPasses = 2}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_liveScrollController.hasClients || !_autoFollow) return;
      final pos = _liveScrollController.position;
      final target = pos.maxScrollExtent;
      if ((target - pos.pixels).abs() > 0.5) {
        _jumpToBottomNow();
        if (remainingPasses > 0) {
          _scheduleScrollToBottom(remainingPasses: remainingPasses - 1);
        }
      }
    });
  }

  void _handleScroll() {
    if (_programmaticScroll || !_liveScrollController.hasClients) return;
    final pos = _liveScrollController.position;
    final nearBottom = pos.maxScrollExtent - pos.pixels <= 40;
    if (nearBottom != _autoFollow && mounted) {
      setState(() => _autoFollow = nearBottom);
    }
  }

  @override
  void dispose() {
    if (_reportedDiagnosticsVisible) {
      _reportedDiagnosticsVisible = false;
      _detailBloc?.add(const TicketDiagnosticsVisibilityChanged(false));
    }
    _liveScrollController.removeListener(_handleScroll);
    _liveScrollController.dispose();
    super.dispose();
  }

  List<TodoProgressItem> _latestTodos(List<TicketActivity> activities) {
    for (var i = activities.length - 1; i >= 0; i--) {
      final todos = activities[i].meta?.todos;
      if (todos != null && todos.isNotEmpty) return todos;
    }
    return const [];
  }

  int? _elapsedMs() {
    int? startAt;
    int? endAt;
    for (final e in widget.detail.trace) {
      if (e.kind == 'assignment.started' && e.at > 0) {
        if (startAt == null || e.at < startAt) startAt = e.at;
      }
      if (e.kind == 'assignment.ended' && e.at > 0) {
        if (endAt == null || e.at > endAt) endAt = e.at;
      }
    }
    if (startAt == null && widget.detail.activity.isNotEmpty) {
      startAt = widget.detail.activity.first.at;
    }
    if (startAt == null || startAt <= 0) return null;
    if (widget.ticket.phase.isWorking) {
      final lastActAt = widget.detail.activity.isNotEmpty
          ? widget.detail.activity.last.at
          : startAt;
      final candidate = lastActAt > startAt ? lastActAt : startAt;
      return candidate > startAt ? candidate - startAt : null;
    }
    final finish =
        endAt ??
        (widget.detail.activity.isNotEmpty
            ? widget.detail.activity.last.at
            : null);
    if (finish == null || finish <= startAt) return null;
    return finish - startAt;
  }

  ({int read, int write, int shell, int error}) _toolStats(
    List<TicketActivity> activities,
  ) {
    var read = 0;
    var write = 0;
    var shell = 0;
    var error = 0;
    for (final a in activities) {
      if (!a.isTool) continue;
      if (a.meta?.isError == true) error++;
      final name = a.toolName.toLowerCase();
      if (name == 'read' ||
          name == 'read_file' ||
          name == 'file_read' ||
          name == 'view' ||
          name == 'grep' ||
          name == 'glob' ||
          name == 'search') {
        read++;
      } else if (name == 'edit' ||
          name == 'edit_file' ||
          name == 'multiedit' ||
          name == 'write' ||
          name == 'write_file' ||
          name == 'file_change') {
        write++;
      } else if (name == 'bash' ||
          name == 'shell' ||
          name == 'exec' ||
          name == 'command_execution' ||
          name == 'run_command') {
        shell++;
      }
    }
    return (read: read, write: write, shell: shell, error: error);
  }

  Map<String, ({String? profile, String? agent, bool running, int? durationMs})>
  _assignmentMeta() {
    final map =
        <
          String,
          ({String? profile, String? agent, bool running, int? durationMs})
        >{};
    for (final e in widget.detail.trace) {
      final aid = e.assignmentId;
      if (aid == null || aid.isEmpty) continue;
      if (e.kind == 'assignment.started') {
        final assignee = e.data['assignee'];
        final profile = assignee is Map<String, dynamic>
            ? assignee['profile']?.toString()
            : null;
        final agent = assignee is Map<String, dynamic>
            ? assignee['agent']?.toString()
            : null;
        map[aid] = (
          profile: profile,
          agent: agent,
          running: true,
          durationMs: null,
        );
      } else if (e.kind == 'assignment.ended') {
        final prev = map[aid];
        final dur = e.data['durationMs'] is num
            ? (e.data['durationMs'] as num).toInt()
            : null;
        map[aid] = (
          profile: prev?.profile,
          agent: prev?.agent,
          running: false,
          durationMs: dur,
        );
      }
    }
    return map;
  }

  List<TicketActivity> _filteredActivities(List<TicketActivity> all) {
    return switch (_filter) {
      _ExecutionStepFilter.key => all.where((a) {
        return a.isText || a.isTodo || (a.isTool && a.meta?.isError == true);
      }).toList(),
      _ExecutionStepFilter.errors =>
        all.where((a) => a.isTool && a.meta?.isError == true).toList(),
      _ExecutionStepFilter.all => all,
    };
  }

  List<({String assignmentId, List<TicketActivity> items})> _groupByAssignment(
    List<TicketActivity> activities,
  ) {
    final groups = <({String assignmentId, List<TicketActivity> items})>[];
    for (final a in activities) {
      final aid = a.assignmentId.isNotEmpty ? a.assignmentId : 'default';
      if (groups.isEmpty || groups.last.assignmentId != aid) {
        groups.add((assignmentId: aid, items: [a]));
      } else {
        groups.last.items.add(a);
      }
    }
    return groups;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final t = widget.ticket;
    final allActivities = widget.detail.activity;
    final stats = _stats;
    final elapsed = _cachedElapsedMs;
    final todos = _todos;

    return Column(
      key: Key('shell.execution.view.${t.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Sticky Summary Header
        Container(
          key: const Key('shell.execution.header'),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          decoration: BoxDecoration(
            color: tokens.panel,
            border: Border(bottom: BorderSide(color: tokens.hairline)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 5,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  StatusBadge(
                    tone: ticketStatusTone(t),
                    label: t.displayPhaseLabel,
                    live: t.phase.isWorking,
                    compact: true,
                  ),
                  if (t.worker case final worker?)
                    TicketWorkerChip(
                      key: Key('shell.execution.worker.${t.id}'),
                      worker: worker,
                    )
                  else if (t.role != null && t.role!.isNotEmpty)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        RoleAvatar(
                          roleName: t.role!,
                          avatar: widget.gov.avatarForRole(t.role!),
                          size: 14,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          t.role!,
                          style: theme.typography.body.xs.copyWith(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  Text(
                    '${allActivities.length} 步',
                    style: theme.typography.body.xs.copyWith(
                      fontSize: 11.5,
                      color: tokens.textSecondary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  if (stats.read > 0 || stats.write > 0 || stats.shell > 0)
                    Text(
                      '读 ${stats.read} · 改 ${stats.write} · 命令 ${stats.shell}',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        color: tokens.textTertiary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  if (stats.error > 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.dangerSurface,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radius2xs,
                        ),
                      ),
                      child: Text(
                        '报错 ${stats.error}',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w600,
                          color: tokens.dangerText,
                        ),
                      ),
                    ),
                  if (elapsed != null)
                    Text(
                      formatDurationHuman(elapsed),
                      style: buildMonoTextStyle(
                        base: theme.typography.body.xs,
                        fontSize: 11,
                        color: tokens.textTertiary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  _ModePill(
                    pillKey: const Key('shell.execution.mode.live'),
                    label: '实时流',
                    active: _mode == _ExecutionViewMode.live,
                    onTap: () => _setMode(_ExecutionViewMode.live),
                  ),
                  _ModePill(
                    pillKey: const Key('shell.execution.mode.raw'),
                    label: '原始输出',
                    active: _mode == _ExecutionViewMode.raw,
                    onTap: () => _setMode(_ExecutionViewMode.raw),
                  ),
                  _ModePill(
                    pillKey: const Key('shell.execution.mode.diagnostics'),
                    label: '诊断',
                    active: _mode == _ExecutionViewMode.diagnostics,
                    onTap: () => _setMode(_ExecutionViewMode.diagnostics),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (_mode == _ExecutionViewMode.live)
          if (widget.detail.todos.isNotEmpty || widget.detail.todosLoaded)
            KeyedSubtree(
              key: const Key('shell.execution.todoCard'),
              child: WorkspaceTodoChecklist(
                key: ValueKey('shell.execution.todoCard.${t.id}'),
                ticketId: t.id,
                todos: widget.detail.todos,
                mutating: widget.detail.todosMutating,
                error: widget.detail.todosError,
                initiallyExpanded: widget.detail.todos.isNotEmpty,
                readOnly: t.phase.isArchived,
                onCreate: (content) => context.read<TicketDetailBloc>().add(
                  TicketTodoCreateRequested(ticketId: t.id, content: content),
                ),
                onUpdateContent: (id, content) =>
                    context.read<TicketDetailBloc>().add(
                      TicketTodoUpdateRequested(
                        ticketId: t.id,
                        id: id,
                        content: content,
                      ),
                    ),
                onToggle: (id) => context.read<TicketDetailBloc>().add(
                  TicketTodoToggleRequested(ticketId: t.id, id: id),
                ),
                onDelete: (id) => context.read<TicketDetailBloc>().add(
                  TicketTodoDeleteRequested(ticketId: t.id, id: id),
                ),
              ),
            )
          else if (todos.isNotEmpty)
            _buildTodoCard(context, todos),
        Expanded(
          child: switch (_mode) {
            _ExecutionViewMode.raw => WorkerStreamTab(
              ticket: t,
              detail: widget.detail,
              initialAssignmentId: _streamAssignmentId,
              isVisible: widget.isVisible,
              monoFontFamily: widget.monoFontFamily,
              monoFontSize: widget.monoFontSize,
            ),
            _ExecutionViewMode.diagnostics => TaskDiagnosticsTab(
              ticket: t,
              detail: widget.detail,
            ),
            _ExecutionViewMode.live => _buildLiveTimeline(
              context,
              allActivities,
            ),
          },
        ),
      ],
    );
  }

  Widget _buildTodoCard(BuildContext context, List<TodoProgressItem> todos) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final done = todos.where((e) => e.isCompleted).length;
    final total = todos.length;
    final progress = total == 0 ? 0.0 : done / total;

    return Container(
      key: const Key('shell.execution.todoCard'),
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: tokens.softCard,
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FocusableInteractiveControl(
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            expanded: _todoExpanded,
            onTap: () => setState(() => _todoExpanded = !_todoExpanded),
            child: Row(
              children: [
                AnimatedDisclosureChevron(
                  expanded: _todoExpanded,
                  size: 13,
                  color: tokens.textTertiary,
                ),
                const SizedBox(width: 5),
                Text(
                  '任务进度 $done/$total',
                  style: theme.typography.body.xs.copyWith(
                    fontWeight: FontWeight.w600,
                    color: tokens.textPrimary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusFull,
                    ),
                    child: FDeterminateProgress(
                      value: progress,
                      style: .delta(
                        constraints: const .tightFor(height: 4),
                        trackDecoration: .shapeDelta(color: tokens.hairline),
                        fillDecoration: .shapeDelta(
                          color: theme.colors.primary,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          AnimatedDisclosure(
            expanded: _todoExpanded,
            builder: (_) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 6),
                for (final item in todos)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            item.isCompleted
                                ? FLucideIcons.circleCheck
                                : item.isInProgress
                                ? FLucideIcons.loader
                                : FLucideIcons.circle,
                            size: 12,
                            color: item.isCompleted
                                ? tokens.statusSuccess
                                : item.isInProgress
                                ? theme.colors.primary
                                : tokens.textTertiary,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            item.isInProgress &&
                                    (item.activeForm?.trim().isNotEmpty == true)
                                ? item.activeForm!
                                : item.content,
                            style: theme.typography.body.xs.copyWith(
                              fontSize: 11.5,
                              color: item.isCompleted
                                  ? tokens.textTertiary
                                  : tokens.textPrimary,
                              decoration: item.isCompleted
                                  ? TextDecoration.lineThrough
                                  : null,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLiveTimeline(
    BuildContext context,
    List<TicketActivity> allActivities,
  ) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final hasErrors = _stats.error > 0;
    final isTicketWorking = widget.ticket.phase.isWorking;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
          child: Row(
            children: [
              _ModePill(
                pillKey: const Key('shell.execution.filter.all'),
                label: '全部 (${allActivities.length})',
                active: _filter == _ExecutionStepFilter.all,
                onTap: () => _setFilter(_ExecutionStepFilter.all),
              ),
              const SizedBox(width: 4),
              _ModePill(
                pillKey: const Key('shell.execution.filter.key'),
                label: '关键节点',
                active: _filter == _ExecutionStepFilter.key,
                onTap: () => _setFilter(_ExecutionStepFilter.key),
              ),
              if (hasErrors) ...[
                const SizedBox(width: 4),
                _ModePill(
                  pillKey: const Key('shell.execution.filter.errors'),
                  label: '仅报错',
                  active: _filter == _ExecutionStepFilter.errors,
                  onTap: () => _setFilter(_ExecutionStepFilter.errors),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: !_hasFilteredSteps
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Text(
                      isTicketWorking ? '任务执行中，等待首条过程步骤…' : '暂无过程步骤记录',
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textTertiary,
                      ),
                    ),
                  ),
                )
              : Stack(
                  children: [
                    ListView.builder(
                      key: const Key('shell.execution.liveList'),
                      controller: _liveScrollController,
                      padding: const EdgeInsets.fromLTRB(12, 2, 12, 16),
                      itemCount: _timelineItems.length,
                      itemBuilder: (context, index) =>
                          _buildTimelineItem(context, _timelineItems[index]),
                    ),
                    if (!_autoFollow)
                      Positioned(
                        right: 12,
                        bottom: 12,
                        child: FButton(
                          key: const Key('shell.execution.followBottom'),
                          variant: FButtonVariant.secondary,
                          size: FButtonSizeVariant.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPress: () {
                            setState(() => _autoFollow = true);
                            _jumpToBottomNow();
                            _scheduleScrollToBottom();
                          },
                          child: const Text('↓ 跟随最新'),
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _wrapNested(
    BuildContext context, {
    required bool nested,
    bool isFirstNested = false,
    required Widget child,
  }) {
    if (!nested) return child;
    return Padding(
      padding: EdgeInsets.only(left: 7, top: isFirstNested ? 2 : 0),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: context.visualTokens.hairline, width: 1),
          ),
        ),
        child: Padding(padding: const EdgeInsets.only(left: 13), child: child),
      ),
    );
  }

  Widget _buildTimelineItem(BuildContext context, _ExecutionTimelineItem item) {
    return switch (item) {
      _SummaryRowItem(:final text) => TicketSessionSummaryRow(
        text: text,
        expanded: _settledExpanded,
        onTap: _toggleSettledExpanded,
      ),
      _SegmentHeaderItem(
        :final assignmentId,
        :final info,
        :final segmentKey,
        :final nested,
        :final isFirstNested,
      ) =>
        _wrapNested(
          context,
          nested: nested,
          isFirstNested: isFirstNested,
          child: _buildSegmentHeader(
            context,
            assignmentId,
            info,
            segmentKey: segmentKey,
          ),
        ),
      _StepRowItem(:final activity, :final live, :final nested) => _wrapNested(
        context,
        nested: nested,
        child: TicketSessionStepRow(
          activity: activity,
          live: live,
          monoFontFamily: widget.monoFontFamily,
          monoFontSize: widget.monoFontSize,
        ),
      ),
      _SegmentSpacerItem(:final nested) => _wrapNested(
        context,
        nested: nested,
        child: const SizedBox(height: 8),
      ),
    };
  }

  Widget _buildSegmentHeader(
    BuildContext context,
    String assignmentId,
    ({String? profile, String? agent, bool running, int? durationMs})? info, {
    required Key segmentKey,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isRole = assignmentId.startsWith('role:');
    final roleName = isRole ? assignmentId.substring('role:'.length) : null;
    final shortAid = assignmentId.length > 14
        ? assignmentId.substring(0, 14)
        : assignmentId;
    return Padding(
      key: segmentKey,
      padding: const EdgeInsets.only(top: 6, bottom: 6),
      child: Row(
        children: [
          if (isRole) ...[
            RoleAvatar(
              roleName: roleName!,
              avatar: widget.gov.avatarForRole(roleName),
              size: 16,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '角色编排 · $roleName',
                style: theme.typography.body.xs.copyWith(
                  fontWeight: FontWeight.w600,
                  color: tokens.textSecondary,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ] else ...[
            StatusIcon(
              tone: info?.running == true ? StatusTone.live : StatusTone.muted,
              live: info?.running == true,
              size: 12,
              slotSize: 14,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                [
                  executorLabel,
                  if (info?.profile != null)
                    info!.profile!
                  else if (info?.agent != null)
                    info!.agent!,
                  shortAid,
                  if (info?.durationMs != null)
                    formatDurationHuman(info!.durationMs!),
                ].join(' · '),
                style: theme.typography.body.xs.copyWith(
                  fontWeight: FontWeight.w600,
                  color: tokens.textSecondary,
                ),
                overflow: TextOverflow.ellipsis,
              ),
            ),
            FocusableInteractiveControl(
              key: Key('shell.execution.jumpRaw.$assignmentId'),
              borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
              onTap: () {
                setState(() {
                  _streamAssignmentId = assignmentId;
                  _mode = _ExecutionViewMode.raw;
                });
                _syncDiagnosticsVisibility();
              },
              child: Text(
                '原始流 →',
                style: theme.typography.body.xs.copyWith(
                  fontSize: 11,
                  color: theme.colors.primary,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ModePill extends StatelessWidget {
  final Key pillKey;
  final String label;
  final bool active;
  final VoidCallback onTap;

  const _ModePill({
    required this.pillKey,
    required this.label,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return CompactInteractiveChip(
      key: pillKey,
      onTap: onTap,
      selected: active,
      semanticLabel: label,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      builder: (context, hovered, _) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: active
              ? tokens.active
              : hovered
              ? tokens.hover
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          border: Border.all(
            color: active ? tokens.borderFocus : tokens.hairline,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? tokens.textPrimary : tokens.textSecondary,
          ),
        ),
      ),
    );
  }
}
