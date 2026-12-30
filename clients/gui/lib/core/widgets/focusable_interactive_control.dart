import 'package:flutter/widgets.dart';

import '../theme/app_visual_tokens.dart';
import 'min_target_box.dart';

/// Shared keyboard-accessible interactive primitive for custom tonal controls.
///
/// Generalizes [FocusableActionDetector] + [GestureDetector] + [Semantics] so
/// pills, tabs, cards, and icon controls consistently provide:
/// - A minimum `24x24` logical pixel hit target via [MinTargetBox] by default
///   (WCAG 2.2 Level AA SC 2.5.8 Target Size (Minimum) & Technique C42), with
///   an explicit [enforceMinTargetSize] opt-out only for documented normative
///   exceptions.
/// - Keyboard focus traversal and `Enter` / `Space` activation via
///   [ActivateIntent] and [ButtonActivateIntent] (WCAG 2.2 SC 2.1.1).
/// - A `2px` inner focus ring painted with [AppVisualTokens.borderFocus] using
///   [BorderSide.strokeAlignInside] so focus never shifts layout (WCAG 2.2
///   SC 2.4.7).
/// - Pointer hover tracking and [SystemMouseCursors.click] without requiring a
///   `Material` ancestor or adding ripple effects.
/// - Programmatic [Semantics] role, name, and state (`button`, `selected`,
///   `expanded`, `label`, `enabled`, `onTap`) for assistive technology
///   (WCAG 2.2 SC 4.1.2).
class FocusableInteractiveControl extends StatefulWidget {
  final VoidCallback? onTap;
  final bool enabled;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool enforceMinTargetSize;
  final double minTargetSize;
  final AlignmentGeometry targetAlignment;
  final HitTestBehavior behavior;
  final MouseCursor? mouseCursor;
  final MouseCursor disabledMouseCursor;
  final BorderRadius? borderRadius;
  final BoxShape shape;
  final bool showFocusRing;
  final Color? focusRingColor;
  final bool button;
  final bool? selected;
  final bool? checked;
  final bool? expanded;
  final String? semanticLabel;
  final String? semanticHint;
  final bool? excludeSemantics;
  final bool explicitChildNodes;
  final ValueChanged<bool>? onHoverChanged;
  final ValueChanged<bool>? onFocusChanged;
  final Widget? child;
  final Widget Function(BuildContext context, bool hovered, bool focused)?
  builder;

  const FocusableInteractiveControl({
    super.key,
    required this.onTap,
    this.enabled = true,
    this.focusNode,
    this.autofocus = false,
    this.enforceMinTargetSize = true,
    this.minTargetSize = AppVisualTokens.minTargetSize,
    this.targetAlignment = Alignment.center,
    this.behavior = HitTestBehavior.opaque,
    this.mouseCursor,
    this.disabledMouseCursor = SystemMouseCursors.basic,
    this.borderRadius,
    this.shape = BoxShape.rectangle,
    this.showFocusRing = true,
    this.focusRingColor,
    this.button = true,
    this.selected,
    this.checked,
    this.expanded,
    this.semanticLabel,
    this.semanticHint,
    this.excludeSemantics,
    this.explicitChildNodes = false,
    this.onHoverChanged,
    this.onFocusChanged,
    this.child,
    this.builder,
  }) : assert(
         child != null || builder != null,
         'FocusableInteractiveControl requires either child or builder.',
       );

  /// Standard hover/focus animation duration that respects reduced motion.
  static Duration transitionDuration(
    BuildContext context, {
    Duration normal = const Duration(milliseconds: 140),
  }) {
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return reduceMotion ? Duration.zero : normal;
  }

  /// Builds the standard `2px` inner focus ring [BoxDecoration].
  static BoxDecoration focusRingDecoration(
    BuildContext context, {
    BorderRadius? borderRadius,
    BoxShape shape = BoxShape.rectangle,
    Color? color,
  }) {
    final ringColor = color ?? context.visualTokens.borderFocus;
    return BoxDecoration(
      shape: shape,
      borderRadius: shape == BoxShape.circle
          ? null
          : (borderRadius ?? BorderRadius.circular(AppVisualTokens.radiusSm)),
      border: Border.all(
        color: ringColor,
        width: 2,
        strokeAlign: BorderSide.strokeAlignInside,
      ),
    );
  }

  @override
  State<FocusableInteractiveControl> createState() =>
      _FocusableInteractiveControlState();
}

class _FocusableInteractiveControlState
    extends State<FocusableInteractiveControl> {
  bool _hovered = false;
  bool _focused = false;

  bool get _isInteractive => widget.enabled && widget.onTap != null;

  @override
  void didUpdateWidget(covariant FocusableInteractiveControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_isInteractive) {
      if (_hovered) {
        _hovered = false;
        widget.onHoverChanged?.call(false);
      }
      if (_focused) {
        _focused = false;
        widget.onFocusChanged?.call(false);
      }
    }
  }

  void _handleHoverHighlight(bool value) {
    final next = _isInteractive && value;
    if (_hovered == next || !mounted) return;
    setState(() => _hovered = next);
    widget.onHoverChanged?.call(next);
  }

  void _handleFocusHighlight(bool value) {
    final next = _isInteractive && value;
    if (_focused == next || !mounted) return;
    setState(() => _focused = next);
    widget.onFocusChanged?.call(next);
  }

  void _handleActivate() {
    if (_isInteractive) {
      widget.onTap?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final interactive = _isInteractive;
    final hovered = interactive && _hovered;
    final focused = interactive && _focused;

    Widget content =
        widget.builder?.call(context, hovered, focused) ?? widget.child!;

    if (widget.enforceMinTargetSize && widget.minTargetSize > 0) {
      content = MinTargetBox(
        minSize: widget.minTargetSize,
        alignment: widget.targetAlignment,
        behavior: widget.behavior,
        child: content,
      );
    }

    if (focused && widget.showFocusRing) {
      content = DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: FocusableInteractiveControl.focusRingDecoration(
          context,
          borderRadius: widget.borderRadius,
          shape: widget.shape,
          color: widget.focusRingColor,
        ),
        child: content,
      );
    }

    final detector = FocusableActionDetector(
      enabled: interactive,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      mouseCursor: interactive
          ? (widget.mouseCursor ?? SystemMouseCursors.click)
          : widget.disabledMouseCursor,
      onShowFocusHighlight: _handleFocusHighlight,
      actions: interactive
          ? <Type, Action<Intent>>{
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  _handleActivate();
                  return null;
                },
              ),
              ButtonActivateIntent: CallbackAction<ButtonActivateIntent>(
                onInvoke: (_) {
                  _handleActivate();
                  return null;
                },
              ),
            }
          : const <Type, Action<Intent>>{},
      child: MouseRegion(
        opaque: false,
        onEnter: interactive ? (_) => _handleHoverHighlight(true) : null,
        onExit: interactive ? (_) => _handleHoverHighlight(false) : null,
        child: GestureDetector(
          behavior: widget.behavior,
          onTap: interactive ? widget.onTap : null,
          child: content,
        ),
      ),
    );

    return Semantics(
      container: true,
      button: widget.button,
      selected: widget.selected,
      checked: widget.checked,
      expanded: widget.expanded,
      label: widget.semanticLabel,
      hint: widget.semanticHint,
      enabled: interactive,
      onTap: interactive ? widget.onTap : null,
      excludeSemantics:
          widget.excludeSemantics ?? (widget.semanticLabel != null),
      explicitChildNodes: widget.explicitChildNodes,
      child: detector,
    );
  }
}
