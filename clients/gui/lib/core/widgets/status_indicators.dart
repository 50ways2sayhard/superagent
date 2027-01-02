import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import '../theme/app_visual_tokens.dart';
import '../models/hub_models.dart';
import 'motion_preferences.dart';

// ---------------------------------------------------------------------------
// Layer 1 — Domain-agnostic status UI primitives
// ---------------------------------------------------------------------------

/// Shared visual urgency tones usable by plans, tickets, worker activities,
/// and sidebar/system attention cues.
enum StatusTone { live, attention, warning, success, muted }

/// Semantic indicator and label colors resolved from [AppVisualTokens] for a
/// [StatusTone].
typedef StatusToneColors = ({Color color, Color text});

/// Resolves [tone] onto Light or Dark [AppVisualTokens] colors.
StatusToneColors statusToneColors(StatusTone tone, AppVisualTokens tokens) {
  return switch (tone) {
    StatusTone.live => (color: tokens.statusLive, text: tokens.statusLive),
    StatusTone.attention => (
      color: tokens.statusAttention,
      text: tokens.dangerText,
    ),
    StatusTone.warning => (
      color: tokens.statusWarning,
      text: tokens.statusWarning,
    ),
    StatusTone.success => (
      color: tokens.statusSuccess,
      text: tokens.statusSuccess,
    ),
    StatusTone.muted => (color: tokens.textTertiary, text: tokens.textTertiary),
  };
}

/// Maps [tone] onto a uniform circular Lucide glyph family.
IconData statusToneIcon(StatusTone tone, {bool live = false}) {
  return switch (tone) {
    StatusTone.live => LucideIcons.circleDot,
    StatusTone.attention => LucideIcons.circleAlert,
    StatusTone.warning => LucideIcons.clock,
    StatusTone.success => LucideIcons.circleCheck,
    StatusTone.muted => LucideIcons.circleDashed,
  };
}

/// Domain-agnostic semantic status icon from a unified circular Lucide family.
///
/// The edge-ripple animation only plays when [live] is true and
/// [tone] == [StatusTone.live], preventing non-running states like
/// `needsAttention` or `pendingAcceptance` from pulsing while a session flag
/// remains active.
class StatusIcon extends StatelessWidget {
  final StatusTone tone;
  final bool live;
  final double size;
  final double? slotSize;
  final Key? iconKey;
  final Color? colorOverride;
  final IconData? iconOverride;

  const StatusIcon({
    super.key,
    required this.tone,
    this.live = false,
    this.size = 13.5,
    this.slotSize,
    this.iconKey,
    this.colorOverride,
    this.iconOverride,
  });

  /// Whether this icon activates the animated edge-ripple ring.
  bool get animatesRipple => live && tone == StatusTone.live;

  @override
  Widget build(BuildContext context) {
    final resolvedColor =
        colorOverride ?? statusToneColors(tone, context.visualTokens).color;
    final resolvedIcon = iconOverride ?? statusToneIcon(tone, live: live);
    final Widget iconWidget = animatesRipple
        ? _LiveRippleStatusIcon(
            icon: resolvedIcon,
            color: resolvedColor,
            size: size,
            iconKey: iconKey,
          )
        : SizedBox(
            key: iconKey,
            width: size,
            height: size,
            child: Center(
              child: Transform.translate(
                // Lucide's 1000-unit em-square places circular paths at y=0..969,
                // leaving their optical center ~0.02*size low inside tight boxes.
                offset: Offset(0, -size * 0.02),
                child: Icon(resolvedIcon, size: size, color: resolvedColor),
              ),
            ),
          );
    final fixed = slotSize;
    if (fixed == null) return iconWidget;
    return SizedBox(
      width: fixed,
      height: fixed,
      child: Center(child: iconWidget),
    );
  }
}

class _LiveRippleStatusIcon extends StatefulWidget {
  final IconData icon;
  final Color color;
  final double size;
  final Key? iconKey;

  const _LiveRippleStatusIcon({
    required this.icon,
    required this.color,
    required this.size,
    this.iconKey,
  });

  @override
  State<_LiveRippleStatusIcon> createState() => _LiveRippleStatusIconState();
}

