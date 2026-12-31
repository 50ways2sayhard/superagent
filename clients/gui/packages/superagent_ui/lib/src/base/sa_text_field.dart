import 'package:flutter/services.dart' show TextInputAction;
import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Pure `widgets.dart` form input built directly on [EditableText].
class SaTextField extends StatefulWidget {
  const SaTextField({
    this.label,
    this.labelWidget,
    this.descriptionWidget,
    this.semanticLabel,
    this.hint,
    this.helperText,
    this.errorText,
    this.successText,
    this.controller,
    this.focusNode,
    this.onChanged,
    this.onSubmitted,
    this.leading,
    this.trailing,
    this.mono = false,
    this.textStyle,
    this.enabled = true,
    this.obscureText = false,
    this.showPasswordToggle = false,
    this.clearable = false,
    this.autofocus = false,
    this.autocorrect = true,
    this.enableSuggestions = true,
    this.minLines,
    this.maxLines = 1,
    this.keyboardType,
    this.textInputAction,
    this.onTap,
    this.onTapOutside,
    this.groupId = EditableText,
    this.bare = false,
    this.contentPadding,
    super.key,
  });

  final String? label;
  final Widget? labelWidget;
  final Widget? descriptionWidget;
  final String? semanticLabel;
  final String? hint;
  final String? helperText;
  final String? errorText;
  final String? successText;
  final TextEditingController? controller;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final Widget? leading;
  final Widget? trailing;
  final bool mono;
  final TextStyle? textStyle;
  final bool enabled;
  final bool obscureText;
  final bool showPasswordToggle;
  final bool clearable;
  final bool autofocus;
  final bool autocorrect;
  final bool enableSuggestions;
  final int? minLines;
  final int? maxLines;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final VoidCallback? onTap;
  final TapRegionCallback? onTapOutside;
  final Object groupId;

  /// When `true`, renders the editable input without its own background fill
  /// or border (for embedding inside a composite container like the composer).
  final bool bare;
  final EdgeInsetsGeometry? contentPadding;

  @override
  State<SaTextField> createState() => _SaTextFieldState();
}

class _SaTextFieldState extends State<SaTextField> {
  TextEditingController? _ownedController;
  FocusNode? _ownedFocusNode;
  Offset? _tapDownPos;
  bool _focused = false;
  bool _hovered = false;
  bool _obscured = true;

  TextEditingController get _controller =>
      widget.controller ?? (_ownedController ??= TextEditingController());
  FocusNode get _focusNode =>
      widget.focusNode ?? (_ownedFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _obscured = widget.obscureText;
    _focusNode.addListener(_onFocusChanged);
    _controller.addListener(_onTextChanged);
  }

  @override
  void didUpdateWidget(SaTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.obscureText != widget.obscureText &&
        !widget.showPasswordToggle) {
      _obscured = widget.obscureText;
    }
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
        : (_focused && widget.enabled)
        ? t.primary
        : (_hovered && widget.enabled)
        ? t.outline
        : t.outlineVariant;

    final baseStyle =
        (widget.textStyle ??
                (widget.mono ? SaTypography.monoMd : SaTypography.bodyMd))
            .copyWith(color: t.onSurface);
    final isEmpty = _controller.text.isEmpty;
    final effectiveObscure = widget.showPasswordToggle
        ? _obscured
        : widget.obscureText;
    final isMultiline = (widget.maxLines == null || widget.maxLines! > 1);

