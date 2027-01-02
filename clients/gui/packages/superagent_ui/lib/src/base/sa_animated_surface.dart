import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';

/// Resolves an animated fill color over an opaque [baseColor] so transitions
/// never pass through straight-alpha black (`0x00000000`) or allow a fading
/// `boxShadow` to bleed through a semi-transparent background.
Color resolveOpaqueSurfaceColor(Color baseColor, Color? targetColor) {
  final opaqueBase = baseColor.a >= 1.0
      ? baseColor
      : baseColor.withValues(alpha: 1.0);
  if (targetColor == null || targetColor.a <= 0.0) {
    return opaqueBase;
  }
  return targetColor.a >= 1.0
      ? targetColor
      : Color.alphaBlend(targetColor, opaqueBase);
}

/// Reusable animated surface primitive that eliminates straight-alpha dark
/// flashes and `boxShadow` bleed-through across tabs, nav rows, pills, and
/// interactive cards.
///
/// Two safe modes:
/// - Default constructor (`baseColor != null`): resolves both background and
///   border against the opaque [baseColor] of the enclosing track/surface so
///   every interpolated frame stays strictly opaque (prevents dark RGB flashes
///   and `boxShadow` bleed-through).
/// - [SaAnimatedSurface.overlay]: animates a borderless, shadowless hover wash
///   using the same RGB channels with `alpha: 0.0` at rest so it works cleanly
///   over arbitrary parent surfaces (e.g., user bubbles, failed cards, logs)
///   without stamping an opaque rectangle or flashing dark.
class SaAnimatedSurface extends StatelessWidget {
  const SaAnimatedSurface({
    required Color this.baseColor,
    required this.child,
    this.width,
    this.height,
    this.alignment,
    this.color,
    this.borderColor,
    this.borderWidth = 1.0,
    this.borderRadius,
    this.padding,
    this.constraints,
    this.boxShadow,
    this.duration = SaMotion.navRow,
    this.curve = SaMotion.linear,
    this.reducedMotionOverride,
    super.key,
  }) : _overlayColor = null,
       _overlayActive = false;

  /// Borderless, shadowless translucent wash for controls mounted over
  /// arbitrary or unknown parent surfaces. Uses the same RGB channels at
  /// `alpha: 0.0` while resting so transitions stay strictly transparent at
  /// rest and never flash through `0x00000000`.
  const SaAnimatedSurface.overlay({
    required Color washColor,
    required bool active,
    required this.child,
    this.width,
    this.height,
    this.alignment,
    this.borderRadius,
    this.padding,
    this.constraints,
    this.duration = SaMotion.navRow,
    this.curve = SaMotion.linear,
    this.reducedMotionOverride,
    super.key,
  }) : baseColor = null,
       color = null,
       borderColor = null,
       borderWidth = 0.0,
       boxShadow = null,
       _overlayColor = washColor,
       _overlayActive = active;

  /// Opaque color of the parent surface/track behind this element.
  final Color? baseColor;

  /// Optional fixed width / height forwarded to [AnimatedContainer].
  final double? width;
  final double? height;
  final AlignmentGeometry? alignment;

  /// Desired foreground fill color (opaque or translucent). When `null` or
  /// fully transparent, resolves to [baseColor].
  final Color? color;

  /// Desired hairline border color. When `null` or fully transparent, resolves
  /// to [baseColor] (so unselecting fades cleanly without flashing dark).
  /// Set [borderWidth] to `0` for borderless surfaces.
  final Color? borderColor;
  final double borderWidth;
  final BorderRadius? borderRadius;
  final EdgeInsetsGeometry? padding;
  final BoxConstraints? constraints;
  final List<BoxShadow>? boxShadow;
  final Duration duration;
  final Curve curve;
  final bool? reducedMotionOverride;
  final Widget child;
  final Color? _overlayColor;
  final bool _overlayActive;

  @override
  Widget build(BuildContext context) {
    final reduced = SaMotion.isReduced(
      context,
      override: reducedMotionOverride,
    );
    final Color resolvedFill;
    final Border? resolvedBorder;
    if (_overlayColor != null) {
      resolvedFill = _overlayActive
          ? _overlayColor
          : _overlayColor.withValues(alpha: 0.0);
      resolvedBorder = null;
    } else {
      final hostBase = baseColor!;
      resolvedFill = resolveOpaqueSurfaceColor(hostBase, color);
      resolvedBorder = borderWidth > 0
          ? Border.all(
              color: resolveOpaqueSurfaceColor(hostBase, borderColor),
              width: borderWidth,
            )
          : null;
    }
    return AnimatedContainer(
      duration: reduced ? Duration.zero : duration,
      curve: curve,
      width: width,
      height: height,
      alignment: alignment,
      constraints: constraints,
      padding: padding,
      decoration: BoxDecoration(
        color: resolvedFill,
        borderRadius: borderRadius,
        border: resolvedBorder,
        boxShadow: boxShadow,
      ),
      child: child,
    );
  }
}