class _LiveRippleStatusIconState extends State<_LiveRippleStatusIcon>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  bool _shouldAnimate(BuildContext context) =>
      shouldRunRepeatingMotion(context);

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAnimation(context);
  }

  @override
  void didUpdateWidget(covariant _LiveRippleStatusIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAnimation(context);
  }

  void _syncAnimation(BuildContext context) {
    final active = _shouldAnimate(context);
    if (active && !_controller.isAnimating) {
      _controller.repeat();
    } else if (!active && _controller.isAnimating) {
      _controller
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final iconChild = Transform.translate(
      offset: Offset(0, -widget.size * 0.02),
      child: Icon(widget.icon, size: widget.size, color: widget.color),
    );
    return SizedBox(
      key: widget.iconKey,
      width: widget.size,
      height: widget.size,
      child: _shouldAnimate(context)
          ? AnimatedBuilder(
              animation: _controller,
              child: Center(child: iconChild),
              builder: (context, child) {
                return CustomPaint(
                  painter: _EdgeRipplePainter(
                    color: widget.color,
                    progress: _controller.value,
                  ),
                  child: child,
                );
              },
            )
          : Center(child: iconChild),
    );
  }
}

class _EdgeRipplePainter extends CustomPainter {
  final Color color;
  final double progress;

  const _EdgeRipplePainter({required this.color, required this.progress});

