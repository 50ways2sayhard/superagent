import 'package:flutter/widgets.dart';

import '../../../core/models/composer_reply_target.dart';
import '../../../core/widgets/async_state_widgets.dart';
import '../../../core/widgets/quote_intent_scope.dart';
import 'chat_scroll_coordinator.dart';
import 'conversation_scroll_frame.dart';
import 'lazy_conversation_list.dart';

/// Unified conversation viewport container shared across standalone chat panes
/// (Right Panel Task Detail, Plan Conversation Tab, and future consumers):
/// wires [ConversationScrollFrame], [QuoteIntentScope], initial loading gate,
/// and [LazyConversationList] over one consistent [ChatScrollCoordinator] slot.
class ConversationPane<T> extends StatelessWidget {
  final ChatScrollCoordinator coordinator;
  final String slotId;
  final Key listKey;
  final List<T> items;
  final int Function(T item) sortKeyOf;
  final Widget Function(BuildContext context, T item, int index) itemBuilder;
  final void Function(String selectedText, {ComposerReplyTarget? target})
  onQuote;
  final bool Function()? isMounted;
  final bool isLoadingInitial;
  final Widget? loadingPlaceholder;
  final Widget topHeader;
  final Widget emptyPlaceholder;
  final Widget? bottomFooter;
  final bool hasMore;
  final bool loadingMore;
  final VoidCallback? onLoadMore;
  final bool Function()? canTriggerLoadMore;
  final int remainingOlderCount;
  final double? maxContentWidth;
  final EdgeInsets padding;
  final bool showScrollToBottom;

  const ConversationPane({
    super.key,
    required this.coordinator,
    required this.slotId,
    required this.listKey,
    required this.items,
    required this.sortKeyOf,
    required this.itemBuilder,
    required this.onQuote,
    this.isMounted,
    this.isLoadingInitial = false,
    this.loadingPlaceholder,
    this.topHeader = const SizedBox.shrink(),
    required this.emptyPlaceholder,
    this.bottomFooter,
    this.hasMore = false,
    this.loadingMore = false,
    this.onLoadMore,
    this.canTriggerLoadMore,
    this.remainingOlderCount = 0,
    this.maxContentWidth,
    this.padding = const EdgeInsets.all(12),
    this.showScrollToBottom = true,
  });

  @override
  Widget build(BuildContext context) {
    return ConversationScrollFrame(
      coordinator: coordinator,
      isMounted: isMounted,
      showScrollToBottom: showScrollToBottom,
      child: QuoteIntentScope(
        handleQuote: onQuote,
        child: isLoadingInitial
            ? (loadingPlaceholder ??
                  const Center(child: AsyncLoadingIndicator(label: '正在加载会话…')))
            : ListenableBuilder(
                listenable: coordinator.highlightedMessageKeyListenable,
                builder: (ctx, _) => LazyConversationList<T>(
                  key: ValueKey<String>(slotId),
                  listKey: listKey,
                  slotId: slotId,
                  scrollController: coordinator.controllerFor(slotId),
                  measuredExtents: coordinator.measuredExtentsFor(
                    slotId,
                    MediaQuery.sizeOf(ctx).width,
                  ),
                  onUserScroll: (notification) =>
                      coordinator.handleUserScroll(ctx, notification),
                  items: items,
                  sortKeyOf: sortKeyOf,
                  itemBuilder: itemBuilder,
                  topHeader: topHeader,
                  emptyPlaceholder: emptyPlaceholder,
                  bottomFooter: bottomFooter,
                  hasMore: hasMore,
                  loadingMore: loadingMore,
                  onLoadMore: onLoadMore,
                  canTriggerLoadMore: canTriggerLoadMore ?? () => false,
                  readAnchor: () =>
                      coordinator.paginationAnchorFor(ctx, slotId),
                  writeAnchor: (anchor) =>
                      coordinator.setPaginationAnchor(ctx, slotId, anchor),
                  remainingOlderCount: remainingOlderCount,
                  visuallySettled: coordinator.isSlotVisuallySettled(
                    ctx,
                    slotId,
                  ),
                  maxContentWidth: maxContentWidth,
                  padding: padding,
                ),
              ),
      ),
    );
  }
}
