import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/widgets/motion_preferences.dart';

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
    return (icon: LucideIcons.fileText, verb: '读取');
  }
  if (n == 'edit' ||
      n == 'write' ||
      n == 'multiedit' ||
      n == 'notebookedit' ||
      n == 'file_change' ||
      n == 'patch') {
    return (icon: LucideIcons.pencil, verb: '修改');
  }
  if (n == 'bash' || n == 'shell' || n == 'exec' || n == 'command_execution') {
    return (icon: LucideIcons.terminal, verb: '执行');
  }
  if (n == 'grep' ||
      n == 'glob' ||
      n == 'search' ||
      n == 'web_search' ||
      n == 'websearch' ||
      n == 'webfetch') {
    return (icon: LucideIcons.search, verb: '搜索');
  }
  if (n == 'agent' || n == 'task' || n == 'subagent') {
    return (icon: LucideIcons.bot, verb: '委派');
  }
  return (icon: LucideIcons.wrench, verb: '调用');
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