  @override
  void paint(Canvas canvas, Size size) {
    final t = Curves.easeOutCubic.transform(progress);
    final fadeIn = (progress / 0.12).clamp(0.0, 1.0);
    final alpha = 0.65 * fadeIn * (1.0 - t);
    if (alpha <= 0.005) return;

    final center = Offset(size.width / 2, size.height / 2);
    // Start right on circle-dot's outer rim (~10/24 of viewBox) and radiate
    // strictly outward with zero interior fill.
    final startRadius = size.width * 0.42;
    final radius = startRadius + (size.width * 0.36) * t;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..isAntiAlias = true
      ..strokeWidth = 1.25 - 0.5 * t
      ..color = AppVisualTokens.animatedRipple(color, alpha);
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(covariant _EdgeRipplePainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.progress != progress;
}

/// Distinct geometric shapes paired with [StatusTone] so [StatusDot] conveys
/// status without relying on color alone (WCAG 2.2 SC 1.4.1 / Technique G111).
enum StatusDotShape { circle, diamond, roundedSquare, ring }

/// Maps [tone] onto a non-color geometric [StatusDotShape].
StatusDotShape statusDotShape(StatusTone tone) {
  return switch (tone) {
    StatusTone.success || StatusTone.live => StatusDotShape.circle,
    StatusTone.attention => StatusDotShape.diamond,
    StatusTone.warning => StatusDotShape.roundedSquare,
    StatusTone.muted => StatusDotShape.ring,
  };
}

/// Compact static notification/attention pip for collapsed section headers,
/// corner badges, and switcher indicators.
///
/// Renders a distinct geometric [StatusDotShape] derived from [tone] (even when
/// [colorOverride] is supplied) and exposes [semanticLabel] to assistive
/// technologies, or excludes itself from semantics when a parent control
/// announces the combined state.
class StatusDot extends StatelessWidget {
  final StatusTone tone;
  final double size;
  final double? slotSize;
  final Key? dotKey;
  final Color? colorOverride;
  final String? semanticLabel;
  final BorderSide? border;

  const StatusDot({
    super.key,
    required this.tone,
    this.size = 6.0,
    this.slotSize,
    this.dotKey,
    this.colorOverride,
    this.semanticLabel,
    this.border,
  });

  /// Geometric shape derived from [tone].
  StatusDotShape get shape => statusDotShape(tone);

  @override
  Widget build(BuildContext context) {
    final resolvedColor =
        colorOverride ?? statusToneColors(tone, context.visualTokens).color;
    final Widget dot = SizedBox(
      key: dotKey,
      width: size,
      height: size,
      child: CustomPaint(
        painter: StatusDotPainter(
          shape: shape,
          color: resolvedColor,
          border: border,
        ),
      ),
    );
    final fixed = slotSize;
    final Widget sized = fixed == null
        ? dot
        : SizedBox(
            width: fixed,
            height: fixed,
            child: Center(child: dot),
          );
    final label = semanticLabel;
    if (label != null) {
      return Semantics(label: label, child: sized);
    }
    return ExcludeSemantics(child: sized);
  }
}

/// Paints a [StatusDotShape] with an optional outer cutout [border].
class StatusDotPainter extends CustomPainter {
  final StatusDotShape shape;
  final Color color;
  final BorderSide? border;

  const StatusDotPainter({
    required this.shape,
    required this.color,
    this.border,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final minDim = size.shortestSide;
    if (minDim <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final half = minDim / 2;
    final borderSide = border;
    final hasBorder =
        borderSide != null &&
        borderSide.style != BorderStyle.none &&
        borderSide.width > 0;
    final bw = hasBorder ? borderSide.width.clamp(0.0, half) : 0.0;

    final fillPaint = Paint()
      ..color = color
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    Paint? borderFillPaint;
    if (hasBorder) {
      borderFillPaint = Paint()
        ..color = borderSide.color
        ..style = PaintingStyle.fill
        ..isAntiAlias = true;
    }

    switch (shape) {
      case StatusDotShape.circle:
        if (borderFillPaint != null) {
          canvas.drawCircle(center, half, borderFillPaint);
        }
        final innerRadius = (half - bw).clamp(0.0, half);
        if (innerRadius > 0) {
          canvas.drawCircle(center, innerRadius, fillPaint);
        }
      case StatusDotShape.diamond:
        if (borderFillPaint != null) {
          canvas.drawPath(_diamondPath(center, half), borderFillPaint);
        }
        final innerRadius = (half - bw).clamp(0.0, half);
        if (innerRadius > 0) {
          canvas.drawPath(_diamondPath(center, innerRadius), fillPaint);
        }
      case StatusDotShape.roundedSquare:
        const cornerRatio = 0.26;
        final outerRect = Rect.fromCenter(
          center: center,
          width: minDim,
          height: minDim,
        );
        final outerCorner = minDim * cornerRatio;
        final outerRadius = Radius.circular(outerCorner);
        if (borderFillPaint != null) {
          canvas.drawRRect(
            RRect.fromRectAndRadius(outerRect, outerRadius),
            borderFillPaint,
          );
        }
        final innerSide = (minDim - bw * 2).clamp(0.0, minDim);
        if (innerSide > 0) {
          final innerRect = Rect.fromCenter(
            center: center,
            width: innerSide,
            height: innerSide,
          );
          final innerCorner = innerSide * cornerRatio;
          canvas.drawRRect(
            RRect.fromRectAndRadius(innerRect, Radius.circular(innerCorner)),
            fillPaint,
          );
        }
      case StatusDotShape.ring:
        if (borderFillPaint != null) {
          canvas.drawCircle(center, half, borderFillPaint);
        }
        final availableRadius = (half - bw).clamp(0.0, half);
        if (availableRadius > 0) {
          final strokeWidth = (availableRadius * 0.52).clamp(
            1.1,
            availableRadius,
          );
          final ringRadius = (availableRadius - strokeWidth / 2).clamp(
            0.0,
            availableRadius,
          );
          final strokePaint = Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = strokeWidth
            ..isAntiAlias = true;
          canvas.drawCircle(center, ringRadius, strokePaint);
        }
    }
  }

  static Path _diamondPath(Offset center, double radius) {
    return Path()
      ..moveTo(center.dx, center.dy - radius)
      ..lineTo(center.dx + radius, center.dy)
      ..lineTo(center.dx, center.dy + radius)
      ..lineTo(center.dx - radius, center.dy)
      ..close();
  }

  @override
  bool shouldRepaint(covariant StatusDotPainter oldDelegate) =>
      oldDelegate.shape != shape ||
      oldDelegate.color != color ||
      oldDelegate.border != border;
}

/// Compact accessible status indicator that pairs a distinct [StatusIcon] glyph
/// with an optional visible status [label] and semantic description so status
/// is never conveyed by color alone (WCAG 2.2 SC 1.4.1 / Techniques G14 & G182).
///
/// When [semanticLabel] is provided, it is exposed as the semantic label of the
/// indicator. When [semanticLabel] is null and [label] is null (for example,
/// when rendered as a compact icon badge inside a parent button that already
/// announces the status), the indicator excludes itself from semantics to avoid
/// duplicate announcements.
class AccessibleStatusIndicator extends StatelessWidget {
  final StatusTone tone;
  final String? label;
  final String? semanticLabel;
  final bool live;
  final double iconSize;
  final double? slotSize;
  final double spacing;
  final Key? iconKey;
  final Color? colorOverride;
  final IconData? iconOverride;
  final TextStyle? labelStyle;

  const AccessibleStatusIndicator({
    super.key,
    required this.tone,
    this.label,
    this.semanticLabel,
    this.live = false,
    this.iconSize = 12.0,
    this.slotSize,
    this.spacing = 4.0,
    this.iconKey,
    this.colorOverride,
    this.iconOverride,
    this.labelStyle,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final colors = statusToneColors(tone, context.visualTokens);
    final textColor = colorOverride ?? colors.text;
    final icon = StatusIcon(
      tone: tone,
      live: live,
      size: iconSize,
      slotSize: slotSize,
      iconKey: iconKey,
      colorOverride: colorOverride,
      iconOverride: iconOverride,
    );
    final visibleLabel = label;
    final Widget content = visibleLabel != null && visibleLabel.isNotEmpty
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              icon,
              SizedBox(width: spacing),
              Text(
                visibleLabel,
                maxLines: 1,
                softWrap: false,
                style:
                    labelStyle ??
                    theme.typography.body.xs.copyWith(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w500,
                      color: textColor,
                      height: 1.2,
                      leadingDistribution: TextLeadingDistribution.even,
                    ),
              ),
            ],
          )
        : icon;

    final resolvedSemanticLabel =
        semanticLabel ??
        (visibleLabel != null && visibleLabel.isNotEmpty ? visibleLabel : null);
    if (resolvedSemanticLabel != null) {
      return Semantics(
        label: resolvedSemanticLabel,
        excludeSemantics: true,
        child: content,
      );
    }
    return ExcludeSemantics(child: content);
  }
}

/// Domain-agnostic soft-tinted status pill displaying an optional [StatusIcon]
/// and status [label].
class StatusBadge extends StatelessWidget {
  final StatusTone tone;
  final String label;
  final bool live;
  final bool showIcon;
  final double iconSize;
  final bool compact;
  final Color? colorOverride;
  final IconData? iconOverride;

  const StatusBadge({
    super.key,
    required this.tone,
    required this.label,
    this.live = false,
    this.showIcon = true,
    this.iconSize = 11.5,
    this.compact = false,
    this.colorOverride,
    this.iconOverride,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final colors = statusToneColors(tone, context.visualTokens);
    final tintColor = colorOverride ?? colors.color;
    final textColor = colorOverride ?? colors.text;
    final padding = compact
        ? const EdgeInsets.symmetric(horizontal: 5, vertical: 1)
        : const EdgeInsets.symmetric(horizontal: 7, vertical: 2);
    final textStyle = compact
        ? theme.typography.body.xs.copyWith(
            fontSize: 10,
            color: textColor,
            fontWeight: FontWeight.w600,
            height: 1.2,
            leadingDistribution: TextLeadingDistribution.even,
          )
        : theme.typography.body.xs.copyWith(
            color: textColor,
            fontWeight: FontWeight.w600,
            height: 1.2,
            leadingDistribution: TextLeadingDistribution.even,
          );

    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: AppVisualTokens.accentSurface(tintColor),
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showIcon) ...[
            StatusIcon(
              tone: tone,
              live: live,
              size: compact ? 10.5 : iconSize,
              colorOverride: colorOverride,
              iconOverride: iconOverride,
            ),
            SizedBox(width: compact ? 3.5 : 4.5),
          ],
          Text(label, style: textStyle),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Layer 2 — Thin domain-to-tone mappers
// ---------------------------------------------------------------------------

/// Maps a [PlanStatus] plus snooze/attention overrides onto [StatusTone].
StatusTone planStatusTone(
  PlanStatus status, {
  bool isSnoozed = false,
  int needsAttentionCount = 0,
  bool forceAttention = false,
  bool muted = false,
}) {
  if (muted || isSnoozed) return StatusTone.muted;
  if (forceAttention || needsAttentionCount > 0) return StatusTone.attention;
  return switch (status) {
    PlanStatus.needsAttention => StatusTone.attention,
    PlanStatus.pendingAcceptance ||
    PlanStatus.pendingReview => StatusTone.warning,
    PlanStatus.executing => StatusTone.live,
    PlanStatus.completed => StatusTone.success,
    PlanStatus.drafting ||
    PlanStatus.cancelled ||
    PlanStatus.archived ||
    PlanStatus.unknown => StatusTone.muted,
  };
}

/// Maps a [PlanSummary] onto its semantic [StatusTone].
StatusTone planSummaryStatusTone(PlanSummary plan, {bool muted = false}) {
  return planStatusTone(
    plan.status,
    isSnoozed: plan.isSnoozed,
    needsAttentionCount: plan.needsAttentionCount,
    muted: muted,
  );
}

/// Maps a [PlanStatus] plus snooze/attention overrides onto an optional semantic
/// Lucide glyph override (e.g. `circleDashedCheck` for pending acceptance).
IconData? planStatusIcon(
  PlanStatus status, {
  bool isSnoozed = false,
  int needsAttentionCount = 0,
  bool forceAttention = false,
  bool muted = false,
}) {
  if (muted || isSnoozed || forceAttention || needsAttentionCount > 0) {
    return null;
  }
  if (status == PlanStatus.pendingAcceptance) {
    return LucideIcons.circleDashedCheck;
  }
  return null;
}

/// Maps a [PlanSummary] onto its optional semantic Lucide glyph override.
IconData? planSummaryStatusIcon(PlanSummary plan, {bool muted = false}) {
  return planStatusIcon(
    plan.status,
    isSnoozed: plan.isSnoozed,
    needsAttentionCount: plan.needsAttentionCount,
    muted: muted,
  );
}

/// Maps a [TicketPhase] onto an optional semantic Lucide glyph override (e.g.
/// `circleDashedCheck` for `person/review`).
IconData? ticketPhaseStatusIcon(TicketPhase phase) {
  if (phase == TicketPhase.personReview) {
    return LucideIcons.circleDashedCheck;
  }
  return null;
}

/// Maps a [TicketSummary] onto its optional semantic Lucide glyph override.
IconData? ticketStatusIcon(TicketSummary ticket) =>
    ticketPhaseStatusIcon(ticket.phase);

/// Maps a [TicketPhase] (plus stopped/backlog guards) onto [StatusTone].
StatusTone ticketPhaseStatusTone(
  TicketPhase phase, {
  bool? needsPerson,
  bool isStopped = false,
  bool isBacklog = false,
}) {
  if (needsPerson ?? phase.needsPerson) return StatusTone.attention;
  if (phase == TicketPhase.working) return StatusTone.live;
  if (phase == TicketPhase.ended) return StatusTone.success;
  if (phase == TicketPhase.archived || isStopped || isBacklog) {
    return StatusTone.muted;
  }
  if (phase == TicketPhase.workingQueued) return StatusTone.warning;
  return StatusTone.muted;
}

/// Maps a [TicketSummary] onto its semantic [StatusTone].
StatusTone ticketStatusTone(TicketSummary ticket) {
  return ticketPhaseStatusTone(
    ticket.phase,
    needsPerson: ticket.phase.needsPerson,
    isStopped: ticket.isStopped,
    isBacklog: ticket.isBacklog,
  );
}

/// Maps a worker [TicketActivity] row onto its semantic [StatusTone].
StatusTone activityStatusTone(TicketActivity activity, {bool live = false}) {
  if (activity.meta?.isError == true) return StatusTone.attention;
  if (live &&
      (activity.isRunning ||
          (activity.isThinking && activity.meta?.status == null))) {
    return StatusTone.live;
  }
  if (activity.meta?.isOk == true) return StatusTone.success;
  return StatusTone.muted;
}
