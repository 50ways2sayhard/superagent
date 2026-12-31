import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';

/// Semantic states for [SaStatusDot].
enum SaStatusKind { running, verified, pending, blocked, idle }

/// Micro status indicator dot with a `1600ms easeOutCubic` ripple ring for
/// [SaStatusKind.running]. Automatically disables the pulse under reduced motion.
class SaStatusDot extends StatefulWidget {
  const SaStatusDot({
    required this.kind,
    this.size = 8,
    this.reducedMotionOverride,
    this.semanticLabel,
    super.key,
  });

  final SaStatusKind kind;
  final double size;
  final bool? reducedMotionOverride;
  final String? semanticLabel;

  @override
  State<SaStatusDot> createState() => _SaStatusDotState();
}

class _SaStatusDotState extends State<SaStatusDot>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncController();
  }

  @override
  void didUpdateWidget(SaStatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.kind != widget.kind ||
        oldWidget.reducedMotionOverride != widget.reducedMotionOverride) {
      _syncController();
    }
  }

  void _syncController() {
    final reduced = SaMotion.isReduced(
      context,
      override: widget.reducedMotionOverride,
    );
    final shouldPulse = widget.kind == SaStatusKind.running && !reduced;
    if (shouldPulse) {
      if (_controller == null) {
        _controller = AnimationController(
          vsync: this,
          duration: SaMotion.statusRipple,
        );
        _controller!.repeat();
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
    final color = switch (widget.kind) {
      SaStatusKind.running || SaStatusKind.verified => t.secondary,
      SaStatusKind.pending => t.tertiary,
      SaStatusKind.blocked => t.error,
      SaStatusKind.idle => t.outline.withValues(alpha: 0.60),
    };
    final core = Container(
      width: widget.size,
      height: widget.size,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
    final boxSize = widget.size + 4;
    final reducedRunning =
        widget.kind == SaStatusKind.running && _controller == null;
    final content = _controller == null
        ? SizedBox(
            width: boxSize,
            height: boxSize,
            child: reducedRunning
                ? Stack(
                    alignment: Alignment.center,
                    children: <Widget>[
                      Opacity(
                        opacity: 0.35,
                        child: Container(
                          width: boxSize,
                          height: boxSize,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: color,
                          ),
                        ),
                      ),
                      core,
                    ],
                  )
                : Center(child: core),
          )
        : SizedBox(
            width: boxSize,
            height: boxSize,
            child: AnimatedBuilder(
              animation: _controller!,
              builder: (context, child) {
                final p = SaMotion.easeOutCubic.transform(_controller!.value);
                final scale = 0.85 + p * 1.45;
                final opacity = (1.0 - p) * 0.62;
                return Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    Opacity(
                      opacity: opacity.clamp(0.0, 1.0),
                      child: Transform.scale(
                        scale: scale,
                        child: Container(
                          width: widget.size,
                          height: widget.size,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: color,
                          ),
                        ),
                      ),
                    ),
                    child!,
                  ],
                );
              },
              child: core,
            ),
          );

    if (widget.semanticLabel != null) {
      return Semantics(label: widget.semanticLabel, child: content);
    }
    return ExcludeSemantics(child: content);
  }
}
