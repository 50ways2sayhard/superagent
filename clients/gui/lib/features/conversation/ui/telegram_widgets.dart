import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/role_avatar.dart';
import '../../../core/theme/app_visual_tokens.dart';

class TelegramReactionPill extends StatelessWidget {
  final String roleLabel;
  final String? avatar;
  final Key? pillKey;

  const TelegramReactionPill({
    super.key,
    this.pillKey,
    required this.roleLabel,
    this.avatar,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final trimmedAvatar = avatar?.trim() ?? '';
    final isImage = isImageAvatarUrl(trimmedAvatar);
    final emojiPrefix = !isImage && trimmedAvatar.isNotEmpty
        ? trimmedAvatar
        : '🫡';
    final tokens = context.visualTokens;
    final labelColor = tokens.textPrimary;
    final labelStyle = theme.typography.body.xs.copyWith(
      fontSize: 11,
      color: labelColor,
      fontWeight: FontWeight.w500,
      height: 1.2,
    );
    return Container(
      key: pillKey,
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: tokens.selectionHighlight,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
      ),
      child: isImage
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                RoleAvatar(
                  roleName: roleLabel,
                  avatar: trimmedAvatar,
                  size: 14,
                ),
                const SizedBox(width: 4),
                Text(roleLabel, style: labelStyle),
              ],
            )
          : Text('$emojiPrefix $roleLabel', style: labelStyle),
    );
  }
}

/// Strips common Markdown syntax tokens and joins non-empty lines with ` · `
/// so quote previews stay crisp without gluing headings onto sentences.
String stripMarkdownForPreview(String raw) {
  var text = raw.replaceAll(RegExp(r'```[^\n]*'), ' ');
  text = text.replaceAllMapped(
    RegExp(r'!\[([^\]]*)\]\([^\)]+\)'),
    (m) => m.group(1) ?? '',
  );
  text = text.replaceAllMapped(
    RegExp(r'\[([^\]]+)\]\([^\)]+\)'),
    (m) => m.group(1) ?? '',
  );
  text = text.replaceAllMapped(RegExp(r'`([^`]+)`'), (m) => m.group(1) ?? '');
  text = text.replaceAll('`', '');
  text = text.replaceAll(
    RegExp(r'^\s{0,3}(?:#{1,6}\s+|>\s*|[-*+•]\s+)', multiLine: true),
    '',
  );
  text = text.replaceAll(RegExp(r'(\*\*|__|~~)'), '');
  final lines = text
      .split('\n')
      .map((line) => line.replaceAll(RegExp(r'\s+'), ' ').trim())
      .where((line) => line.isNotEmpty);
  return lines.join(' · ');
}

/// Telegram-style clickable quote block inside a role reply pointing back to
/// the originating user message.
class TelegramReplyQuote extends StatefulWidget {
  final Key? quoteKey;
  final String author;
  final String preview;
  final VoidCallback? onTap;
  final bool expandWidth;

  const TelegramReplyQuote({
    super.key,
    this.quoteKey,
    required this.author,
    required this.preview,
    this.onTap,
    this.expandWidth = false,
  });

  @override
  State<TelegramReplyQuote> createState() => _TelegramReplyQuoteState();
}

class _TelegramReplyQuoteState extends State<TelegramReplyQuote> {
  bool _hovered = false;

  void _setHovered(bool next) {
    if (_hovered == next || !mounted) return;
    setState(() => _hovered = next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final clickable = widget.onTap != null;
    final activeHover = clickable && _hovered;
    final singleLine = stripMarkdownForPreview(widget.preview);
    final textWidget = Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '${widget.author}\n',
            style: theme.typography.body.xs.copyWith(
              fontWeight: FontWeight.w600,
              color: context.visualTokens.textPrimary,
              height: 1.45,
            ),
          ),
          TextSpan(
            text: singleLine,
            style: theme.typography.body.xs.copyWith(
              color: theme.colors.mutedForeground,
              height: 1.38,
            ),
          ),
        ],
      ),
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
    );

    const quoteRadius = BorderRadius.only(
      topLeft: Radius.circular(AppVisualTokens.radiusMicro),
      bottomLeft: Radius.circular(AppVisualTokens.radiusMicro),
      topRight: Radius.circular(AppVisualTokens.radiusXs),
      bottomRight: Radius.circular(AppVisualTokens.radiusXs),
    );
    return FocusableInteractiveControl(
      key: widget.quoteKey,
      enabled: clickable,
      disabledMouseCursor: SystemMouseCursors.basic,
      borderRadius: quoteRadius,
      onHoverChanged: clickable ? _setHovered : null,
      onTap: widget.onTap,
      child: AnimatedContainer(
        duration: FocusableInteractiveControl.transitionDuration(
          context,
          normal: const Duration(milliseconds: 130),
        ),
        curve: Curves.easeOut,
        padding: const EdgeInsets.fromLTRB(0, 2, 8, 2),
        decoration: BoxDecoration(
          borderRadius: quoteRadius,
          color: activeHover
              ? context.visualTokens.subtleTint
              : Colors.transparent,
        ),
        child: IntrinsicHeight(
          child: Row(
            mainAxisSize: widget.expandWidth
                ? MainAxisSize.max
                : MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedContainer(
                duration: FocusableInteractiveControl.transitionDuration(
                  context,
                  normal: const Duration(milliseconds: 130),
                ),
                width: 2.5,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(
                    AppVisualTokens.radiusMicro,
                  ),
                  color: activeHover
                      ? context.visualTokens.textSecondary
                      : context.visualTokens.borderFocus,
                ),
              ),
              const SizedBox(width: 8),
              Flexible(
                fit: widget.expandWidth ? FlexFit.tight : FlexFit.loose,
                child: textWidget,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
