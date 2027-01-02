import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Visual variants for [SaButton] and [SaIconButton].
enum SaButtonVariant { primary, secondary, outline, ghost, destructive }

/// Size presets for [SaButton].
enum SaButtonSize { xs, sm, md }

/// Monochrome technical-utility button implemented purely with `widgets.dart`.
///
/// Uses same-RGB zero-alpha color starts to eliminate straight-alpha dark
/// flashes in light mode, and `120ms linear` tactile press feedback (without
/// scaling under reduced motion).
class SaButton extends StatefulWidget {
  const SaButton({
    required this.label,
    required this.onPressed,
    this.variant = SaButtonVariant.primary,
    this.size = SaButtonSize.md,
    this.leading,
    this.trailing,
    this.minWidth,
    this.mainAxisSize = MainAxisSize.min,
    this.focusNode,
    this.autofocus = false,
    this.semanticLabel,
    this.selected = false,
    this.expanded,
    super.key,
  }) : _customChild = null;

  /// Custom-content variant accepting any widget [child] (e.g. localized
  /// `Text`, badge, or compound label). When [semanticLabel] is omitted,
  /// Flutter derives the accessible name from [child].
  const SaButton.custom({
    required Widget child,
    required this.onPressed,
    this.variant = SaButtonVariant.primary,
    this.size = SaButtonSize.md,
    this.leading,
    this.trailing,
    this.minWidth,
    this.mainAxisSize = MainAxisSize.min,
    this.focusNode,
    this.autofocus = false,
    this.semanticLabel,
    this.selected = false,
    this.expanded,
    super.key,
  }) : label = '',
       _customChild = child;

  final String label;
  final Widget? _customChild;
  final VoidCallback? onPressed;
  final SaButtonVariant variant;
  final SaButtonSize size;
  final Widget? leading;
  final Widget? trailing;
  final double? minWidth;
  final MainAxisSize mainAxisSize;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? semanticLabel;
  final bool selected;
  final bool? expanded;

  @override
  State<SaButton> createState() => _SaButtonState();
}

