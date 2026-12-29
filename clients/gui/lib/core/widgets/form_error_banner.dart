import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'error_callout.dart';
import 'live_status_region.dart';

/// Shared inline form and dialog error presentation backed by
/// [LiveStatusRegion] with [LiveStatusKind.alert] (WCAG 2.2 ARIA19 / SC 3.3.1
/// & SC 4.1.3).
///
/// Interactive buttons (such as retry, cancel, or submit controls) must stay
/// outside [FormErrorBanner] because [LiveStatusRegion] sets
/// `excludeSemantics: true`.
class FormErrorBanner extends StatelessWidget {
  final String message;
  final Key? messageKey;
  final bool _inline;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry? margin;
  final double borderRadius;
  final double? width;
  final TextStyle? style;
  final TextAlign? textAlign;
  final ValueChanged<String>? onAnnounced;

  /// Renders a tonal destructive callout backed by [ErrorCallout] and
  /// announced immediately as a live alert.
  const FormErrorBanner({
    super.key,
    required this.message,
    this.messageKey,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    this.margin,
    this.borderRadius = AppVisualTokens.radiusXs,
    this.width = double.infinity,
    this.onAnnounced,
  }) : _inline = false,
       style = null,
       textAlign = null;

  /// Renders compact inline destructive error text without a surrounding
  /// callout container, announced immediately as a live alert.
  const FormErrorBanner.inline({
    super.key,
    required this.message,
    this.messageKey,
    this.style,
    this.textAlign,
    this.onAnnounced,
  }) : _inline = true,
       padding = EdgeInsets.zero,
       margin = null,
       borderRadius = 0,
       width = null;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;

    final Widget visualChild = _inline
        ? Text(
            message,
            key: messageKey,
            textAlign: textAlign,
            style:
                style ??
                theme.typography.body.xs.copyWith(color: tokens.dangerText),
          )
        : ErrorCallout(
            message: message,
            messageKey: messageKey,
            padding: padding,
            margin: margin,
            borderRadius: borderRadius,
            width: width,
          );

    return LiveStatusRegion(
      label: message,
      kind: LiveStatusKind.alert,
      onAnnounced: onAnnounced,
      child: visualChild,
    );
  }
}
