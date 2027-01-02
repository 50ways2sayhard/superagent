import 'package:flutter/widgets.dart';

import 'focusable_interactive_control.dart';

/// Accessible popover trigger wrapper that forwards reactive [isOpen] state to
/// [FocusableInteractiveControl.expanded] so assistive technologies announce
/// accurate expanded/collapsed disclosure state (WCAG 2.2 SC 4.1.2 / G10).
///
/// Designed to pair with `SaPopover.triggerBuilder(context, isOpen, toggle)` or
/// any controlled disclosure whose open state is tracked reactively.
class AccessiblePopoverTrigger extends StatelessWidget {
  final bool isOpen;
  final VoidCallback? onToggle;
  final bool enabled;
  final FocusNode? focusNode;
  final bool autofocus;
  final BorderRadius? borderRadius;
  final BoxShape shape;
  final bool button;
  final bool? selected;
  final String? semanticLabel;
  final String? semanticHint;
  final bool? excludeSemantics;
  final bool explicitChildNodes;
  final Widget? child;
  final Widget Function(BuildContext context, bool hovered, bool focused)?
  builder;

  const AccessiblePopoverTrigger({
    super.key,
    required this.isOpen,
    required this.onToggle,
    this.enabled = true,
    this.focusNode,
    this.autofocus = false,
    this.borderRadius,
    this.shape = BoxShape.rectangle,
    this.button = true,
    this.selected,
    this.semanticLabel,
    this.semanticHint,
    this.excludeSemantics,
    this.explicitChildNodes = false,
    this.child,
    this.builder,
  }) : assert(
         child != null || builder != null,
         'AccessiblePopoverTrigger requires either child or builder.',
       );

  @override
  Widget build(BuildContext context) {
    return FocusableInteractiveControl(
      enabled: enabled,
      focusNode: focusNode,
      autofocus: autofocus,
      borderRadius: borderRadius,
      shape: shape,
      button: button,
      selected: selected,
      expanded: isOpen,
      semanticLabel: semanticLabel,
      semanticHint: semanticHint,
      excludeSemantics: excludeSemantics,
      explicitChildNodes: explicitChildNodes,
      onTap: onToggle,
      builder: builder,
      child: child,
    );
  }
}
