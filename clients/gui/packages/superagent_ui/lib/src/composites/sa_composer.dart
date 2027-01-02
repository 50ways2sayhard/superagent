import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../atoms/sa_quiet_tag.dart';
import '../base/sa_button.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Pure `widgets.dart` multi-line composer built directly on [EditableText].
///
/// Supports an optional scoped channel header (e.g. `@plan:plansession` +
/// project tag + isolation hint).
class SaComposer extends StatefulWidget {
  const SaComposer({
    required this.placeholder,
    required this.onSubmit,
    this.scopeLabel,
    this.projectTag,
    this.scopeHint,
    this.onScopeCleared,
    this.onAttach,
    this.onMention,
    this.sendLabel = '发送',
    this.helperHint,
    super.key,
  });

  final String placeholder;
  final ValueChanged<String> onSubmit;
  final String? scopeLabel;
  final String? projectTag;
  final String? scopeHint;
  final VoidCallback? onScopeCleared;
  final VoidCallback? onAttach;
  final VoidCallback? onMention;
  final String sendLabel;
  final String? helperHint;

  @override
  State<SaComposer> createState() => _SaComposerState();
}

class _SaComposerState extends State<SaComposer> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();
  bool _focused = false;
  bool _scopeCleared = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocusChange);
    _controller.addListener(_onTextChange);
  }

  void _onFocusChange() {
    if (mounted) setState(() => _focused = _focusNode.hasFocus);
  }

  void _onTextChange() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _controller.removeListener(_onTextChange);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _handleSubmit() {
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    widget.onSubmit(text);
    _controller.clear();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final hasScopeHeader =
        widget.scopeLabel != null ||
        widget.projectTag != null ||
        widget.scopeHint != null;

    const borderWidth = 1.0;
    final outerRadius = BorderRadius.circular(SaTokens.radiusDefault);
    final innerRadius = BorderRadius.circular(
      SaTokens.radiusDefault - borderWidth,
    );
    return Container(
      decoration: BoxDecoration(color: t.surface, borderRadius: outerRadius),
      foregroundDecoration: BoxDecoration(
        borderRadius: outerRadius,
        border: Border.all(
          color: _focused ? t.primary : t.outlineVariant,
          width: borderWidth,
        ),
      ),
      child: ClipRRect(
        borderRadius: innerRadius,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (hasScopeHeader)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: t.surfaceContainerLow,
                  border: Border(bottom: BorderSide(color: t.outlineVariant)),
                ),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: <Widget>[
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        if (widget.scopeLabel != null && !_scopeCleared)
                          Container(
                            height: 24,
                            padding: const EdgeInsets.only(left: 8, right: 4),
                            decoration: BoxDecoration(
                              color: t.surfaceContainer,
                              borderRadius: BorderRadius.circular(
                                SaTokens.radiusFull,
                              ),
                              border: Border.all(color: t.outlineVariant),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Flexible(
                                  child: Text(
                                    widget.scopeLabel!,
                                    overflow: TextOverflow.ellipsis,
                                    style: SaTypography.monoSm.copyWith(
                                      color: t.onSurface,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 2),
                                GestureDetector(
                                  onTap: () {
                                    setState(() => _scopeCleared = true);
                                    widget.onScopeCleared?.call();
                                  },
                                  child: SaIcon(
                                    SaIconKind.close,
                                    size: 13,
                                    color: t.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (widget.projectTag != null)
                          SaQuietTag(
                            label: widget.projectTag!,
                            variant: SaQuietTagVariant.muted,
                            mono: true,
                          ),
                      ],
                    ),
                    if (widget.scopeHint != null)
                      Text(
                        _scopeCleared ? '未限定频道' : widget.scopeHint!,
                        style: SaTypography.labelSm.copyWith(
                          color: t.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
            MouseRegion(
              cursor: SystemMouseCursors.text,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => _focusNode.requestFocus(),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                  child: Stack(
                    children: <Widget>[
                      if (_controller.text.isEmpty)
                        IgnorePointer(
                          child: Text(
                            widget.placeholder,
                            style: SaTypography.bodyMd.copyWith(
                              color: t.outline,
                            ),
                          ),
                        ),
                      EditableText(
                        controller: _controller,
                        focusNode: _focusNode,
                        minLines: 2,
                        maxLines: 6,
                        style: SaTypography.bodyMd.copyWith(color: t.onSurface),
                        cursorColor: t.primary,
                        backgroundCursorColor: t.surfaceContainerHighest,
                        selectionColor: t.primary.withValues(alpha: 0.22),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 8, 8),
              child: Row(
                children: <Widget>[
                  if (widget.onAttach != null)
                    SaIconButton(
                      icon: const SaIcon(SaIconKind.attachFile, size: 17),
                      semanticLabel: '添加上下文附件',
                      size: 32,
                      iconSize: 17,
                      onPressed: widget.onAttach,
                    ),
                  if (widget.onMention != null)
                    SaIconButton(
                      icon: const SaIcon(SaIconKind.atSign, size: 17),
                      semanticLabel: '提及执行代理',
                      size: 32,
                      iconSize: 17,
                      onPressed: widget.onMention,
                    ),
                  if (widget.helperHint != null) ...<Widget>[
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        widget.helperHint!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SaTypography.monoSm.copyWith(color: t.outline),
                      ),
                    ),
                  ] else
                    const Spacer(),
                  SaButton(
                    label: widget.sendLabel,
                    size: SaButtonSize.sm,
                    trailing: const SaIcon(SaIconKind.arrowUp, size: 15),
                    onPressed: _handleSubmit,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
