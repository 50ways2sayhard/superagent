import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/widgets/animated_disclosure.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/motion_preferences.dart';
import '../../../core/widgets/status_indicators.dart';

/// Formats an activity duration in milliseconds concisely for compact chips.
String? formatActivityDuration(int? ms) {
  if (ms == null || ms < 100) return null;
  if (ms < 1000) return '${ms}ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
  final mins = ms ~/ 60000;
  final secs = ((ms % 60000) / 1000).round();
  return '${mins}m ${secs}s';
}

/// Maps an agent tool name to its semantic Lucide icon and short Chinese verb.
({IconData icon, String verb}) activityToolVisual(String toolName) {
  final n = toolName.trim().toLowerCase();
  if (n == 'read' || n == 'file_read' || n == 'view' || n == 'cat') {
    return (icon: FLucideIcons.fileText, verb: '读取');
  }
  if (n == 'edit' ||
      n == 'write' ||
      n == 'multiedit' ||
      n == 'notebookedit' ||
      n == 'file_change' ||
      n == 'patch') {
    return (icon: FLucideIcons.pencil, verb: '修改');
  }
  if (n == 'bash' || n == 'shell' || n == 'exec' || n == 'command_execution') {
    return (icon: FLucideIcons.terminal, verb: '执行');
  }
  if (n == 'grep' ||
      n == 'glob' ||
      n == 'search' ||
      n == 'web_search' ||
      n == 'websearch' ||
      n == 'webfetch') {
    return (icon: FLucideIcons.search, verb: '搜索');
  }
  if (n == 'agent' || n == 'task' || n == 'subagent') {
    return (icon: FLucideIcons.bot, verb: '委派');
  }
  return (icon: FLucideIcons.wrench, verb: '调用');
}

