import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'app_tooltip.dart';
import 'focusable_interactive_control.dart';

/// Shared icon-only button wrapper that enforces an accessible name and
/// coordinates tooltip announcements without duplicating semantics.
class AppIconButton extends StatelessWidget {
  final String semanticLabel;
  final String? tooltip;
  final bool showTooltip;
  final VoidCallback? onPress;
  final VoidCallback? onLongPress;
  final SaButtonVariant variant;
  final SaButtonSize size;
  final bool autofocus;
  final FocusNode? focusNode;
  final bool selected;
  final bool? expanded;
  final AlignmentGeometry tipAnchor;
  final AlignmentGeometry childAnchor;
  final Widget child;
  final bool _compact;
  final EdgeInsetsGeometry? padding;
  final BorderRadius? borderRadius;
  final BoxConstraints? constraints;
  final double minTargetSize;
  final Color? backgroundColor;
  final Color? hoverBackgroundColor;
  final Color? activeBackgroundColor;
  final bool showFocusRing;

  AppIconButton({
    super.key,
    required this.semanticLabel,
    required this.onPress,
    required this.child,
    this.tooltip,
    this.showTooltip = true,
    this.variant = SaButtonVariant.outline,
    this.size = SaButtonSize.md,
    this.onLongPress,
    this.autofocus = false,
    this.focusNode,
    this.selected = false,
    this.expanded,
    this.tipAnchor = Alignment.bottomCenter,
    this.childAnchor = Alignment.topCenter,
  }) : _compact = false,
       padding = null,
       borderRadius = null,
       constraints = null,
       minTargetSize = AppVisualTokens.minTargetSize,
       backgroundColor = null,
       hoverBackgroundColor = null,
       activeBackgroundColor = null,
       showFocusRing = true,
       assert(
         semanticLabel.trim().isNotEmpty,
         'AppIconButton requires a non-empty semanticLabel.',
       );

  /// Compact, borderless icon-only button backed by [FocusableInteractiveControl]
  /// for dense chrome bars, inline search fields, and circular action triggers.
  ///
  /// Enforces a minimum [minTargetSize] (default 24x24px) hit target unless
  /// explicit [constraints] are provided, while exposing button semantics and
  /// non-duplicating [AppTooltip].
  AppIconButton.compact({
    super.key,
    required this.semanticLabel,
    required this.onPress,
    required this.child,
    this.tooltip,
    this.showTooltip = true,
    this.autofocus = false,
    this.focusNode,
    this.selected = false,
    this.expanded,
    this.tipAnchor = Alignment.bottomCenter,
    this.childAnchor = Alignment.topCenter,
    this.padding = const EdgeInsets.all(4),
    this.borderRadius,
    this.constraints,
    this.minTargetSize = AppVisualTokens.minTargetSize,
    this.backgroundColor,
    this.hoverBackgroundColor,
    this.activeBackgroundColor,
    this.showFocusRing = true,
  }) : _compact = true,
       onLongPress = null,
       variant = SaButtonVariant.ghost,
       size = SaButtonSize.xs,
       assert(
         semanticLabel.trim().isNotEmpty,
         'AppIconButton requires a non-empty semanticLabel.',
       );

  Widget _maybeWrapTooltip(Widget button) {
    if (!showTooltip) return button;
    final tooltipMessage = (tooltip ?? semanticLabel).trim();
    if (tooltipMessage.isEmpty) return button;
    return AppTooltip(
      message: tooltipMessage,
      excludeFromSemantics: true,
      tipAnchor: tipAnchor,
      childAnchor: childAnchor,
      child: button,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_compact) {
      final tokens = context.visualTokens;
      final resolvedRadius =
          borderRadius ?? BorderRadius.circular(AppVisualTokens.radiusXs);
      final resolvedConstraints =
          constraints ??
          BoxConstraints(minWidth: minTargetSize, minHeight: minTargetSize);
      final control = FocusableInteractiveControl(
        enabled: onPress != null,
        onTap: onPress,
        focusNode: focusNode,
        autofocus: autofocus,
        borderRadius: resolvedRadius,
        showFocusRing: showFocusRing,
        button: true,
        selected: selected,
        expanded: expanded,
        semanticLabel: semanticLabel,
        excludeSemantics: true,
        builder: (context, hovered, _) {
          final bg = selected
              ? (activeBackgroundColor ?? backgroundColor ?? tokens.active)
              : hovered
              ? (hoverBackgroundColor ?? backgroundColor ?? tokens.hover)
              : (backgroundColor ?? const Color(0x00000000));
          return _maybeWrapTooltip(
            AnimatedContainer(
              duration: FocusableInteractiveControl.transitionDuration(context),
              constraints: resolvedConstraints,
              padding: padding ?? EdgeInsets.zero,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: resolvedRadius,
              ),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: ExcludeSemantics(child: child),
              ),
            ),
          );
        },
      );
      return control;
    }

    final (boxSize, iconSize) = switch (size) {
      SaButtonSize.xs => (26.0, 14.0),
      SaButtonSize.sm => (32.0, 16.0),
      SaButtonSize.md => (36.0, 18.0),
    };

    final button = _maybeWrapTooltip(
      SaIconButton(
        variant: variant,
        size: boxSize,
        iconSize: iconSize,
        onPressed: onPress,
        onLongPress: onLongPress,
        autofocus: autofocus,
        focusNode: focusNode,
        active: selected,
        expanded: expanded,
        semanticLabel: null,
        icon: child,
      ),
    );

    return MergeSemantics(
      child: Semantics(
        label: semanticLabel,
        button: true,
        enabled: onPress != null,
        selected: selected,
        expanded: expanded,
        child: button,
      ),
    );
  }
}
