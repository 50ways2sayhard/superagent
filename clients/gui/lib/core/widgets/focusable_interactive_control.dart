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
  final GestureTapUpCallback? onTapUp;
  final GestureDragStartCallback? onVerticalDragStart;
  final GestureDragUpdateCallback? onVerticalDragUpdate;
  final GestureDragEndCallback? onVerticalDragEnd;
  final GestureDragCancelCallback? onVerticalDragCancel;
  final Map<ShortcutActivator, Intent>? shortcuts;
  final Map<Type, Action<Intent>>? actions;
  final bool enabled;
  final bool focusableWhenReadOnly;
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
    this.onTapUp,
    this.onVerticalDragStart,
    this.onVerticalDragUpdate,
    this.onVerticalDragEnd,
    this.onVerticalDragCancel,
    this.shortcuts,
    this.actions,
    this.enabled = true,
    this.focusableWhenReadOnly = false,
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

  bool get _canActivate => widget.enabled && widget.onTap != null;

  bool get _canTapPointer =>
      widget.enabled && (widget.onTap != null || widget.onTapUp != null);

  bool get _canFocusOrHover =>
      widget.enabled &&
      (widget.onTap != null ||
          widget.onTapUp != null ||
          widget.onVerticalDragUpdate != null ||
          widget.focusableWhenReadOnly);

  @override
  void didUpdateWidget(covariant FocusableInteractiveControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_canFocusOrHover) {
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
    final next = _canFocusOrHover && value;
    if (_hovered == next || !mounted) return;
    setState(() => _hovered = next);
    widget.onHoverChanged?.call(next);
  }

  void _handleFocusHighlight(bool value) {
    final next = _canFocusOrHover && value;
    if (_focused == next || !mounted) return;
    setState(() => _focused = next);
    widget.onFocusChanged?.call(next);
  }

  void _handleActivate() {
    if (_canActivate) {
      widget.onTap?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final canActivate = _canActivate;
    final canFocusOrHover = _canFocusOrHover;
    final hovered = canFocusOrHover && _hovered;
    final focused = canFocusOrHover && _focused;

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

    final resolvedActions = <Type, Action<Intent>>{
      if (canActivate) ...<Type, Action<Intent>>{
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
      },
      if (canFocusOrHover && widget.actions != null) ...widget.actions!,
    };

    final detector = FocusableActionDetector(
      enabled: canFocusOrHover,
      focusNode: widget.focusNode,
      autofocus: widget.autofocus,
      mouseCursor: _canTapPointer
          ? (widget.mouseCursor ?? SystemMouseCursors.click)
          : (widget.mouseCursor ?? widget.disabledMouseCursor),
      onShowFocusHighlight: _handleFocusHighlight,
      shortcuts: canFocusOrHover ? widget.shortcuts : null,
      actions: resolvedActions,
      child: MouseRegion(
        opaque: false,
        onEnter: canFocusOrHover ? (_) => _handleHoverHighlight(true) : null,
        onExit: canFocusOrHover ? (_) => _handleHoverHighlight(false) : null,
        child: GestureDetector(
          behavior: widget.behavior,
          onTap: canActivate ? widget.onTap : null,
          onTapUp: widget.enabled ? widget.onTapUp : null,
          onVerticalDragStart: widget.enabled
              ? widget.onVerticalDragStart
              : null,
          onVerticalDragUpdate: widget.enabled
              ? widget.onVerticalDragUpdate
              : null,
          onVerticalDragEnd: widget.enabled ? widget.onVerticalDragEnd : null,
          onVerticalDragCancel: widget.enabled
              ? widget.onVerticalDragCancel
              : null,
          child: widget.button
              ? SelectionContainer.disabled(child: content)
              : content,
        ),
      ),
    );

    final isReadOnlyFocusable = !canActivate && canFocusOrHover;

    return Semantics(
      container: true,
      button: isReadOnlyFocusable ? false : widget.button,
      focusable: canFocusOrHover ? true : null,
      focused: canFocusOrHover ? focused : null,
      selected: widget.selected,
      checked: widget.checked,
      expanded: widget.expanded,
      label: widget.semanticLabel,
      hint: widget.semanticHint,
      enabled: canActivate ? true : (canFocusOrHover ? null : false),
      onTap: canActivate ? widget.onTap : null,
      excludeSemantics:
          widget.excludeSemantics ?? (widget.semanticLabel != null),
      explicitChildNodes: widget.explicitChildNodes,
      child: detector,
    );
  }
}
