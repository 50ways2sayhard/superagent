import 'package:material_ui/material_ui.dart';

import 'chat_scroll_coordinator.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/conversation_scroll_to_bottom_button.dart';

/// Shared chat viewport chrome used by main session, plan conversation, and
/// compact task dialogs: scroll/metrics fan-in into [ChatScrollCoordinator]
/// plus the floating scroll-to-bottom / unread pill.
class ConversationScrollFrame extends StatelessWidget {
  final ChatScrollCoordinator coordinator;
  final Widget child;
  final bool showScrollToBottom;
  final bool Function()? isMounted;

  const ConversationScrollFrame({
    super.key,
    required this.coordinator,
    required this.child,
    this.showScrollToBottom = true,
    this.isMounted,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: coordinator,
      builder: (context, _) {
        return Stack(
          children: [
            NotificationListener<ScrollMetricsNotification>(
              onNotification: (notification) {
                if (!coordinator.isActiveChatScrollMetrics(notification)) {
                  return false;
                }
                return coordinator.handleScrollMetricsNotification(
                  notification,
                );
              },
              child: NotificationListener<ScrollNotification>(
                onNotification: (notification) =>
                    coordinator.handleScrollNotification(context, notification),
                child: child,
              ),
            ),
            if (showScrollToBottom && coordinator.showScrollToBottom)
              Positioned(
                left: 0,
                right: 0,
                bottom: 12,
                child: Center(
                  child: AppTooltip(
                    message: coordinator.unreadNewCount > 0
                        ? '查看 ${coordinator.unreadNewCount} 条新通知'
                        : (coordinator.hasUnreadBelow ? '有新回复' : '回到底部'),
                    child: ConversationScrollToBottomButton(
                      key: const Key('shell.scrollToBottomPill'),
                      unread: coordinator.hasUnreadBelow,
                      unreadCount: coordinator.unreadNewCount,
                      onTap: () => coordinator.scrollToBottomNow(
                        isMounted: isMounted ?? () => context.mounted,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
