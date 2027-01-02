import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

/// Project-wide tooltip wrapper backed by [SaTooltip] from `superagent_ui`.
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

  SaTooltipPlacement _resolvePlacement() {
    if (tipAnchor == Alignment.topCenter ||
        childAnchor == Alignment.bottomCenter) {
      return SaTooltipPlacement.bottom;
    }
    if (tipAnchor == Alignment.centerRight ||
        childAnchor == Alignment.centerLeft) {
      return SaTooltipPlacement.left;
    }
    if (tipAnchor == Alignment.centerLeft ||
        childAnchor == Alignment.centerRight) {
      return SaTooltipPlacement.right;
    }
    return SaTooltipPlacement.top;
  }

  @override
  Widget build(BuildContext context) {
    if (!enabled || message.trim().isEmpty) return child;
    final tooltip = SaTooltip(
      message: message,
      placement: _resolvePlacement(),
      child: child,
    );
    if (excludeFromSemantics) {
      return tooltip;
    }
    return Semantics(tooltip: message, child: tooltip);
  }
}