    final fieldBody = Opacity(
      opacity: widget.enabled ? 1.0 : SaTokens.opacityDisabled,
      child: MouseRegion(
        cursor: widget.enabled
            ? SystemMouseCursors.text
            : SystemMouseCursors.basic,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: AnimatedContainer(
          duration: SaMotion.navRow,
          curve: SaMotion.linear,
          padding:
              widget.contentPadding ??
              const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: widget.bare
              ? null
              : BoxDecoration(
                  color: t.surface,
                  borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                  border: Border.all(color: borderColor, width: 1.0),
                ),
          child: Row(
            crossAxisAlignment: isMultiline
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
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: widget.enabled
                      ? (e) => _tapDownPos = e.position
                      : null,
                  onPointerUp: widget.enabled
                      ? (e) {
                          final down = _tapDownPos;
                          _tapDownPos = null;
                          if (down != null &&
                              (e.position - down).distance <= 18.0) {
                            _focusNode.requestFocus();
                            widget.onTap?.call();
                          }
                        }
                      : null,
                  onPointerCancel: (_) => _tapDownPos = null,
                  child: Stack(
                    alignment: isMultiline
                        ? Alignment.topLeft
                        : Alignment.centerLeft,
                    children: <Widget>[
                      if (isEmpty && widget.hint != null)
                        IgnorePointer(
                          child: Text(
                            widget.hint!,
                            maxLines: widget.maxLines,
                            overflow: widget.maxLines == null
                                ? TextOverflow.visible
                                : TextOverflow.ellipsis,
                            style: baseStyle.copyWith(color: t.outline),
                          ),
                        ),
                      Semantics(
                        textField: true,
                        enabled: widget.enabled,
                        label: widget.semanticLabel ?? widget.label,
                        child: EditableText(
                          controller: _controller,
                          focusNode: _focusNode,
                          readOnly: !widget.enabled,
                          autofocus: widget.autofocus,
                          obscureText: effectiveObscure,
                          autocorrect: widget.autocorrect,
                          enableSuggestions: widget.enableSuggestions,
                          style: baseStyle,
                          cursorColor: t.primary,
                          backgroundCursorColor: t.surfaceContainerHighest,
                          selectionColor: t.primary.withValues(alpha: 0.22),
                          minLines: widget.minLines,
                          maxLines: effectiveObscure ? 1 : widget.maxLines,
                          keyboardType: widget.keyboardType,
                          textInputAction: widget.textInputAction,
                          groupId: widget.groupId,
                          onTapOutside: widget.onTapOutside,
                          onChanged: widget.enabled ? widget.onChanged : null,
                          onSubmitted: widget.enabled
                              ? widget.onSubmitted
                              : null,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (widget.clearable && !isEmpty && widget.enabled) ...<Widget>[
                const SizedBox(width: 6),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    _controller.clear();
                    widget.onChanged?.call('');
                  },
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: SaIcon(
                      SaIconKind.close,
                      size: 14,
                      color: t.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
              if (widget.showPasswordToggle) ...<Widget>[
                const SizedBox(width: 6),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _obscured = !_obscured),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: Text(
                      _obscured ? '显示' : '隐藏',
                      style: SaTypography.labelSm.copyWith(
                        color: t.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ],
              if (widget.trailing != null) ...<Widget>[
                const SizedBox(width: 8),
                widget.trailing!,
              ],
            ],
          ),
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (widget.labelWidget != null) ...<Widget>[
          DefaultTextStyle.merge(
            style: SaTypography.labelMd.copyWith(color: t.onSurface),
            child: widget.labelWidget!,
          ),
          const SizedBox(height: 4),
        ] else if (widget.label != null) ...<Widget>[
          Text(
            widget.label!,
            style: SaTypography.labelMd.copyWith(color: t.onSurface),
          ),
          const SizedBox(height: 4),
        ],
        fieldBody,
        if (hasError ||
            hasSuccess ||
            widget.helperText != null ||
            widget.descriptionWidget != null) ...<Widget>[
          const SizedBox(height: 4),
          if (hasError || hasSuccess || widget.helperText != null)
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
            )
          else
            DefaultTextStyle.merge(
              style: SaTypography.bodySm.copyWith(
                fontSize: 11.5,
                color: t.onSurfaceVariant,
              ),
              child: widget.descriptionWidget!,
            ),
        ],
      ],
    );
  }
}
