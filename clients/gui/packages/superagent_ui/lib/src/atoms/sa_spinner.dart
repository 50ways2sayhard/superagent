import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Size presets for [SaSpinner].
enum SaSpinnerSize { sm, md, lg }

/// Circular loading indicator (`750ms linear` infinite rotation) matching
/// `docs/components/saspinner_saprogress.md`. Stops spinning under
/// reduced motion.
class SaSpinner extends StatefulWidget {
  const SaSpinner({
    this.size = SaSpinnerSize.md,
    this.inverted = false,
    this.reducedMotionOverride,
    this.semanticLabel = '加载中',
    super.key,
  });

  final SaSpinnerSize size;

  /// Uses high-contrast inverted stroke colors for placement inside primary
  /// buttons.
  final bool inverted;

  final bool? reducedMotionOverride;
  final String semanticLabel;

  @override
  State<SaSpinner> createState() => _SaSpinnerState();
}

class _SaSpinnerState extends State<SaSpinner>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncController();
  }

  @override
  void didUpdateWidget(SaSpinner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reducedMotionOverride != widget.reducedMotionOverride) {
      _syncController();
    }
  }

  void _syncController() {
    final reduced = SaMotion.isReduced(
      context,
      override: widget.reducedMotionOverride,
    );
    if (!reduced) {
      if (_controller == null) {
        _controller = AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 750),
        )..repeat();
      } else if (!_controller!.isAnimating) {
        _controller!.repeat();
      }
    } else {
      _controller?.stop();
      _controller?.dispose();
      _controller = null;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final dim = switch (widget.size) {
      SaSpinnerSize.sm => 14.0,
      SaSpinnerSize.md => 18.0,
      SaSpinnerSize.lg => 24.0,
    };
    final trackColor = widget.inverted
        ? (t.isDark ? const Color(0x40000000) : const Color(0x4DFFFFFF))
        : t.outlineVariant;
    final arcColor = widget.inverted ? t.onPrimary : t.primary;

    final painter = CustomPaint(
      size: Size.square(dim),
      painter: _SpinnerPainter(trackColor: trackColor, arcColor: arcColor),
    );

    return Semantics(
      label: widget.semanticLabel,
      child: _controller == null
          ? painter
          : RotationTransition(turns: _controller!, child: painter),
    );
  }
}

class _SpinnerPainter extends CustomPainter {
  const _SpinnerPainter({required this.trackColor, required this.arcColor});

  final Color trackColor;
  final Color arcColor;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = 2.0;
    final rect =
        Offset(stroke / 2, stroke / 2) &
        Size(size.width - stroke, size.height - stroke);
    final trackPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..color = trackColor;
    final arcPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..color = arcColor;
    canvas.drawArc(rect, 0, math.pi * 2, false, trackPaint);
    canvas.drawArc(rect, -math.pi / 2, math.pi * 0.65, false, arcPaint);
  }

  @override
  bool shouldRepaint(_SpinnerPainter oldDelegate) =>
      oldDelegate.trackColor != trackColor || oldDelegate.arcColor != arcColor;
}

/// Linear determinate progress bar matching
/// `docs/components/saspinner_saprogress.md`.
class SaProgress extends StatelessWidget {
  const SaProgress({
    required this.value,
    this.label,
    this.showPercentage = true,
    this.completed = false,
    this.height = 6,
    this.trackColor,
    this.fillColor,
    this.reducedMotionOverride,
    super.key,
  });

  /// Normalized progress in `[0.0, 1.0]`.
  final double value;
  final String? label;
  final bool showPercentage;

  /// Uses semantic secondary color (green/emerald) for passed gates.
  final bool completed;

  final double height;
  final Color? trackColor;
  final Color? fillColor;
  final bool? reducedMotionOverride;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final clamped = value.clamp(0.0, 1.0);
    final pct = (clamped * 100).round();
    final dur = SaMotion.geometryDuration(
      context,
      SaMotion.disclosure,
      reducedOverride: reducedMotionOverride,
    );
    final curve = SaMotion.resolveCurve(
      context,
      SaMotion.easePanel,
      reducedOverride: reducedMotionOverride,
    );
    final resolvedFill =
        fillColor ?? ((completed || clamped >= 1.0) ? t.secondary : t.primary);

    return Semantics(
      label: label,
      value: '$pct%',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (label != null || showPercentage) ...<Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                if (label != null)
                  Flexible(
                    child: Text(
                      label!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textHeightBehavior: SaTypography.textHeightBehavior,
                      style: SaTypography.labelSm.copyWith(color: t.onSurface),
                    ),
                  )
                else
                  const SizedBox.shrink(),
                if (showPercentage) ...<Widget>[
                  const SizedBox(width: 8),
                  Text(
                    '$pct%',
                    textHeightBehavior: SaTypography.textHeightBehavior,
                    style: SaTypography.monoSm.copyWith(
                      color: t.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 6),
          ],
          Container(
            height: height,
            decoration: BoxDecoration(
              color: trackColor ?? t.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(SaTokens.radiusFull),
            ),
            clipBehavior: Clip.antiAlias,
            child: LayoutBuilder(
              builder: (context, constraints) => Align(
                alignment: Alignment.centerLeft,
                child: AnimatedContainer(
                  duration: dur,
                  curve: curve,
                  width: constraints.maxWidth * clamped,
                  height: height,
                  decoration: BoxDecoration(
                    color: resolvedFill,
                    borderRadius: BorderRadius.circular(SaTokens.radiusFull),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
