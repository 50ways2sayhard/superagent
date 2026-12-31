import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Visual variants for [SaButton].
enum SaButtonVariant { primary, secondary, ghost, destructive }

/// Size presets for [SaButton].
enum SaButtonSize { sm, md }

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
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final SaButtonVariant variant;
  final SaButtonSize size;
  final Widget? leading;
  final Widget? trailing;
  final double? minWidth;

  @override
  State<SaButton> createState() => _SaButtonState();
}

class _SaButtonState extends State<SaButton> {
  bool _hovered = false;
  bool _pressed = false;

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
    final height = widget.size == SaButtonSize.sm ? 32.0 : 36.0;
    final hPad = widget.size == SaButtonSize.sm ? 10.0 : 12.0;

    final pressedTint = t.onSurface.withValues(alpha: t.isDark ? 0.14 : 0.10);
    final secondaryBase = t.isDark ? t.surfaceContainer : t.surface;
    final secondaryBorder = _pressed
        ? t.outline
        : (t.isDark ? t.controlBorder : t.onSurface.withValues(alpha: 0.24));
    final (bg, fg, border) = switch (widget.variant) {
      SaButtonVariant.primary => (
        t.primary,
        t.onPrimary,
        t.primary.withValues(alpha: 0),
      ),
      SaButtonVariant.secondary => (
        _pressed
            ? Color.alphaBlend(pressedTint, secondaryBase)
            : _hovered
            ? Color.alphaBlend(t.hoverOverlay, secondaryBase)
            : secondaryBase,
        t.onSurface,
        secondaryBorder,
      ),
      SaButtonVariant.ghost => (
        _pressed
            ? pressedTint
            : _hovered
            ? t.hoverOverlay
            : t.hoverOverlay.withValues(alpha: 0),
        (_pressed || _hovered) ? t.onSurface : t.onSurfaceVariant,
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

    final textStyle =
        (widget.size == SaButtonSize.sm
                ? SaTypography.labelSm
                : SaTypography.labelLg)
            .copyWith(color: fg, height: 1.0);

    final iconSize = widget.size == SaButtonSize.sm ? 15.0 : 16.0;

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.label,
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
              onTapDown: enabled ? (_) => _setPressed(true) : null,
              onTapUp: enabled ? (_) => _setPressed(false) : null,
              onTapCancel: enabled ? () => _setPressed(false) : null,
              onTap: widget.onPressed,
              child: AnimatedContainer(
                duration: _pressed ? SaMotion.resizeHandle : SaMotion.navRow,
                curve: SaMotion.linear,
                height: height,
                constraints: BoxConstraints(
                  minWidth:
                      widget.minWidth ??
                      (widget.variant == SaButtonVariant.secondary ? 72 : 0),
                ),
                padding: EdgeInsets.symmetric(horizontal: hPad),
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                  border: Border.all(color: border),
                  boxShadow:
                      widget.variant == SaButtonVariant.secondary && !t.isDark
                      ? const <BoxShadow>[
                          BoxShadow(
                            color: Color(0x0D000000),
                            blurRadius: 2,
                            offset: Offset(0, 1),
                          ),
                        ]
                      : null,
                ),
                child: IconTheme(
                  data: IconThemeData(color: fg, size: iconSize),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      if (widget.leading != null) ...<Widget>[
                        widget.leading!,
                        const SizedBox(width: 6),
                      ],
                      Text(
                        widget.label,
                        maxLines: 1,
                        style: textStyle,
                        textHeightBehavior: SaTypography.textHeightBehavior,
                      ),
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
    );
  }
}

/// Compact square icon button (`bordered` or quiet ghost variant).
class SaIconButton extends StatefulWidget {
  const SaIconButton({
    required this.icon,
    required this.semanticLabel,
    required this.onPressed,
    this.bordered = false,
    this.size = 34,
    this.iconSize = 18,
    this.active = false,
    super.key,
  });

  final Widget icon;
  final String semanticLabel;
  final VoidCallback? onPressed;
  final bool bordered;
  final double size;
  final double iconSize;
  final bool active;

  @override
  State<SaIconButton> createState() => _SaIconButtonState();
}

class _SaIconButtonState extends State<SaIconButton> {
  bool _hovered = false;
  bool _pressed = false;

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
    final bg = (widget.active || _pressed)
        ? t.surfaceContainerHigh
        : _hovered
        ? t.surfaceContainer
        : (widget.bordered
              ? t.surface
              : t.surfaceContainer.withValues(alpha: 0));
    final fg = (widget.active || _hovered || _pressed)
        ? t.onSurface
        : t.onSurfaceVariant;
    final scale = (enabled && _pressed && !reduced) ? 0.94 : 1.0;

    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.semanticLabel,
      child: Opacity(
        opacity: enabled ? 1.0 : SaTokens.opacityDisabled,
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
              onTapDown: enabled ? (_) => _setPressed(true) : null,
              onTapUp: enabled ? (_) => _setPressed(false) : null,
              onTapCancel: enabled ? () => _setPressed(false) : null,
              onTap: widget.onPressed,
              child: AnimatedContainer(
                duration: _pressed ? SaMotion.resizeHandle : SaMotion.navRow,
                curve: SaMotion.linear,
                width: widget.size,
                height: widget.size,
                decoration: BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                  border: widget.bordered
                      ? Border.all(
                          color: _pressed ? t.outline : t.outlineVariant,
                        )
                      : null,
                ),
                alignment: Alignment.center,
                child: IconTheme(
                  data: IconThemeData(color: fg, size: widget.iconSize),
                  child: widget.icon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
