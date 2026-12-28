import 'package:flutter/widgets.dart';
import 'package:forui/forui.dart';

/// Project-wide replacement for Material's `Tooltip(message:)`.
///
/// Forui's tooltip takes a builder rather than a plain message string; keeping
/// that adaptation in one place avoids repeating portal boilerplate across the
/// shell while preserving the simple call-site shape.
class AppTooltip extends StatelessWidget {
  final String message;
  final Widget child;
  final bool enabled;
  final bool excludeFromSemantics;
  final AlignmentGeometry tipAnchor;
  final AlignmentGeometry childAnchor;

  const AppTooltip({
    super.key,
    required this.message,
    required this.child,
    this.enabled = true,
    this.excludeFromSemantics = false,
    this.tipAnchor = Alignment.bottomCenter,
    this.childAnchor = Alignment.topCenter,
  });

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    final tooltip = FTooltip(
      tipAnchor: tipAnchor,
      childAnchor: childAnchor,
      tipBuilder: (context, _) => Text(message),
      child: child,
    );
    if (excludeFromSemantics || message.trim().isEmpty) {
      return tooltip;
    }
    return Semantics(tooltip: message, child: tooltip);
  }
}
