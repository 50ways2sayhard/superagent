import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/layout_primitives.dart';
import '../../../core/widgets/live_status_region.dart';
import 'activity_widgets.dart';
import '../../../core/platform/system_fonts.dart';

/// Echoes a worker's live progress (interim text, tool calls, progress reports)
/// inside a main-session reply card. While [live] is true it streams the latest
/// steps with a shimmer on the active (most recent) step; once the run settles
/// it collapses into a compact summary toggle so the final reply stays front
/// and center.
class MainSessionProgressView extends StatefulWidget {
  static const Duration defaultLiveAnnounceInterval = Duration(seconds: 2);

  final String scopeKey;
  final List<TicketActivity> activities;
  final bool live;
  final String emptyLiveLabel;
  final bool hasFinalReply;
  final Duration liveAnnounceInterval;

  const MainSessionProgressView({
    super.key,
    required this.scopeKey,
    required this.activities,
    required this.live,
    required this.emptyLiveLabel,
    this.hasFinalReply = false,
    this.liveAnnounceInterval = defaultLiveAnnounceInterval,
  });

  @override
  State<MainSessionProgressView> createState() =>
      _MainSessionProgressViewState();
}

class _MainSessionProgressViewState extends State<MainSessionProgressView> {
  bool _expandedSettled = false;
  final Set<int> _expandedStepIds = {};

