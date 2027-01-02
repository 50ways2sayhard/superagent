import 'package:flutter/widgets.dart';

/// Motion tokens and reduced-motion helpers derived from
/// `clients/gui/DESIGN.md`.
///
/// Key rule: when reduced motion is enabled, geometric dimensions snap in
/// `0ms`, while opacity fades linearly over `150ms` (never a hard `0ms` cut).
abstract final class SaMotion {
  static const Curve easePanel = Cubic(0.32, 0.72, 0.0, 1.0);
  static const Curve easeOutCubic = Cubic(0.33, 1.0, 0.68, 1.0);
  static const Curve linear = Curves.linear;

  static const Duration sidebarShell = Duration(milliseconds: 580);
  static const Duration compactDrawer = Duration(milliseconds: 580);
  static const Duration workspacePanel = Duration(milliseconds: 420);
  static const Duration disclosure = Duration(milliseconds: 240);
  static const Duration navRow = Duration(milliseconds: 140);
  static const Duration resizeHandle = Duration(milliseconds: 120);
  static const Duration reducedMotion = Duration(milliseconds: 150);
  static const Duration statusRipple = Duration(milliseconds: 1600);

  /// Returns whether reduced motion is requested via [MediaQuery] or an
  /// explicit [override].
  static bool isReduced(BuildContext context, {bool? override}) {
    if (override != null) return override;
    return MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  }

  /// Resolves a geometric (width/height/position/rotation) transition duration.
  static Duration geometryDuration(
    BuildContext context,
    Duration full, {
    bool? reducedOverride,
  }) => isReduced(context, override: reducedOverride) ? Duration.zero : full;

  /// Resolves an opacity transition duration (`150ms linear` under reduced motion).
  static Duration opacityDuration(
    BuildContext context,
    Duration full, {
    bool? reducedOverride,
  }) => isReduced(context, override: reducedOverride) ? reducedMotion : full;

  /// Resolves a curve, falling back to `linear` under reduced motion.
  static Curve resolveCurve(
    BuildContext context,
    Curve full, {
    bool? reducedOverride,
  }) => isReduced(context, override: reducedOverride) ? linear : full;

  /// Computes the `t = 0.5` crossfade overlap opacities for the sidebar shell.
  ///
  /// Given raw linear progress [t] in `[0, 1]` where `0` is expanded and `1`
  /// is collapsed:
  /// - Expanded labels fade out in `t in [0.0, 0.5]`
  /// - Icon rail fades in in `t in [0.5, 1.0]`
  static ({double expandedOpacity, double railOpacity}) sidebarOverlap(
    double t,
  ) {
    final clamped = t.clamp(0.0, 1.0);
    final expandedOpacity = (1.0 - clamped * 2.0).clamp(0.0, 1.0);
    final railOpacity = ((clamped - 0.5) * 2.0).clamp(0.0, 1.0);
    return (expandedOpacity: expandedOpacity, railOpacity: railOpacity);
  }
}