class _SaButtonState extends State<SaButton> {
  FocusNode? _ownedFocusNode;
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void dispose() {
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  void _setPressed(bool value) {
    if (_pressed != value && mounted) {
      setState(() => _pressed = value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final enabled = widget.onPressed != null;
    final reduced = SaMotion.isReduced(context);
    final (height, hPad, iconSize, baseTextStyle) = switch (widget.size) {
      SaButtonSize.xs => (
        26.0,
        8.0,
        13.0,
        SaTypography.labelSm.copyWith(fontSize: 12),
      ),
      SaButtonSize.sm => (32.0, 10.0, 15.0, SaTypography.labelSm),
      SaButtonSize.md => (36.0, 12.0, 16.0, SaTypography.labelLg),
    };

    final pressedTint = t.onSurface.withValues(alpha: t.isDark ? 0.14 : 0.10);
    final secondaryBase = t.isDark ? t.surfaceContainer : t.surface;
    final secondaryBorder = (_pressed || widget.selected)
        ? t.outline
        : (t.isDark ? t.controlBorder : t.onSurface.withValues(alpha: 0.24));
    final (bg, fg, border) = switch (widget.variant) {
      SaButtonVariant.primary => (
        t.primary,
        t.onPrimary,
        t.primary.withValues(alpha: 0),
      ),
      SaButtonVariant.secondary => (
        (_pressed || widget.selected)
            ? Color.alphaBlend(pressedTint, secondaryBase)
            : _hovered
            ? Color.alphaBlend(t.hoverOverlay, secondaryBase)
            : secondaryBase,
        t.onSurface,
        secondaryBorder,
      ),
      SaButtonVariant.outline => (
        (_pressed || widget.selected)
            ? pressedTint
            : _hovered
            ? t.hoverOverlay
            : t.hoverOverlay.withValues(alpha: 0),
        t.onSurface,
        (_pressed || _hovered || widget.selected) ? t.outline : t.controlBorder,
      ),
      SaButtonVariant.ghost => (
        (_pressed || widget.selected)
            ? pressedTint
            : _hovered
            ? t.hoverOverlay
            : t.hoverOverlay.withValues(alpha: 0),
        (_pressed || _hovered || widget.selected)
            ? t.onSurface
            : t.onSurfaceVariant,
        t.hoverOverlay.withValues(alpha: 0),
      ),
      SaButtonVariant.destructive => (
        t.error,
        t.onError,
        t.error.withValues(alpha: 0),
      ),
    };

    final solidVariant =
        widget.variant == SaButtonVariant.primary ||
        widget.variant == SaButtonVariant.destructive;
    final effectiveOpacity = !enabled
        ? SaTokens.opacityDisabled
        : (_pressed && solidVariant
              ? 0.80
              : _hovered && solidVariant
              ? 0.90
              : 1.0);
    final scale = (enabled && _pressed && !reduced) ? 0.985 : 1.0;

    final textStyle = baseTextStyle.copyWith(color: fg, height: 1.0);
    final radius = BorderRadius.circular(SaTokens.radiusSm);

    final contentChild = widget._customChild != null
        ? widget._customChild!
        : Text(
            widget.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textHeightBehavior: SaTypography.textHeightBehavior,
          );

    return Semantics(
      button: true,
      enabled: enabled,
      selected: widget.selected ? true : null,
      expanded: widget.expanded,
      label:
          widget.semanticLabel ??
          (widget._customChild == null ? widget.label : null),
      child: Focus(
        focusNode: _focusNode,
        autofocus: widget.autofocus,
        canRequestFocus: enabled,
        onFocusChange: (focused) {
          if (_focused != focused && mounted) {
            setState(() => _focused = focused);
          }
        },
        onKeyEvent: (_, event) {
          if (!enabled) return KeyEventResult.ignored;
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.numpadEnter ||
                  event.logicalKey == LogicalKeyboardKey.space)) {
            widget.onPressed?.call();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: AnimatedScale(
          scale: scale,
          duration: reduced ? Duration.zero : SaMotion.resizeHandle,
          curve: SaMotion.linear,
          child: AnimatedOpacity(
            opacity: effectiveOpacity,
            duration: SaMotion.resizeHandle,
            curve: SaMotion.linear,
            child: MouseRegion(
              cursor: enabled
                  ? SystemMouseCursors.click
                  : SystemMouseCursors.basic,
              onEnter: enabled ? (_) => setState(() => _hovered = true) : null,
              onExit: enabled
                  ? (_) => setState(() {
                      _hovered = false;
                      _pressed = false;
                    })
                  : null,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: enabled ? (_) => _setPressed(true) : null,
                onTapUp: enabled ? (_) => _setPressed(false) : null,
                onTapCancel: enabled ? () => _setPressed(false) : null,
                onTap: widget.onPressed,
                child: SelectionContainer.disabled(
                  child: AnimatedContainer(
                    duration: _pressed
                        ? SaMotion.resizeHandle
                        : SaMotion.navRow,
                    curve: SaMotion.linear,
                    height: height,
                    constraints: BoxConstraints(
                      minWidth:
                          widget.minWidth ??
                          (widget.variant == SaButtonVariant.secondary
                              ? 72
                              : 0),
                    ),
                    padding: EdgeInsets.symmetric(horizontal: hPad),
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: radius,
                      border: Border.all(color: border),
                      boxShadow:
                          widget.variant == SaButtonVariant.secondary &&
                              !t.isDark
                          ? const <BoxShadow>[
                              BoxShadow(
                                color: Color(0x0D000000),
                                blurRadius: 2,
                                offset: Offset(0, 1),
                              ),
                            ]
                          : null,
                    ),
                    foregroundDecoration: (_focused && enabled)
                        ? BoxDecoration(
                            borderRadius: radius,
                            border: Border.all(color: t.primary),
                          )
                        : null,
                    child: IconTheme(
                      data: IconThemeData(color: fg, size: iconSize),
                      child: DefaultTextStyle.merge(
                        style: textStyle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        textHeightBehavior: SaTypography.textHeightBehavior,
                        child: Row(
                          mainAxisSize: widget.mainAxisSize,
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: <Widget>[
                            if (widget.leading != null) ...<Widget>[
                              widget.leading!,
                              const SizedBox(width: 6),
                            ],
                            contentChild,
                            if (widget.trailing != null) ...<Widget>[
                              const SizedBox(width: 6),
                              widget.trailing!,
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact square icon button (`bordered` / variant / quiet ghost).
class SaIconButton extends StatefulWidget {
  const SaIconButton({
    required this.icon,
    required this.onPressed,
    this.semanticLabel,
    this.variant = SaButtonVariant.ghost,
    this.bordered = false,
    this.size = 34,
    this.iconSize = 18,
    this.active = false,
    this.onLongPress,
    this.focusNode,
    this.autofocus = false,
    this.padding,
    this.borderRadius,
    this.constraints,
    this.expanded,
    this.showFocusRing = true,
    super.key,
  });

  final Widget icon;
  final String? semanticLabel;
  final VoidCallback? onPressed;
  final SaButtonVariant variant;
  final bool bordered;
  final double size;
  final double iconSize;
  final bool active;
  final VoidCallback? onLongPress;
  final FocusNode? focusNode;
  final bool autofocus;
  final EdgeInsetsGeometry? padding;
  final BorderRadius? borderRadius;
  final BoxConstraints? constraints;
  final bool? expanded;
  final bool showFocusRing;

  @override
  State<SaIconButton> createState() => _SaIconButtonState();
}

class _SaIconButtonState extends State<SaIconButton> {
  FocusNode? _ownedFocusNode;
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void dispose() {
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  void _setPressed(bool value) {
    if (_pressed != value && mounted) {
      setState(() => _pressed = value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final enabled = widget.onPressed != null;
    final reduced = SaMotion.isReduced(context);
    final isSolid =
        widget.variant == SaButtonVariant.primary ||
        widget.variant == SaButtonVariant.destructive;
    final isBordered =
        widget.bordered ||
        widget.variant == SaButtonVariant.outline ||
        widget.variant == SaButtonVariant.secondary;

    final pressedTint = t.onSurface.withValues(alpha: t.isDark ? 0.14 : 0.10);
    final (bg, fg, borderColor) = switch (widget.variant) {
      SaButtonVariant.primary => (
        t.primary,
        t.onPrimary,
        t.primary.withValues(alpha: 0),
      ),
      SaButtonVariant.destructive => (
        t.error,
        t.onError,
        t.error.withValues(alpha: 0),
      ),
      SaButtonVariant.secondary => (
        (widget.active || _pressed)
            ? Color.alphaBlend(
                pressedTint,
                t.isDark ? t.surfaceContainer : t.surface,
              )
            : _hovered
            ? Color.alphaBlend(
                t.hoverOverlay,
                t.isDark ? t.surfaceContainer : t.surface,
              )
            : (t.isDark ? t.surfaceContainer : t.surface),
        t.onSurface,
        (widget.active || _pressed) ? t.outline : t.controlBorder,
      ),
      SaButtonVariant.outline || SaButtonVariant.ghost => (
        (widget.active || _pressed)
            ? t.surfaceContainerHigh
            : _hovered
            ? t.surfaceContainer
            : (isBordered
                  ? t.surface
                  : t.surfaceContainer.withValues(alpha: 0)),
        (widget.active || _hovered || _pressed)
            ? t.onSurface
            : t.onSurfaceVariant,
        (widget.active || _pressed) ? t.outline : t.outlineVariant,
      ),
    };

    final effectiveOpacity = !enabled
        ? SaTokens.opacityDisabled
        : (_pressed && isSolid
              ? 0.80
              : _hovered && isSolid
              ? 0.90
              : 1.0);
    final scale = (enabled && _pressed && !reduced) ? 0.94 : 1.0;
    final radius =
        widget.borderRadius ?? BorderRadius.circular(SaTokens.radiusSm);

    return Semantics(
      button: true,
      enabled: enabled,
      selected: widget.active ? true : null,
      expanded: widget.expanded,
      label: widget.semanticLabel,
      child: Focus(
        focusNode: _focusNode,
        autofocus: widget.autofocus,
        canRequestFocus: enabled,
        onFocusChange: (focused) {
          if (_focused != focused && mounted) {
            setState(() => _focused = focused);
          }
        },
        onKeyEvent: (_, event) {
          if (!enabled) return KeyEventResult.ignored;
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.numpadEnter ||
                  event.logicalKey == LogicalKeyboardKey.space)) {
            widget.onPressed?.call();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Opacity(
          opacity: effectiveOpacity,
          child: AnimatedScale(
            scale: scale,
            duration: reduced ? Duration.zero : SaMotion.resizeHandle,
            curve: SaMotion.linear,
            child: MouseRegion(
              cursor: enabled
                  ? SystemMouseCursors.click
                  : SystemMouseCursors.basic,
              onEnter: enabled ? (_) => setState(() => _hovered = true) : null,
              onExit: enabled
                  ? (_) => setState(() {
                      _hovered = false;
                      _pressed = false;
                    })
                  : null,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: enabled ? (_) => _setPressed(true) : null,
                onTapUp: enabled ? (_) => _setPressed(false) : null,
                onTapCancel: enabled ? () => _setPressed(false) : null,
                onTap: widget.onPressed,
                onLongPress: enabled ? widget.onLongPress : null,
                child: SelectionContainer.disabled(
                  child: AnimatedContainer(
                    duration: _pressed
                        ? SaMotion.resizeHandle
                        : SaMotion.navRow,
                    curve: SaMotion.linear,
                    width: widget.constraints == null ? widget.size : null,
                    height: widget.constraints == null ? widget.size : null,
                    constraints: widget.constraints,
                    padding: widget.padding,
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: radius,
                      border: isBordered
                          ? Border.all(color: borderColor)
                          : null,
                    ),
                    foregroundDecoration:
                        (widget.showFocusRing && _focused && enabled)
                        ? BoxDecoration(
                            borderRadius: radius,
                            border: Border.all(color: t.primary),
                          )
                        : null,
                    alignment: Alignment.center,
                    child: IconTheme(
                      data: IconThemeData(color: fg, size: widget.iconSize),
                      child: ExcludeSemantics(child: widget.icon),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
