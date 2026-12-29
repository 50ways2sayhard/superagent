import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_visual_tokens.dart';

/// Shared destructive/error callout container backed by [AppVisualTokens]
/// (`dangerSurface`, `alertBorder`, and `dangerText`) so inline form errors
/// and degraded-state banners meet WCAG 2.2 AA contrast in both Light and Dark
/// themes.
class ErrorCallout extends StatelessWidget {
  final String? message;
  final Key? messageKey;
  final Widget? child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final double borderRadius;
  final double? width;

  /// Creates a single-message error callout rendered with `tokens.dangerText`.
  const ErrorCallout({
    super.key,
    required String this.message,
    this.messageKey,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    this.margin,
    this.borderRadius = AppVisualTokens.radiusXs,
    this.width = double.infinity,
  }) : child = null;

  /// Creates a structured error callout with custom content (e.g. header row,
  /// description, and action button) while sharing the semantic danger surface
  /// and alert border tokens.
  const ErrorCallout.custom({
    super.key,
    required Widget this.child,
    this.padding = const EdgeInsets.all(12),
    this.margin,
    this.borderRadius = AppVisualTokens.radiusMd,
    this.width,
  }) : message = null,
       messageKey = null;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      width: width,
      margin: margin,
      padding: padding,
      decoration: BoxDecoration(
        color: tokens.dangerSurface,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: tokens.alertBorder),
      ),
      child:
          child ??
          Text(
            message!,
            key: messageKey,
            style: theme.typography.body.xs.copyWith(color: tokens.dangerText),
          ),
    );
  }
}