/// Formats one [TicketActivity] into a single concise line for cards & lists.
/// `thinking` activities never expose raw reasoning text.
String formatActivityPreviewLine(
  TicketActivity act, {
  required bool ticketWorking,
}) {
  if (act.isThinking) {
    final active = ticketWorking && (act.meta?.status == null || act.isRunning);
    return active ? '正在思考…' : '思考';
  }
  if (act.isTodo) {
    final target = act.meta?.target?.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (target != null && target.isNotEmpty) return '进度 $target';
    return act.text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }
  if (act.isTool) {
    final target = act.meta?.target?.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (target != null && target.isNotEmpty) {
      final vis = activityToolVisual(act.toolName);
      if (act.meta!.isError) {
        return '${act.toolName} 失败 · $target';
      }
      if (act.meta!.isRunning && ticketWorking) {
        return '正在${vis.verb} $target';
      }
      final dur = formatActivityDuration(act.meta!.durationMs);
      if (dur != null && (act.meta!.durationMs ?? 0) >= 1000) {
        return '${vis.verb} $target · $dur';
      }
      return '${vis.verb} $target';
    }
    final fallback = act.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return fallback.isEmpty ? '调用工具' : '调用工具 $fallback';
  }
  return act.text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// A run of consecutive live steps folded into one block. While the ticket
/// is working the steps stream open and shimmer; once the run settles the
/// block collapses to a summary row — tap it to revisit the steps.
class ActivityGroup extends StatefulWidget {
  final List<TicketActivity> activities;
  final bool live;

  const ActivityGroup({
    super.key,
    required this.activities,
    required this.live,
  });

  @override
  State<ActivityGroup> createState() => _ActivityGroupState();
}

class _ActivityGroupState extends State<ActivityGroup> {
  // Show the newest 5 steps while live so long-running workers expose clear
  // progress without flooding the conversation viewport.
  static const int _liveTailCount = 5;
  bool? _expanded;
  bool _showAllLive = false;

  @override
  void didUpdateWidget(covariant ActivityGroup oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.live && !widget.live) {
      _expanded ??= false;
      _showAllLive = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final expanded = _expanded ?? widget.live;
    final activities = widget.activities;
    final hasTailToggle = widget.live && activities.length > _liveTailCount;
    final hiddenCount = hasTailToggle ? activities.length - _liveTailCount : 0;
    final olderActivities = hasTailToggle
        ? activities.sublist(0, hiddenCount)
        : const <TicketActivity>[];
    final trailingActivities = hasTailToggle
        ? activities.sublist(hiddenCount)
        : activities;
    final spanMs = activities.length > 1
        ? (activities.last.at - activities.first.at)
        : 0;
    final durationTag = spanMs >= 1000
        ? (spanMs >= 60000
              ? '${(spanMs / 60000).floor()}m ${((spanMs % 60000) / 1000).round()}s'
              : '${(spanMs / 1000).round()}s')
        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
          child: FocusableInteractiveControl(
            key: Key('shell.activityGroup.${activities.first.id}'),
            onTap: () => setState(() => _expanded = !expanded),
            expanded: expanded,
            semanticLabel: widget.live
                ? '${activities.length} 个实时过程步骤'
                : '${activities.length} 个过程步骤',
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: expanded
                    ? Colors.transparent
                    : context.visualTokens.hover,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: context.visualTokens.borderSubtle.withValues(
                    alpha: expanded ? 0.0 : 1.0,
                  ),
                ),
              ),
              child: Row(
                children: [
                  AnimatedDisclosureChevron(
                    expanded: expanded,
                    size: 12,
                    color: theme.colors.mutedForeground,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      widget.live
                          ? '${activities.length} 个实时过程步骤'
                          : '${activities.length} 个过程步骤',
                      style: theme.typography.body.xs.copyWith(
                        color: theme.colors.mutedForeground,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (durationTag != null)
                    Text(
                      durationTag,
                      style: theme.typography.body.xs.copyWith(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        color: theme.colors.mutedForeground,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        AnimatedDisclosure(
          expanded: expanded,
          builder: (context) => Container(
            margin: const EdgeInsets.only(left: 17, top: 2, bottom: 4),
            padding: const EdgeInsets.only(left: 8),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: context.visualTokens.borderSubtle,
                  width: 1.5,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasTailToggle) ...[
                  FocusableInteractiveControl(
                    key: Key(
                      'shell.activityGroup.tailToggle.${activities.first.id}',
                    ),
                    onTap: () => setState(() => _showAllLive = !_showAllLive),
                    expanded: _showAllLive,
                    semanticLabel: _showAllLive
                        ? '收起早期步骤（共 ${activities.length} 步）'
                        : '已隐藏前 $hiddenCount 步 · 展开全部（共 ${activities.length} 步）',
                    borderRadius: BorderRadius.circular(
                      AppVisualTokens.radiusXs,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        _showAllLive
                            ? '收起早期步骤（共 ${activities.length} 步）'
                            : '已隐藏前 $hiddenCount 步 · 展开全部（共 ${activities.length} 步）',
                        style: theme.typography.body.xs.copyWith(
                          color: theme.colors.mutedForeground,
                        ),
                      ),
                    ),
                  ),
                  AnimatedDisclosure(
                    expanded: _showAllLive,
                    builder: (_) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final a in olderActivities)
                          _ActivityTile(activity: a, live: false),
                      ],
                    ),
                  ),
                ],
                for (final (idx, a) in trailingActivities.indexed)
                  _ActivityTile(
                    activity: a,
                    live: widget.live && idx == trailingActivities.length - 1,
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// One live step of a running assignment — a tool call or an interim agent
/// message — shown muted so it reads as progress, not as a reply. While
/// [live] a shimmer sweeps across it like T3's in-flight step rows.
class _ActivityTile extends StatefulWidget {
  final TicketActivity activity;
  final bool live;

  const _ActivityTile({required this.activity, this.live = false});

  @override
  State<_ActivityTile> createState() => _ActivityTileState();
}

class _ActivityTileState extends State<_ActivityTile> {
  bool _expanded = false;
  bool _showError = false;

  // Golden-ratio spread over the step id: rows built in the same frame get
  // staggered shimmer phases instead of sweeping in lockstep.
  double get _phase => (widget.activity.id * 0.618034) % 1.0;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isDark = theme.colors.brightness == Brightness.dark;
    final activity = widget.activity;
    final live = widget.live;
    final muted = theme.typography.body.xs.copyWith(
      color: theme.colors.mutedForeground,
    );
    final errorColor = statusToneColors(StatusTone.attention, tokens).color;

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
            FLucideIcons.sparkles,
            size: 12,
            color: theme.colors.mutedForeground,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              stillThinking ? '正在思考…' : '思考',
              style: muted.copyWith(fontStyle: FontStyle.italic),
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (dur != null) ...[
            const SizedBox(width: 6),
            Text(
              dur,
              style: muted.copyWith(
                fontFamily: 'monospace',
                fontSize: 10.5,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ],
      );
      return Padding(
        key: Key('shell.activity.${activity.id}'),
        padding: const EdgeInsets.fromLTRB(4, 2, 12, 2),
        child: stillThinking ? Shimmer(phase: _phase, child: row) : row,
      );
    }

    if (activity.isTool) {
      final visual = activityToolVisual(activity.toolName);
      final meta = activity.meta;
      final target = meta?.target?.trim();
      final hasTarget = target != null && target.isNotEmpty;
      final isRunning = meta?.isRunning == true;
      final isOk = meta?.isOk == true;
      final isError = meta?.isError == true;
      final dur = formatActivityDuration(meta?.durationMs);
      final errDetail = meta?.detail?.trim();
      final hasErrDetail = isError && errDetail != null && errDetail.isNotEmpty;
      final displayText = hasTarget
          ? '${activity.toolName} $target'
          : '调用工具 ${activity.text}';
      final shimmerRow =
          live && (meta == null || meta.status == null || isRunning);

      return Padding(
        key: Key('shell.activity.${activity.id}'),
        padding: const EdgeInsets.fromLTRB(4, 2, 12, 2),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final trailingReserve = (isRunning && live)
                ? 64.0
                : (isOk || isError || dur != null ? 58.0 : 0.0);
            final textMaxWidth = constraints.maxWidth.isFinite
                ? (constraints.maxWidth - 18 - trailingReserve).clamp(
                    0.0,
                    double.infinity,
                  )
                : double.infinity;
            final overflows = _toolTextExceedsSingleLine(
              context,
              text: displayText,
              style: muted,
              maxWidth: textMaxWidth,
            );
            final row = Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Icon(
                    visual.icon,
                    size: 12,
                    color: isError ? errorColor : theme.colors.mutedForeground,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (!hasTarget)
                        _expanded
                            ? SelectableText(displayText, style: muted)
                            : Text(
                                displayText,
                                style: muted,
                                overflow: TextOverflow.ellipsis,
                              )
                      else if (_expanded)
                        SelectableText.rich(
                          TextSpan(
                            style: muted,
                            children: [
                              TextSpan(
                                text: activity.toolName,
                                style: muted.copyWith(
                                  fontWeight: FontWeight.w500,
                                  color: tokens.textSecondary,
                                ),
                              ),
                              const TextSpan(text: '  '),
                              TextSpan(
                                text: target,
                                style: muted.copyWith(
                                  fontFamily: 'monospace',
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        )
                      else
                        Text.rich(
                          TextSpan(
                            style: muted,
                            children: [
                              TextSpan(
                                text: activity.toolName,
                                style: muted.copyWith(
                                  fontWeight: FontWeight.w500,
                                  color: tokens.textSecondary,
                                ),
                              ),
                              const TextSpan(text: '  '),
                              TextSpan(
                                text: target,
                                style: muted.copyWith(
                                  fontFamily: 'monospace',
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      if (_expanded || overflows || hasErrDetail)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Wrap(
                            spacing: 10,
                            children: [
                              if (_expanded || overflows)
                                FocusableInteractiveControl(
                                  onTap: () =>
                                      setState(() => _expanded = !_expanded),
                                  expanded: _expanded,
                                  semanticLabel: _expanded ? '收起' : '展开详情',
                                  borderRadius: BorderRadius.circular(
                                    AppVisualTokens.radiusXs,
                                  ),
                                  child: Text(
                                    _expanded ? '收起' : '展开详情',
                                    style: muted.copyWith(
                                      color: theme.colors.primary,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                              if (hasErrDetail)
                                FocusableInteractiveControl(
                                  key: Key(
                                    'shell.activity.errorToggle.${activity.id}',
                                  ),
                                  onTap: () =>
                                      setState(() => _showError = !_showError),
                                  expanded: _showError,
                                  semanticLabel: _showError ? '收起报错' : '查看报错',
                                  borderRadius: BorderRadius.circular(
                                    AppVisualTokens.radiusXs,
                                  ),
                                  child: Text(
                                    _showError ? '收起报错' : '查看报错',
                                    style: muted.copyWith(
                                      color: errorColor,
                                      fontSize: 11,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      if (hasErrDetail)
                        AnimatedDisclosure(
                          expanded: _showError,
                          builder: (_) => Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: errorColor.withValues(
                                  alpha: isDark ? 0.14 : 0.08,
                                ),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: errorColor.withValues(alpha: 0.35),
                                ),
                              ),
                              child: SelectableText(
                                errDetail,
                                style: muted.copyWith(
                                  fontFamily: 'monospace',
                                  fontSize: 11,
                                  color: errorColor,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                if (isRunning && live) ...[
                  const SizedBox(width: 6),
                  const StatusBadge(
                    tone: StatusTone.live,
                    label: '执行中',
                    live: true,
                    compact: true,
                  ),
                ] else if (isError || isOk || dur != null) ...[
                  const SizedBox(width: 6),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isError)
                        Icon(
                          FLucideIcons.circleAlert,
                          size: 11,
                          color: errorColor,
                        )
                      else if (isOk)
                        Icon(
                          FLucideIcons.check,
                          size: 11,
                          color: theme.colors.mutedForeground,
                        ),
                      if (dur != null) ...[
                        if (isError || isOk) const SizedBox(width: 3),
                        Text(
                          dur,
                          style: muted.copyWith(
                            fontFamily: 'monospace',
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
                ],
              ],
            );
            return shimmerRow ? Shimmer(phase: _phase, child: row) : row;
          },
        ),
      );
    }
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(
            FLucideIcons.bot,
            size: 12,
            color: theme.colors.mutedForeground,
          ),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: SelectableText(
            activity.text,
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
            ),
          ),
        ),
      ],
    );
    return Padding(
      key: Key('shell.activity.${activity.id}'),
      padding: const EdgeInsets.fromLTRB(4, 3, 12, 3),
      child: live ? Shimmer(phase: _phase, child: row) : row,
    );
  }
}

/// Sweep duration derived from a width in logical pixels: how long the band
/// takes to cross the full travel distance at a constant speed. Width, not
/// text length, is what determines how far the band actually travels — the
/// shimmered row spans its container regardless of how long the text is —
/// so a constant band speed in [pixelsPerSecond] is what keeps the
/// perceived pace stable and calm across rows.
Duration shimmerDurationForWidth(
  double width, {
  double pixelsPerSecond = 340,
  double sweepRange = 1.1,
  Duration fallback = const Duration(milliseconds: 3500),
}) {
  if (!width.isFinite || width <= 0) return fallback;
  final travel = width * sweepRange * 2;
  final millis = (travel / pixelsPerSecond * 1000).round().clamp(2000, 6000);
  return Duration(milliseconds: millis);
}

/// A soft highlight sweeping left-to-right across [child]: the "live" look
/// for run steps and the working indicator while a ticket is in a
/// `working*` phase. [phase] offsets the sweep's start so rows that appear
/// in the same frame sweep at different positions.
///
/// The sweep pace is width-aware by default: the widget measures its own
/// constraints and derives the duration from [shimmerDurationForWidth], so
/// callers only need `Shimmer(child: ...)`. Pass [duration] to override
/// the pace for special cases.
class Shimmer extends StatefulWidget {
  final Widget child;
  final double phase;

  /// Gradient colors of the sweeping band — dim, bright, dim. Defaults are
  /// resolved from the theme: muted foreground, foreground, muted foreground.
  final List<Color>? colors;

  /// Gradient stops for [colors]; defaults to the original [0.35, 0.5, 0.65].
  final List<double> stops;

  /// How far the band travels, in multiples of the child's width: it starts
  /// [sweepRange] widths off the left edge and ends the same distance off
  /// the right edge. Default 1.1 reproduces the original `(t * 2.2 - 1.1)`.
  final double sweepRange;

  /// Explicit sweep duration override; when null the widget derives the
  /// duration from its measured width (see [shimmerDurationForWidth]).
  final Duration? duration;

  const Shimmer({
    super.key,
    required this.child,
    this.phase = 0,
    this.colors,
    this.stops = const [0.35, 0.5, 0.65],
    this.sweepRange = 1.1,
    this.duration,
  });

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  // The controller starts on the width fallback; the LayoutBuilder in build
  // refines the duration from the measured width on the first frame.
  late final AnimationController _sweep = AnimationController(
    vsync: this,
    duration: widget.duration ?? shimmerDurationForWidth(0),
    value: widget.phase,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation(context);
  }

  @override
  void didUpdateWidget(covariant Shimmer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.duration != null && _sweep.duration != widget.duration) {
      _sweep.duration = widget.duration;
    }
    _syncAnimation(context);
  }

  /// Syncs the controller's running state and optional [duration] with the
  /// active motion preference. Mutating the controller's duration in place
  /// keeps the sweep continuous (the animation position rescales instead of
  /// restarting) while running, and stops/resets to [widget.phase] when
  /// repeating motion is disabled.
  void _syncAnimation(BuildContext context, {Duration? duration}) {
    if (duration != null && _sweep.duration != duration) {
      _sweep.duration = duration;
    }
    if (shouldRunRepeatingMotion(context)) {
      if (!_sweep.isAnimating) {
        _sweep.repeat();
      }
    } else {
      if (_sweep.isAnimating) {
        _sweep.stop();
      }
      if (_sweep.value != widget.phase) {
        _sweep.value = widget.phase;
      }
    }
  }

  @override
  void dispose() {
    _sweep.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (isReducedMotionActive(context)) {
      return widget.child;
    }
    final colors = context.theme.colors;
    return LayoutBuilder(
      builder: (context, constraints) {
        _syncAnimation(
          context,
          duration:
              widget.duration ??
              shimmerDurationForWidth(
                constraints.maxWidth,
                sweepRange: widget.sweepRange,
              ),
        );
        return AnimatedBuilder(
          animation: _sweep,
          builder: (context, child) => ShaderMask(
            blendMode: BlendMode.srcATop,
            shaderCallback: (bounds) => LinearGradient(
              colors:
                  widget.colors ??
                  [
                    colors.mutedForeground,
                    colors.foreground,
                    colors.mutedForeground,
                  ],
              stops: widget.stops,
              transform: _ShimmerSweep(_sweep.value, widget.sweepRange),
            ).createShader(bounds),
            child: child,
          ),
          child: widget.child,
        );
      },
    );
  }
}

/// Slides the shimmer band from just off the left edge to just off the right.
class _ShimmerSweep extends GradientTransform {
  final double t;

  /// How far the band travels beyond each edge, in multiples of the width.
  final double range;

  const _ShimmerSweep(this.t, [this.range = 1.1]);

  @override
  Matrix4? transform(Rect bounds, {TextDirection? textDirection}) {
    return Matrix4.translationValues(
      (t * 2 * range - range) * bounds.width,
      0,
      0,
    );
  }
}

bool _toolTextExceedsSingleLine(
  BuildContext context, {
  required String text,
  required TextStyle style,
  required double maxWidth,
}) {
  if (text.isEmpty || maxWidth <= 0) return false;
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    maxLines: 1,
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
  )..layout(maxWidth: maxWidth);
  final exceeded = painter.didExceedMaxLines;
  painter.dispose();
  return exceeded;
}
