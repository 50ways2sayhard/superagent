import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Monochrome tri-state checkbox matching `docs/components/sacheckbox.md`.
///
/// Supports unchecked (`false`), checked (`true`), and indeterminate (`null`
/// when [tristate] is true), keyboard `Space` activation, and `140ms linear`
/// state transitions.
class SaCheckbox extends StatefulWidget {
  /// Visual width and height of the checkbox indicator box.
  static const double boxSize = 16.0;

  /// Default vertical padding applied inside the hit area so single-line
  /// desktop checkboxes meet [SaTokens.minTargetSize] (24px, WCAG 2.2 SC 2.5.8)
  /// while keeping the visual box at [boxSize].
  static const double defaultVerticalPadding = SaTokens.minTargetSize > boxSize
      ? (SaTokens.minTargetSize - boxSize) / 2
      : 0.0;

  const SaCheckbox({
    required this.value,
    required this.onChanged,
    this.label,
    this.labelWidget,
    this.descriptionWidget,
    this.tristate = false,
    this.enabled = true,
    this.semanticLabel,
    this.focusNode,
    this.padding,
    super.key,
  });

  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final String? label;
  final Widget? labelWidget;
  final Widget? descriptionWidget;
  final bool tristate;
  final bool enabled;
  final String? semanticLabel;
  final FocusNode? focusNode;

  /// Padding inside the interactive hit target around the checkbox row.
  ///
  /// Defaults to `EdgeInsets.symmetric(vertical: defaultVerticalPadding)`
  /// (4.0px top and bottom) so single-line checkboxes reach at least 24.0px
  /// hit height. Pass [EdgeInsets.zero] for compact non-interactive inline
  /// indicators such as read-only markdown task list markers.
  final EdgeInsetsGeometry? padding;

  @override
  State<SaCheckbox> createState() => _SaCheckboxState();
}

class _SaCheckboxState extends State<SaCheckbox> {
  FocusNode? _ownedFocusNode;
  bool _hovered = false;
  bool _focused = false;

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(SaCheckbox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownedFocusNode)?.removeListener(_onFocusChange);
      if (widget.focusNode != null) {
        _ownedFocusNode?.dispose();
        _ownedFocusNode = null;
      }
      _focusNode.addListener(_onFocusChange);
      _focused = _focusNode.hasFocus;
    }
  }

  void _onFocusChange() {
    if (mounted) setState(() => _focused = _focusNode.hasFocus);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _ownedFocusNode?.dispose();
    super.dispose();
  }

  void _toggle() {
    final cb = widget.onChanged;
    if (!widget.enabled || cb == null) return;
    if (widget.tristate) {
      final next = switch (widget.value) {
        false => true,
        true => null,
        null => false,
      };
      cb(next);
    } else {
      cb(!(widget.value ?? false));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final enabled = widget.enabled && widget.onChanged != null;
    final checked = widget.value == true;
    final indeterminate = widget.value == null;
    final filled = checked || indeterminate;

    final bg = filled ? t.primary : t.surface;
    final borderColor = filled
        ? t.primary
        : (_hovered || _focused
              ? t.onSurface
              : (t.isDark ? const Color(0x4DFFFFFF) : t.outline));
    final hasText =
        widget.label != null ||
        widget.labelWidget != null ||
        widget.descriptionWidget != null;

    final effectivePadding =
        widget.padding ??
        const EdgeInsets.symmetric(vertical: SaCheckbox.defaultVerticalPadding);

    return Semantics(
      checked: widget.value,
      mixed: indeterminate,
      enabled: enabled,
      label: widget.semanticLabel ?? widget.label,
      child: Opacity(
        opacity: enabled ? 1.0 : SaTokens.opacityDisabled,
        child: Focus(
          focusNode: _focusNode,
          canRequestFocus: enabled,
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent &&
                event.logicalKey == LogicalKeyboardKey.space) {
              _toggle();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: MouseRegion(
            cursor: enabled
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            onEnter: enabled ? (_) => setState(() => _hovered = true) : null,
            onExit: enabled ? (_) => setState(() => _hovered = false) : null,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: enabled ? _toggle : null,
              child: Padding(
                padding: effectivePadding,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: widget.descriptionWidget != null
                      ? CrossAxisAlignment.start
                      : CrossAxisAlignment.center,
                  children: <Widget>[
                    Padding(
                      padding: EdgeInsets.only(
                        top: widget.descriptionWidget != null ? 2 : 0,
                      ),
                      child: AnimatedContainer(
                        duration: SaMotion.navRow,
                        curve: SaMotion.linear,
                        width: SaCheckbox.boxSize,
                        height: SaCheckbox.boxSize,
                        decoration: BoxDecoration(
                          color: bg,
                          borderRadius: BorderRadius.circular(
                            SaTokens.radiusXs,
                          ),
                          border: Border.all(color: borderColor),
                        ),
                        alignment: Alignment.center,
                        child: filled
                            ? SaIcon(
                                indeterminate
                                    ? SaIconKind.minus
                                    : SaIconKind.check,
                                size: 12,
                                color: t.onPrimary,
                              )
                            : null,
                      ),
                    ),
                    if (hasText) ...<Widget>[
                      const SizedBox(width: SaTokens.spaceSm),
                      Flexible(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            if (widget.labelWidget != null)
                              DefaultTextStyle.merge(
                                style: SaTypography.bodySm.copyWith(
                                  color: t.onSurface,
                                ),
                                child: widget.labelWidget!,
                              )
                            else if (widget.label != null)
                              Text(
                                widget.label!,
                                textHeightBehavior:
                                    SaTypography.textHeightBehavior,
                                style: SaTypography.bodySm.copyWith(
                                  color: t.onSurface,
                                ),
                              ),
                            if (widget.descriptionWidget != null) ...<Widget>[
                              const SizedBox(height: 2),
                              DefaultTextStyle.merge(
                                style: SaTypography.labelSm.copyWith(
                                  color: t.onSurfaceVariant,
                                  fontWeight: SaTypography.weightRegular,
                                ),
                                child: widget.descriptionWidget!,
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
