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
  const SaCheckbox({
    required this.value,
    required this.onChanged,
    this.label,
    this.tristate = false,
    this.semanticLabel,
    super.key,
  });

  final bool? value;
  final ValueChanged<bool?>? onChanged;
  final String? label;
  final bool tristate;
  final String? semanticLabel;

  @override
  State<SaCheckbox> createState() => _SaCheckboxState();
}

class _SaCheckboxState extends State<SaCheckbox> {
  final FocusNode _focusNode = FocusNode();
  bool _hovered = false;
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (mounted) setState(() => _focused = _focusNode.hasFocus);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    super.dispose();
  }

  void _toggle() {
    final cb = widget.onChanged;
    if (cb == null) return;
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
    final enabled = widget.onChanged != null;
    final checked = widget.value == true;
    final indeterminate = widget.value == null;
    final filled = checked || indeterminate;

    final bg = filled ? t.primary : t.surface;
    final borderColor = filled
        ? t.primary
        : (_hovered || _focused
              ? t.onSurface
              : (t.isDark ? const Color(0x4DFFFFFF) : t.outline));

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
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  AnimatedContainer(
                    duration: SaMotion.navRow,
                    curve: SaMotion.linear,
                    width: 16,
                    height: 16,
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: BorderRadius.circular(SaTokens.radiusXs),
                      border: Border.all(color: borderColor),
                    ),
                    alignment: Alignment.center,
                    child: filled
                        ? SaIcon(
                            indeterminate ? SaIconKind.minus : SaIconKind.check,
                            size: 12,
                            color: t.onPrimary,
                          )
                        : null,
                  ),
                  if (widget.label != null) ...<Widget>[
                    const SizedBox(width: SaTokens.spaceSm),
                    Flexible(
                      child: Text(
                        widget.label!,
                        textHeightBehavior: SaTypography.textHeightBehavior,
                        style: SaTypography.bodySm.copyWith(color: t.onSurface),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
