import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/platform/system_fonts.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/ui_labels.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../../core/widgets/animated_disclosure.dart';
import '../../../../core/widgets/app_icon_button.dart';
import '../../../../core/widgets/async_state_widgets.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/layout_primitives.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../state/ticket_detail_bloc.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// L3 on-demand incremental raw run stream viewer (`stream.jsonl` + `stderr.log`).
/// Only pulls bytes when this tab is mounted; periodic tailing runs strictly when
/// [TicketDetailBloc.pollInterval] is non-null (production), keeping tests timer-free.
class WorkerStreamTab extends StatefulWidget {
  final TicketSummary ticket;
  final TicketDetailState detail;
  final String? initialAssignmentId;
  final bool isVisible;
  final String? monoFontFamily;
  final double monoFontSize;

  /// Counter incremented each time [_WorkerStreamTabState] creates a new
  /// periodic tail timer. Intended for timer-stability tests.
  static int debugTailTimerCreationCount = 0;

  const WorkerStreamTab({
    super.key,
    required this.ticket,
    required this.detail,
    this.initialAssignmentId,
    this.isVisible = true,
    this.monoFontFamily,
    this.monoFontSize = defaultMonoFontSize,
  });

  @override
  State<WorkerStreamTab> createState() => _WorkerStreamTabState();
}

typedef _TailTimerKey = ({
  String? assignmentId,
  bool isRunning,
  bool paused,
  bool restricted,
  bool isVisible,
  Duration? pollInterval,
});

class _WorkerStreamTabState extends State<WorkerStreamTab> {
  final ScrollController _scrollController = ScrollController();
  String? _selectedAssignmentId;
  String _filter = 'all'; // all | tool | text | thinking | stderr
  bool _rawJson = false;
  bool _paused = false;
  bool _autoFollow = true;
  final Set<int> _expandedSeqs = {};
  Timer? _tailTimer;
  _TailTimerKey? _tailTimerKey;
  int _lastEventCount = 0;

  List<({String id, String label, bool running})> _availableAssignments(
    TicketDetailState detail,
  ) {
    final map = <String, ({String id, String label, bool running})>{};
    for (final e in detail.trace) {
      final aid = e.assignmentId?.trim();
      if (aid == null || aid.isEmpty || aid.startsWith('role:')) continue;
      if (e.kind == 'assignment.started') {
        final assignee = e.data['assignee'];
        final profile = assignee is Map<String, dynamic>
            ? (assignee['profile'] ?? assignee['agent'])?.toString()
            : null;
        final label = profile != null && profile.isNotEmpty
            ? '$profile · ${_shortId(aid)}'
            : _shortId(aid);
        map[aid] = (id: aid, label: label, running: true);
      } else if (e.kind == 'assignment.ended') {
        final prev = map[aid];
        final label = prev?.label ?? _shortId(aid);
        map[aid] = (id: aid, label: label, running: false);
      }
    }
    final list = map.values.toList();
    return list.reversed.toList();
  }

  String _shortId(String id) => id.length > 12 ? id.substring(0, 12) : id;

  void _ensureSelectionAndFetch({bool forceReset = false}) {
    if (!widget.isVisible) {
      _syncTailTimer(null);
      return;
    }
    final options = _availableAssignments(widget.detail);
    if (options.isEmpty) {
      _selectedAssignmentId = null;
      _syncTailTimer(null);
      return;
    }
    String? target = _selectedAssignmentId;
    if (target == null || !options.any((o) => o.id == target)) {
      if (widget.initialAssignmentId != null &&
          options.any((o) => o.id == widget.initialAssignmentId)) {
        target = widget.initialAssignmentId;
      } else {
        target = options.first.id;
      }
    }
    final changed = target != _selectedAssignmentId;
    _selectedAssignmentId = target;
    if (target != null &&
        (changed ||
            forceReset ||
            !widget.detail.runStreams.containsKey(target))) {
      _lastEventCount = 0;
      context.read<TicketDetailBloc>().add(
        TicketRunStreamRequested(target, reset: forceReset),
      );
    }
    _syncTailTimer(target);
  }

