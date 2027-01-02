import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';
import 'sa_icon.dart';

/// One-click copy button matching
/// `docs/components/sacopybutton_sacommandchip.md`.
///
/// Switches icon to semantic green `check` (and label to `copiedLabel` when
/// labeled) for `1500ms` before restoring default state.
class SaCopyButton extends StatefulWidget {
  const SaCopyButton({
    this.text,
    this.textBuilder,
    this.label,
    this.copiedLabel = '已复制',
    this.semanticLabel = '复制内容',
    this.bordered = false,
    this.onCopied,
    super.key,
  }) : assert(
         text != null || textBuilder != null,
         'Either text or textBuilder must be provided.',
       );

  final String? text;
  final ValueGetter<String>? textBuilder;
  final String? label;
  final String copiedLabel;
  final String semanticLabel;
  final bool bordered;
  final VoidCallback? onCopied;

  @override
  State<SaCopyButton> createState() => _SaCopyButtonState();
}

class _SaCopyButtonState extends State<SaCopyButton> {
  final FocusNode _focusNode = FocusNode();
  Timer? _timer;
  bool _copied = false;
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

  void _handleCopy() {
    final value = widget.textBuilder?.call() ?? widget.text ?? '';
    Clipboard.setData(ClipboardData(text: value));
    widget.onCopied?.call();
    _timer?.cancel();
    setState(() => _copied = true);
    _timer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final hasLabel = widget.label != null;
    final hoverBg = t.isDark
        ? const Color(0x0FFFFFFF)
        : t.onSurface.withValues(alpha: 0.05);
    final bg = _hovered ? hoverBg : hoverBg.withValues(alpha: 0);
    final border = _focused
        ? t.primary
        : (widget.bordered
              ? (t.isDark ? t.overlayBorder : t.outlineVariant)
              : hoverBg.withValues(alpha: 0));
    final iconColor = _copied
        ? t.secondary
        : (_hovered || _focused ? t.onSurface : t.onSurfaceVariant);

    return Semantics(
      button: true,
      focusable: true,
      label: _copied
          ? widget.copiedLabel
          : (widget.label ?? widget.semanticLabel),
      child: Focus(
        focusNode: _focusNode,
        onKeyEvent: (_, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.space)) {
            _handleCopy();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            onTap: _handleCopy,
            child: AnimatedContainer(
              duration: SaMotion.navRow,
              curve: SaMotion.linear,
              width: hasLabel ? null : 28,
              height: 28,
              padding: hasLabel
                  ? const EdgeInsets.symmetric(horizontal: 10)
                  : EdgeInsets.zero,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                border: Border.all(color: border),
              ),
              alignment: Alignment.center,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SaIcon(
                    _copied ? SaIconKind.check : SaIconKind.copy,
                    size: 14,
                    color: iconColor,
                  ),
                  if (hasLabel) ...<Widget>[
                    const SizedBox(width: 6),
                    Text(
                      _copied ? widget.copiedLabel : widget.label!,
                      maxLines: 1,
                      textHeightBehavior: SaTypography.textHeightBehavior,
                      style: SaTypography.labelSm.copyWith(
                        color: _copied ? t.secondary : t.onSurface,
                        height: 1.0,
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

/// Click-to-copy inline shell command chip matching
/// `docs/components/sacopybutton_sacommandchip.md`.
class SaCommandChip extends StatefulWidget {
  const SaCommandChip({
    required this.command,
    this.prompt = r'$',
    this.onCopied,
    super.key,
  });

  final String command;
  final String prompt;
  final VoidCallback? onCopied;

  @override
  State<SaCommandChip> createState() => _SaCommandChipState();
}

class _SaCommandChipState extends State<SaCommandChip> {
  Timer? _timer;
  bool _copied = false;
  bool _hovered = false;

  void _handleCopy() {
    Clipboard.setData(ClipboardData(text: widget.command));
    widget.onCopied?.call();
    _timer?.cancel();
    setState(() => _copied = true);
    _timer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final baseBg = t.isDark ? t.surfaceContainer : t.surfaceContainerLow;
    final hoverOverlay = t.isDark
        ? const Color(0x0FFFFFFF)
        : t.onSurface.withValues(alpha: 0.05);
    final bg = _hovered ? Color.alphaBlend(hoverOverlay, baseBg) : baseBg;
    final border = t.isDark ? t.overlayBorder : t.outlineVariant;

    return Semantics(
      button: true,
      label: '复制命令 ${widget.command}',
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          onTap: _handleCopy,
          child: AnimatedContainer(
            duration: SaMotion.navRow,
            curve: SaMotion.linear,
            height: 28,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(SaTokens.radiusSm),
              border: Border.all(color: border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  widget.prompt,
                  textHeightBehavior: SaTypography.textHeightBehavior,
                  style: SaTypography.monoSm.copyWith(
                    color: t.onSurfaceVariant,
                    height: 1.0,
                  ),
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    widget.command,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textHeightBehavior: SaTypography.textHeightBehavior,
                    style: SaTypography.monoSm.copyWith(
                      color: t.onSurface,
                      height: 1.0,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SaIcon(
                  _copied ? SaIconKind.check : SaIconKind.copy,
                  size: 13,
                  color: _copied ? t.secondary : t.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
