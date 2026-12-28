import 'package:flutter/widgets.dart';
import 'package:forui/forui.dart';

import 'app_tooltip.dart';

/// Shared icon-only button wrapper that enforces an accessible name and
/// coordinates tooltip announcements without duplicating semantics.
class AppIconButton extends StatelessWidget {
  final String semanticLabel;
  final String? tooltip;
  final bool showTooltip;
  final VoidCallback? onPress;
  final VoidCallback? onLongPress;
  final FButtonVariant variant;
  final FButtonSizeVariant size;
  final FButtonStyleDelta style;
  final bool autofocus;
  final FocusNode? focusNode;
  final bool selected;
  final AlignmentGeometry tipAnchor;
  final AlignmentGeometry childAnchor;
  final Widget child;

  AppIconButton({
    super.key,
    required this.semanticLabel,
    required this.onPress,
    required this.child,
    this.tooltip,
    this.showTooltip = true,
    this.variant = FButtonVariant.outline,
    this.size = FButtonSizeVariant.md,
    this.style = const FButtonStyleDelta.context(),
    this.onLongPress,
    this.autofocus = false,
    this.focusNode,
    this.selected = false,
    this.tipAnchor = Alignment.bottomCenter,
    this.childAnchor = Alignment.topCenter,
  }) : assert(
         semanticLabel.trim().isNotEmpty,
         'AppIconButton requires a non-empty semanticLabel.',
       );

  @override
  Widget build(BuildContext context) {
    Widget button = FButton.icon(
      variant: variant,
      size: size,
      style: style,
      onPress: onPress,
      onLongPress: onLongPress,
      autofocus: autofocus,
      focusNode: focusNode,
      selected: selected,
      child: ExcludeSemantics(child: child),
    );

    if (showTooltip) {
      final tooltipMessage = (tooltip ?? semanticLabel).trim();
      if (tooltipMessage.isNotEmpty) {
        button = AppTooltip(
          message: tooltipMessage,
          excludeFromSemantics: true,
          tipAnchor: tipAnchor,
          childAnchor: childAnchor,
          child: button,
        );
      }
    }

    return MergeSemantics(
      child: Semantics(
        label: semanticLabel,
        button: true,
        enabled: onPress != null,
        child: button,
      ),
    );
  }
}
