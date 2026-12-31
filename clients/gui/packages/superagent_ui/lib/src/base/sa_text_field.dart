import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Pure `widgets.dart` form input built directly on [EditableText].
class SaTextField extends StatefulWidget {
  const SaTextField({
    this.label,
    this.hint,
    this.helperText,
    this.errorText,
    this.successText,
    this.controller,
    this.focusNode,
    this.onChanged,
    this.onSubmitted,
    this.leading,
    this.mono = false,
    this.maxLines = 1,
    this.keyboardType,
    super.key,
  });

  final String? label;
  final String? hint;
  final String? helperText;
  final String? errorText;
  final String? successText;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? leading;
  final bool mono;
  final int maxLines;
  final TextInputType? keyboardType;

  @override
  State<SaTextField> createState() => _SaTextFieldState();
}

class _SaTextFieldState extends State<SaTextField> {
  TextEditingController? _ownedController;
  FocusNode? _ownedFocusNode;
  bool _focused = false;
  bool _hovered = false;

  TextEditingController get _controller =>
      widget.controller ?? (_ownedController ??= TextEditingController());
  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChanged);
    _controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(SaTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownedFocusNode)?.removeListener(_onFocusChanged);
      _focusNode.addListener(_onFocusChanged);
      _focused = _focusNode.hasFocus;
    }
    if (oldWidget.controller != widget.controller) {
      (oldWidget.controller ?? _ownedController)?.removeListener(
        _onTextChanged,
      );
      _controller.addListener(_onTextChanged);
    }
  }

  void _onFocusChanged() {
    if (mounted) setState(() => _focused = _focusNode.hasFocus);
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChanged);
    _controller.removeListener(_onTextChanged);
    _ownedFocusNode?.dispose();
    _ownedController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final hasError = widget.errorText != null && widget.errorText!.isNotEmpty;
    final hasSuccess =
        !hasError &&
        widget.successText != null &&
        widget.successText!.isNotEmpty;

    final borderColor = hasError
        ? t.error
        : _focused
        ? t.primary
        : _hovered
        ? t.outline
        : t.outlineVariant;

    final baseStyle = (widget.mono ? SaTypography.monoMd : SaTypography.bodyMd)
        .copyWith(color: t.onSurface);
    final isEmpty = _controller.text.isEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (widget.label != null) ...<Widget>[
          Text(
            widget.label!,
            style: SaTypography.labelMd.copyWith(color: t.onSurface),
          ),
          const SizedBox(height: 4),
        ],
        MouseRegion(
          cursor: SystemMouseCursors.text,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _focusNode.requestFocus(),
            child: AnimatedContainer(
              duration: SaMotion.navRow,
              curve: SaMotion.linear,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              decoration: BoxDecoration(
                color: t.surface,
                borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                border: Border.all(color: borderColor, width: 1.0),
              ),
              child: Row(
                crossAxisAlignment: widget.maxLines > 1
                    ? CrossAxisAlignment.start
                    : CrossAxisAlignment.center,
                children: <Widget>[
                  if (widget.leading != null) ...<Widget>[
                    IconTheme(
                      data: IconThemeData(color: t.outline, size: 17),
                      child: widget.leading!,
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Stack(
                      alignment: Alignment.centerLeft,
                      children: <Widget>[
                        if (isEmpty && widget.hint != null)
                          IgnorePointer(
                            child: Text(
                              widget.hint!,
                              maxLines: widget.maxLines,
                              overflow: TextOverflow.ellipsis,
                              style: baseStyle.copyWith(color: t.outline),
                            ),
                          ),
                        EditableText(
                          controller: _controller,
                          focusNode: _focusNode,
                          style: baseStyle,
                          cursorColor: t.primary,
                          backgroundCursorColor: t.surfaceContainerHighest,
                          selectionColor: t.primary.withValues(alpha: 0.22),
                          maxLines: widget.maxLines,
                          keyboardType: widget.keyboardType,
                          onChanged: widget.onChanged,
                          onSubmitted: widget.onSubmitted,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (hasError || hasSuccess || widget.helperText != null) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            hasError
                ? widget.errorText!
                : hasSuccess
                ? widget.successText!
                : widget.helperText!,
            style: SaTypography.bodySm.copyWith(
              color: hasError
                  ? t.error
                  : hasSuccess
                  ? t.secondary
                  : t.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}