  void _toggleStep(int id) {
    setState(() {
      if (!_expandedStepIds.add(id)) {
        _expandedStepIds.remove(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final activities = widget.activities;

    if (!widget.live || (widget.hasFinalReply && activities.isNotEmpty)) {
      if (activities.isEmpty) return const SizedBox.shrink();
      final stillRunning = widget.live;
      final toolCount = activities.where((a) => a.isTool).length;
      return Column(
        key: Key('shell.routerProgress.${widget.scopeKey}'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CompactInteractiveChip(
            key: Key('shell.routerProgress.toggle.${widget.scopeKey}'),
            onTap: () => setState(() => _expandedSettled = !_expandedSettled),
            expanded: _expandedSettled,
            alignment: AlignmentDirectional.centerStart,
            semanticLabel: stillRunning
                ? '${activities.length} 个过程步骤 · 执行中'
                : (toolCount > 0
                      ? '已调用 $toolCount 个工具 · 点击查看过程'
                      : '${activities.length} 个过程步骤 · 点击查看过程'),
            borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Row(
                children: [
                  AnimatedDisclosureChevron(
                    expanded: _expandedSettled,
                    size: 12,
                    color: theme.colors.mutedForeground,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      stillRunning
                          ? '${activities.length} 个过程步骤 · 执行中'
                          : (toolCount > 0
                                ? '已调用 $toolCount 个工具 · 点击查看过程'
                                : '${activities.length} 个过程步骤 · 点击查看过程'),
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.mutedForeground,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedDisclosure(
            expanded: _expandedSettled,
            builder: (context) => Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Container(
                margin: const EdgeInsets.only(left: 5),
                padding: const EdgeInsets.only(left: 11, top: 2, bottom: 2),
                decoration: BoxDecoration(
                  border: Border(
                    left: BorderSide(
                      color: context.visualTokens.hairline,
                      width: 1.5,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final (idx, step) in activities.indexed) ...[
                      if (idx > 0) const SizedBox(height: 6),
                      _MainSessionStepRow(
                        activity: step,
                        live: stillRunning && idx == activities.length - 1,
                        expanded: _expandedStepIds.contains(step.id),
                        onToggleExpand: () => _toggleStep(step.id),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      );
    }

    // Live worker progress: Main Session stays terse while a turn streams —
    // one status line with a spinner, not a per-step narration (that rhythm
    // is reserved for Ticket Session; see
    // docs/design/tool-progress-sessions-demo.html).
    final toolCount = activities.where((a) => a.isTool).length;
    final liveLabel = toolCount > 0
        ? '正在处理 · 已调用 $toolCount 个工具'
        : widget.emptyLiveLabel;
    return Padding(
      key: Key('shell.routerProgress.${widget.scopeKey}'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        key: Key('shell.routerProgress.status.${widget.scopeKey}'),
        children: [
          SizedBox(
            width: 11,
            height: 11,
            child: CircularProgressIndicator(
              strokeWidth: 1.6,
              color: theme.colors.mutedForeground,
            ),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: LiveStatusRegion(
              label: liveLabel,
              kind: LiveStatusKind.status,
              minInterval: widget.liveAnnounceInterval,
              child: Shimmer(
                child: Text(
                  liveLabel,
                  style: theme.typography.body.xs.copyWith(
                    color: theme.colors.mutedForeground,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MainSessionStepRow extends StatelessWidget {
  final TicketActivity activity;
  final bool live;
  final bool expanded;
  final VoidCallback? onToggleExpand;

  const _MainSessionStepRow({
    required this.activity,
    required this.live,
    required this.expanded,
    this.onToggleExpand,
  });

  double get _phase => (activity.id * 0.618034) % 1.0;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final errorColor = tokens.dangerText;
    final trimmedText = activity.text.trim();
    final style = theme.typography.body.xs.copyWith(
      fontSize: 12.5,
      color: tokens.textSecondary,
      height: 1.4,
    );

    if (activity.isThinking) {
      final stillThinking =
          live && (activity.meta?.status == null || activity.isRunning);
      final dur = !stillThinking && (activity.meta?.durationMs ?? 0) >= 500
          ? formatActivityDuration(activity.meta?.durationMs)
          : null;
      final row = Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            LucideIcons.sparkles,
            size: 12,
            color: theme.colors.mutedForeground,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              stillThinking ? '正在思考…' : '思考',
              style: style.copyWith(fontStyle: FontStyle.italic),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (dur != null) ...[
            const SizedBox(width: 6),
            Text(
              dur,
              style: buildMonoTextStyle(
                base: theme.typography.body.xs,
                fontSize: 10.5,
                color: theme.colors.mutedForeground,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      );
      return KeyedSubtree(
        key: Key('shell.routerProgress.step.${activity.id}'),
        child: stillThinking ? Shimmer(phase: _phase, child: row) : row,
      );
    }

    final meta = activity.meta;
    final target = meta?.target?.trim();
    final hasTarget = activity.isTool && target != null && target.isNotEmpty;
    final displayText = activity.isTool
        ? (hasTarget ? '${activity.toolName} $target' : '调用工具 ${activity.text}')
        : trimmedText;
    final maxLines = activity.isTool ? 1 : 3;
    final isRunning = meta?.isRunning == true;
    final isOk = meta?.isOk == true;
    final isError = meta?.isError == true;
    final dur = formatActivityDuration(meta?.durationMs);
    final shimmerRow =
        live &&
        (!activity.isTool || meta == null || meta.status == null || isRunning);
    final row = activity.isTool
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  activityToolVisual(activity.toolName).icon,
                  size: 12,
                  color: isError ? errorColor : theme.colors.mutedForeground,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _AnchoredAnimatedSize(
                  expanded: expanded,
                  child: Text(
                    displayText,
                    style: style,
                    maxLines: expanded ? null : 1,
                    overflow: expanded
                        ? TextOverflow.visible
                        : TextOverflow.ellipsis,
                  ),
                ),
              ),
              if (isError || isOk || dur != null) ...[
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isError)
                        Icon(
                          LucideIcons.circleAlert,
                          size: 11,
                          color: errorColor,
                        )
                      else if (isOk)
                        Icon(
                          LucideIcons.check,
                          size: 11,
                          color: theme.colors.mutedForeground,
                        ),
                      if (dur != null) ...[
                        if (isError || isOk) const SizedBox(width: 3),
                        Text(
                          dur,
                          style: buildMonoTextStyle(
                            base: theme.typography.body.xs,
                            fontSize: 10.5,
                            color: isError
                                ? errorColor
                                : theme.colors.mutedForeground,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  LucideIcons.bot,
                  size: 12,
                  color: theme.colors.mutedForeground,
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _AnchoredAnimatedSize(
                  expanded: expanded,
                  child: Text(
                    trimmedText,
                    style: style,
                    maxLines: expanded ? null : 3,
                    overflow: expanded
                        ? TextOverflow.visible
                        : TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
          );
    return KeyedSubtree(
      key: Key('shell.routerProgress.step.${activity.id}'),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final textMaxWidth = constraints.maxWidth.isFinite
              ? (constraints.maxWidth - 18).clamp(0.0, double.infinity)
              : double.infinity;
          final overflows = _textExceedsMaxLines(
            context,
            text: displayText,
            style: style,
            maxLines: maxLines,
            maxWidth: textMaxWidth,
          );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              shimmerRow ? Shimmer(phase: _phase, child: row) : row,
              if ((expanded || overflows) && onToggleExpand != null)
                Padding(
                  padding: const EdgeInsets.only(left: 18, top: 2),
                  child: FocusableInteractiveControl(
                    key: Key('shell.routerProgress.stepToggle.${activity.id}'),
                    onTap: onToggleExpand,
                    expanded: expanded,
                    semanticLabel: expanded ? '收起完整内容' : '展开完整步骤',
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    child: Text(
                      expanded ? '收起完整内容' : '展开完整步骤…',
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.primary,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

bool _textExceedsMaxLines(
  BuildContext context, {
  required String text,
  required TextStyle style,
  required int maxLines,
  required double maxWidth,
}) {
  if (text.isEmpty || maxWidth <= 0) return false;
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    maxLines: maxLines,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout(maxWidth: maxWidth);
  final exceeded = painter.didExceedMaxLines;
  painter.dispose();
  return exceeded;
}

class _AnchoredAnimatedSize extends StatefulWidget {
  final bool expanded;
  final Widget child;

  const _AnchoredAnimatedSize({required this.expanded, required this.child});

  @override
  State<_AnchoredAnimatedSize> createState() => _AnchoredAnimatedSizeState();
}

class _AnchoredAnimatedSizeState extends State<_AnchoredAnimatedSize> {
  ReverseScrollAnchorController? _anchorController;
  int? _anchorToken;

  @override
  void didUpdateWidget(covariant _AnchoredAnimatedSize oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded != widget.expanded) {
      final anchor = ReverseScrollAnchorScope.maybeOf(context);
      _anchorController = anchor;
      final token = anchor?.pinTop(context, expanding: widget.expanded);
      _anchorToken = token;
      final reduceMotion =
          MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      if (reduceMotion && token != null) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => anchor?.unpin(token),
        );
      }
    }
  }

  @override
  void dispose() {
    _anchorController?.unpin(_anchorToken);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return AnimatedSize(
      duration: reduceMotion
          ? Duration.zero
          : AnimatedDisclosure.defaultDuration,
      curve: AnimatedDisclosure.defaultCurve,
      alignment: AlignmentDirectional.topStart,
      onEnd: () => _anchorController?.unpin(_anchorToken),
      child: widget.child,
    );
  }
}
