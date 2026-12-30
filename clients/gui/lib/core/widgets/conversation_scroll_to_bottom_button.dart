import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../theme/app_visual_tokens.dart';
import 'focusable_interactive_control.dart';

/// Floating scroll-to-bottom control centered above the composer: quiet
/// 34×34 circular button when scrolled up, expanding into a concise
/// `"有 N 条新通知 ↓"` pill when background tasks reply without stealing scroll.
class ConversationScrollToBottomButton extends StatelessWidget {
  final bool unread;
  final int unreadCount;
  final VoidCallback onTap;

  const ConversationScrollToBottomButton({
    super.key,
    required this.unread,
    this.unreadCount = 0,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final showCountPill = unreadCount > 0;
    return FocusableInteractiveControl(
      onTap: onTap,
      shape: showCountPill ? BoxShape.rectangle : BoxShape.circle,
      borderRadius: showCountPill
          ? BorderRadius.circular(AppVisualTokens.radiusFull)
          : null,
      semanticLabel: showCountPill ? '有 $unreadCount 条新通知，滚动到底部' : '滚动到底部',
      child: Container(
        constraints: showCountPill
            ? const BoxConstraints(minHeight: 34)
            : const BoxConstraints.tightFor(width: 34, height: 34),
        padding: showCountPill
            ? const EdgeInsets.symmetric(horizontal: 14, vertical: 6)
            : EdgeInsets.zero,
        decoration: BoxDecoration(
          shape: showCountPill ? BoxShape.rectangle : BoxShape.circle,
          borderRadius: showCountPill
              ? BorderRadius.circular(AppVisualTokens.radiusFull)
              : null,
          color: (unread || showCountPill) ? tokens.actionBg : tokens.elevated,
          border: (unread || showCountPill)
              ? null
              : Border.all(color: tokens.borderSubtle),
          boxShadow: tokens.floatingShadow,
        ),
        alignment: showCountPill ? null : Alignment.center,
        child: showCountPill
            ? Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Text(
                    '有 $unreadCount 条新通知',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: tokens.actionFg,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Icon(
                    FLucideIcons.arrowDown,
                    size: 14,
                    color: tokens.actionFg,
                  ),
                ],
              )
            : Icon(
                FLucideIcons.arrowDown,
                size: 16,
                color: unread ? tokens.actionFg : tokens.textSecondary,
              ),
      ),
    );
  }
}