  void _syncTailTimer(String? assignmentId) {
    if (!mounted || !widget.isVisible) {
      _tailTimer?.cancel();
      _tailTimer = null;
      _tailTimerKey = null;
      return;
    }
    final bloc = context.read<TicketDetailBloc>();
    final pollInterval = bloc.pollInterval;
    final streamState = assignmentId == null
        ? null
        : widget.detail.runStreams[assignmentId];
    final options = assignmentId == null
        ? const <({String id, String label, bool running})>[]
        : _availableAssignments(widget.detail);
    final isRunning =
        assignmentId != null &&
        (streamState?.running == true ||
            options.any((o) => o.id == assignmentId && o.running));
    final restricted = streamState?.restricted == true;
    final nextKey = (
      assignmentId: assignmentId,
      isRunning: isRunning,
      paused: _paused,
      restricted: restricted,
      isVisible: widget.isVisible,
      pollInterval: pollInterval,
    );
    if (_tailTimerKey == nextKey) return;
    _tailTimerKey = nextKey;
    _tailTimer?.cancel();
    _tailTimer = null;
    if (assignmentId == null ||
        _paused ||
        pollInterval == null ||
        !isRunning ||
        restricted) {
      return;
    }
    WorkerStreamTab.debugTailTimerCreationCount++;
    _tailTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      if (!mounted || !widget.isVisible || _paused) return;
      context.read<TicketDetailBloc>().add(
        TicketRunStreamRequested(assignmentId),
      );
    });
  }

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ensureSelectionAndFetch();
    });
  }

  @override
  void didUpdateWidget(covariant WorkerStreamTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    final becameVisible = !oldWidget.isVisible && widget.isVisible;
    if (oldWidget.ticket.id != widget.ticket.id) {
      _selectedAssignmentId = null;
      _expandedSeqs.clear();
      _lastEventCount = 0;
      if (!widget.isVisible) {
        _syncTailTimer(null);
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureSelectionAndFetch();
      });
      return;
    }
    if (oldWidget.initialAssignmentId != widget.initialAssignmentId &&
        widget.initialAssignmentId != null) {
      _selectedAssignmentId = widget.initialAssignmentId;
      _expandedSeqs.clear();
      if (!widget.isVisible) {
        _syncTailTimer(null);
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureSelectionAndFetch();
      });
      return;
    }
    if (!widget.isVisible) {
      _syncTailTimer(null);
      return;
    }
    final activeId = _selectedAssignmentId;
    if (activeId == null) {
      final options = _availableAssignments(widget.detail);
      if (options.isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _ensureSelectionAndFetch();
        });
      }
      return;
    }
    _syncTailTimer(activeId);
    final isRestricted = widget.detail.runStreams[activeId]?.restricted == true;
    if (becameVisible && !_paused && !isRestricted) {
      final catchUpId = activeId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !widget.isVisible || _paused) return;
        if (_selectedAssignmentId != catchUpId) return;
        if (widget.detail.runStreams[catchUpId]?.restricted == true) return;
        context.read<TicketDetailBloc>().add(
          TicketRunStreamRequested(catchUpId),
        );
      });
    }
    final nextCount = widget.detail.runStreams[activeId]?.events.length ?? 0;
    if (nextCount > _lastEventCount) {
      _lastEventCount = nextCount;
      if (_autoFollow) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollController.hasClients) return;
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        });
      }
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    final nearBottom = pos.maxScrollExtent - pos.pixels <= 40;
    if (nearBottom != _autoFollow && mounted) {
      setState(() => _autoFollow = nearBottom);
    }
  }

  @override
  void dispose() {
    _tailTimer?.cancel();
    _tailTimer = null;
    _tailTimerKey = null;
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  TextStyle _monoStyle(BuildContext context, {Color? color, double scale = 1}) {
    final tokens = context.visualTokens;
    return buildMonoTextStyle(
      fontFamilyOverride: widget.monoFontFamily,
      fontSize: (widget.monoFontSize - 1.5).clamp(10.0, 20.0) * scale,
      height: 1.45,
      color: color ?? tokens.textPrimary,
    );
  }

  bool _matchesFilter(RunStreamLine line) {
    return switch (_filter) {
      'tool' =>
        line.kind == 'tool_use' ||
            line.kind == 'tool_result' ||
            line.kind == 'error',
      'text' => line.kind == 'assistant' || line.kind == 'result',
      'thinking' => line.kind == 'thinking',
      _ => true,
    };
  }

  ({Color fg, Color bg}) _kindColors(String kind, AppVisualTokens tokens) {
    return switch (kind) {
      'error' => (fg: tokens.dangerText, bg: tokens.dangerSurface),
      'tool_use' ||
      'tool_result' => (fg: tokens.statusInfo, bg: tokens.statusInfoSurface),
      'thinking' => (
        fg: tokens.streamThinking,
        bg: tokens.streamThinkingSurface,
      ),
      'assistant' ||
      'result' => (fg: tokens.statusSuccess, bg: tokens.statusSuccessSurface),
      _ => (fg: tokens.textTertiary, bg: tokens.streamNeutralSurface),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final options = _availableAssignments(widget.detail);
    if (options.isEmpty) {
      return Center(
        key: const Key('shell.execution.stream.empty'),
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            executorStreamEmptyHint,
            textAlign: TextAlign.center,
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
              height: 1.5,
            ),
          ),
        ),
      );
    }

    final activeId = _selectedAssignmentId ?? options.first.id;
    final streamState = widget.detail.runStreams[activeId];
    final isRunning =
        streamState?.running == true ||
        options.any((o) => o.id == activeId && o.running);

    return Column(
      key: const Key('shell.execution.streamTab'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
          decoration: BoxDecoration(
            color: tokens.panel,
            border: Border(bottom: BorderSide(color: tokens.hairline)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        children: [
                          for (final opt in options)
                            Padding(
                              padding: const EdgeInsets.only(right: 4),
                              child: _StreamChip(
                                chipKey: Key(
                                  'shell.execution.stream.assignment.${opt.id}',
                                ),
                                label: opt.label,
                                active: opt.id == activeId,
                                live: opt.running,
                                onTap: () {
                                  if (_selectedAssignmentId == opt.id) return;
                                  setState(() {
                                    _selectedAssignmentId = opt.id;
                                    _expandedSeqs.clear();
                                    _lastEventCount = 0;
                                  });
                                  context.read<TicketDetailBloc>().add(
                                    TicketRunStreamRequested(opt.id),
                                  );
                                  _syncTailTimer(opt.id);
                                },
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  if (isRunning)
                    AppIconButton(
                      key: const Key('shell.execution.stream.pauseToggle'),
                      semanticLabel: _paused ? '恢复实时追踪' : '暂停实时追踪',
                      variant: SaButtonVariant.ghost,
                      size: SaButtonSize.xs,
                      onPress: () {
                        setState(() => _paused = !_paused);
                        _syncTailTimer(activeId);
                      },
                      child: Icon(
                        _paused ? LucideIcons.play : LucideIcons.pause,
                        size: 13,
                      ),
                    ),
                  AppIconButton(
                    key: const Key('shell.execution.stream.rawToggle'),
                    semanticLabel: _rawJson ? '切换为格式化事件' : '切换为原始 JSON',
                    variant: _rawJson
                        ? SaButtonVariant.secondary
                        : SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: () => setState(() => _rawJson = !_rawJson),
                    child: const Icon(LucideIcons.braces, size: 13),
                  ),
                  AppIconButton(
                    key: const Key('shell.execution.stream.refresh'),
                    semanticLabel: '刷新原始输出',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: streamState?.loading == true
                        ? null
                        : () => context.read<TicketDetailBloc>().add(
                            TicketRunStreamRequested(activeId),
                          ),
                    child: const Icon(LucideIcons.refreshCw, size: 13),
                  ),
                  AppIconButton(
                    key: const Key('shell.execution.stream.copy'),
                    semanticLabel: '复制当前输出',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: () {
                      final text = _filter == 'stderr'
                          ? (streamState?.stderr ?? '')
                          : (streamState?.events ?? const <RunStreamLine>[])
                                .where(_matchesFilter)
                                .map((e) => _rawJson ? e.raw : e.summary)
                                .join('\n');
                      if (text.isEmpty) return;
                      Clipboard.setData(ClipboardData(text: text));
                      ActionToastScope.maybeOf(context)?.showInfo('已复制输出');
                    },
                    child: const Icon(LucideIcons.copy, size: 13),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final f in const [
                      ('all', '全部'),
                      ('tool', '工具'),
                      ('text', '文本'),
                      ('thinking', '思考'),
                      ('stderr', 'stderr'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: _StreamChip(
                          chipKey: Key('shell.execution.stream.filter.${f.$1}'),
                          label: f.$2,
                          active: _filter == f.$1,
                          onTap: () => setState(() => _filter = f.$1),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (streamState?.restricted == true)
          Expanded(
            child: Center(
              key: const Key('shell.execution.stream.restricted'),
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      LucideIcons.shieldAlert,
                      size: 24,
                      color: tokens.dangerText,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '该任务属于 secret 数据级别，已关闭原始输出流查看。',
                      textAlign: TextAlign.center,
                      style: theme.typography.body.xs.copyWith(
                        color: tokens.textSecondary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          )
        else if (streamState?.error != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: AsyncErrorCard(
              key: const Key('shell.execution.stream.errorCard'),
              title: '加载原始输出流失败',
              message: streamState!.error!,
              retryButtonKey: const Key('shell.execution.stream.retry'),
              onRetry: () => context.read<TicketDetailBloc>().add(
                TicketRunStreamRequested(activeId),
              ),
            ),
          )
        else if (_filter == 'stderr')
          Expanded(
            child: (streamState?.stderr.isEmpty ?? true)
                ? Center(
                    child: streamState?.loading == true
                        ? AsyncLoadingIndicator(
                            label: '正在加载 stderr…',
                            size: SaSpinnerSize.sm,
                            showLabel: true,
                            labelStyle: theme.typography.body.xs.copyWith(
                              color: theme.colors.mutedForeground,
                            ),
                          )
                        : Text(
                            '暂无 stderr 输出',
                            style: theme.typography.body.xs.copyWith(
                              color: theme.colors.mutedForeground,
                            ),
                          ),
                  )
                : SingleChildScrollView(
                    key: const Key('shell.execution.stream.stderrView'),
                    padding: const EdgeInsets.all(10),
                    child: SelectableText(
                      streamState!.stderr,
                      style: _monoStyle(context, color: tokens.dangerText),
                    ),
                  ),
          )
        else
          Expanded(
            child: Builder(
              builder: (context) {
                final filtered =
                    (streamState?.events ?? const <RunStreamLine>[])
                        .where(_matchesFilter)
                        .toList();
                if (filtered.isEmpty) {
                  return Center(
                    child: streamState?.loading == true
                        ? AsyncLoadingIndicator(
                            label: '正在加载原始输出流…',
                            size: SaSpinnerSize.sm,
                            showLabel: true,
                            labelStyle: theme.typography.body.xs.copyWith(
                              color: theme.colors.mutedForeground,
                            ),
                          )
                        : Text(
                            isRunning ? executorStreamWaitingHint : '暂无可显示的流事件',
                            style: theme.typography.body.xs.copyWith(
                              color: theme.colors.mutedForeground,
                            ),
                          ),
                  );
                }
                return Stack(
                  children: [
                    ListView.builder(
                      key: const Key('shell.execution.stream.list'),
                      controller: _scrollController,
                      padding: const EdgeInsets.all(8),
                      itemCount: filtered.length,
                      itemBuilder: (ctx, idx) {
                        final line = filtered[idx];
                        final expanded = _expandedSeqs.contains(line.seq);
                        final kindColors = _kindColors(line.kind, tokens);
                        final hasDetail =
                            !_rawJson &&
                            line.detail != null &&
                            line.detail!.trim().isNotEmpty;
                        return Container(
                          margin: const EdgeInsets.only(bottom: 4),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 5,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.card,
                            borderRadius: BorderRadius.circular(
                              AppVisualTokens.radiusXs,
                            ),
                            border: Border.all(color: tokens.borderSubtle),
                          ),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: kindColors.bg,
                                      borderRadius: BorderRadius.circular(
                                        AppVisualTokens.radius2xs,
                                      ),
                                    ),
                                    child: Text(
                                      line.kind,
                                      style: buildMonoTextStyle(
                                        fontFamilyOverride:
                                            widget.monoFontFamily,
                                        fontSize: 10,
                                        fontWeight: FontWeight.w600,
                                        color: kindColors.fg,
                                      ),
                                    ),
                                  ),
                                  if (line.at != null && line.at! > 0) ...[
                                    const SizedBox(width: 6),
                                    Text(
                                      formatTimestampShort(line.at!),
                                      style: buildMonoTextStyle(
                                        fontFamilyOverride:
                                            widget.monoFontFamily,
                                        fontSize: 10,
                                        color: tokens.textTertiary,
                                      ),
                                    ),
                                  ],
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: SelectableText(
                                      _rawJson ? line.raw : line.summary,
                                      style: _monoStyle(context),
                                    ),
                                  ),
                                  if (hasDetail)
                                    FocusableInteractiveControl(
                                      borderRadius: BorderRadius.circular(
                                        AppVisualTokens.radiusXs,
                                      ),
                                      expanded: expanded,
                                      semanticLabel: expanded ? '收起详情' : '展开详情',
                                      onTap: () => setState(() {
                                        if (!_expandedSeqs.add(line.seq)) {
                                          _expandedSeqs.remove(line.seq);
                                        }
                                      }),
                                      child: Padding(
                                        padding: const EdgeInsets.only(
                                          left: 4,
                                          top: 1,
                                        ),
                                        child: AnimatedDisclosureChevron(
                                          key: ValueKey(
                                            'stream-chevron-${line.seq}',
                                          ),
                                          expanded: expanded,
                                          size: 13,
                                          color: tokens.textTertiary,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              if (hasDetail)
                                AnimatedDisclosure(
                                  key: ValueKey('stream-detail-${line.seq}'),
                                  expanded: expanded,
                                  builder: (_) => Padding(
                                    padding: const EdgeInsets.only(top: 5),
                                    child: Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(7),
                                      decoration: BoxDecoration(
                                        color: tokens.softCard,
                                        borderRadius: BorderRadius.circular(
                                          AppVisualTokens.radius2xs,
                                        ),
                                      ),
                                      child: SelectableText(
                                        line.detail!,
                                        style: _monoStyle(
                                          context,
                                          color: tokens.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        );
                      },
                    ),
                    if (!_autoFollow)
                      Positioned(
                        right: 12,
                        bottom: 12,
                        child: SaButton.custom(
                          key: const Key('shell.execution.stream.followBottom'),
                          variant: SaButtonVariant.secondary,
                          size: SaButtonSize.xs,
                          mainAxisSize: MainAxisSize.min,
                          onPressed: () {
                            setState(() => _autoFollow = true);
                            if (_scrollController.hasClients) {
                              _scrollController.jumpTo(
                                _scrollController.position.maxScrollExtent,
                              );
                            }
                          },
                          child: const Text('↓ 跟随最新'),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
      ],
    );
  }
}

class _StreamChip extends StatelessWidget {
  final Key chipKey;
  final String label;
  final bool active;
  final bool live;
  final VoidCallback onTap;

  const _StreamChip({
    required this.chipKey,
    required this.label,
    required this.active,
    this.live = false,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return CompactInteractiveChip(
      key: chipKey,
      onTap: onTap,
      selected: active,
      semanticLabel: label,
      borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
      builder: (context, hovered, _) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: active || hovered ? tokens.active : tokens.hover,
          borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
          border: Border.all(
            color: active ? tokens.borderFocus : tokens.hairline,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (live) ...[
              const StatusIcon(
                tone: StatusTone.live,
                live: true,
                size: 10,
                slotSize: 10,
              ),
              const SizedBox(width: 4),
            ],
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                color: active ? tokens.textPrimary : tokens.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
