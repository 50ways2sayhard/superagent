import '../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'live_status_region.dart';

/// Shared destructive/error callout container backed by [AppVisualTokens]
/// (`dangerSurface`, `alertBorder`, and `dangerText`) so inline form errors
/// and degraded-state banners meet WCAG 2.2 AA contrast in both Light and Dark
/// themes.
///
/// The single-message [ErrorCallout] constructor wraps its text in a
/// [LiveStatusRegion] with [LiveStatusKind.alert] by default (WCAG 2.2 ARIA19 /
/// SC 4.1.3). Pass `announce: false` for static non-live error callouts.
///
/// [ErrorCallout.custom] omits an outer [LiveStatusRegion] so interactive
/// controls inside custom banners remain outside `excludeSemantics: true`;
/// wrap only the message text subtree in [LiveStatusRegion].
class ErrorCallout extends StatelessWidget {
  final String? message;
  final Key? messageKey;
  final Widget? child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final double borderRadius;
  final double? width;
  final bool announce;
  final ValueChanged<String>? onAnnounced;

  /// Creates a single-message error callout rendered with `tokens.dangerText`
  /// and announced as a live alert by default.
  const ErrorCallout({
    super.key,
    required String this.message,
    this.messageKey,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    this.margin,
    this.borderRadius = AppVisualTokens.radiusXs,
    this.width = double.infinity,
    this.announce = true,
    this.onAnnounced,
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
       messageKey = null,
       announce = false,
       onAnnounced = null;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final container = Container(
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
    if (child != null || !announce) {
      return container;
    }
    return LiveStatusRegion(
      label: message!,
      kind: LiveStatusKind.alert,
      onAnnounced: onAnnounced,
      child: container,
    );
  }
}
