import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Monochrome pill switch matching `docs/components/saswitch.md`.
///
/// Track `36×20px`, thumb `16×16px`, `140ms linear` transition, supports `Space`
/// and `Enter` keyboard toggles.
class SaSwitch extends StatefulWidget {
  const SaSwitch({
    required this.value,
    required this.onChanged,
    this.label,
    this.semanticLabel,
    this.enabled = true,
    this.focusNode,
    this.reducedMotionOverride,
    super.key,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;
  final String? label;
  final String? semanticLabel;
  final bool enabled;
  final FocusNode? focusNode;
  final bool? reducedMotionOverride;

  @override
  State<SaSwitch> createState() => _SaSwitchState();
}

class _SaSwitchState extends State<SaSwitch> {
  FocusNode? _ownedFocusNode;
  bool _focused = false;

  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
  }

  @override
  void didUpdateWidget(SaSwitch oldWidget) {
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
    if (widget.enabled) widget.onChanged?.call(!widget.value);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final enabled = widget.enabled && widget.onChanged != null;
    final geoDur = SaMotion.geometryDuration(
      context,
      SaMotion.navRow,
      reducedOverride: widget.reducedMotionOverride,
    );
    final trackBg = widget.value ? t.primary : t.surfaceContainerHigh;
    final trackBorder = widget.value
        ? t.primary
        : (_focused
              ? t.outline
              : (t.isDark ? t.overlayBorder : t.outlineVariant));
    final thumbBg = widget.value ? t.onPrimary : t.onSurfaceVariant;

    final toggle = AnimatedContainer(
      duration: SaMotion.navRow,
      curve: SaMotion.linear,
      width: 36,
      height: 20,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: trackBg,
        borderRadius: BorderRadius.circular(SaTokens.radiusFull),
        border: Border.all(color: trackBorder),
      ),
      child: AnimatedAlign(
        duration: geoDur,
        curve: SaMotion.linear,
        alignment: widget.value ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          width: 14,
          height: 14,
          decoration: BoxDecoration(color: thumbBg, shape: BoxShape.circle),
        ),
      ),
    );

    return Semantics(
      toggled: widget.value,
      enabled: enabled,
      label: widget.semanticLabel ?? widget.label,
      child: Opacity(
        opacity: enabled ? 1.0 : SaTokens.opacityDisabled,
        child: Focus(
          focusNode: _focusNode,
          canRequestFocus: enabled,
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent &&
                (event.logicalKey == LogicalKeyboardKey.space ||
                    event.logicalKey == LogicalKeyboardKey.enter)) {
              _toggle();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: MouseRegion(
            cursor: enabled
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: enabled ? _toggle : null,
              child: widget.label == null
                  ? toggle
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            widget.label!,
                            textHeightBehavior: SaTypography.textHeightBehavior,
                            style: SaTypography.bodySm.copyWith(
                              color: t.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: SaTokens.spaceMd),
                        toggle,
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
