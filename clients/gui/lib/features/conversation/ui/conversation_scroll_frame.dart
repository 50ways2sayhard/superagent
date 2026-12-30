import 'package:material_ui/material_ui.dart';

import '../../shell/state/shell_layout_cubit.dart';
import 'chat_scroll_coordinator.dart';
import 'conversation_minimap.dart';
import '../../../core/widgets/app_tooltip.dart';
import '../../../core/widgets/conversation_scroll_to_bottom_button.dart';

/// Shared chat viewport chrome used by main session, plan conversation, and
/// compact task dialogs: responsive horizontal margins, optional non-compact
/// [ConversationMinimap] rail, scroll/metrics fan-in into
/// [ChatScrollCoordinator], and the floating scroll-to-bottom / unread pill.
class ConversationScrollFrame extends StatelessWidget {
  /// Minimum pane width required before mounting [ConversationMinimap].
  static const double minMinimapPaneWidth = 600.0;

  /// Extra right padding reserved for the floating [ConversationMinimap] rail
  /// so turn ticks never overlap conversation content.
  static const double minimapRightGutter = 28.0;

  /// Horizontal margin framing the reading column per `DESIGN.md`:
  /// `14px` compact, `20px` medium, `24px` expanded.
  static double horizontalMarginFor(WindowSizeClass sizeClass) =>
      switch (sizeClass) {
        WindowSizeClass.compact => 14.0,
        WindowSizeClass.medium => 20.0,
        WindowSizeClass.expanded => 24.0,
      };

  /// Resolves responsive horizontal margin directly from viewport [width].
  static double horizontalMarginForWidth(double width) =>
      horizontalMarginFor(WindowSizeClass.fromWidth(width));

  final ChatScrollCoordinator? coordinator;
  final Widget? child;
  final Widget Function(BuildContext context, EdgeInsets contentPadding)?
  contentBuilder;
  final EdgeInsets verticalPadding;
  final List<MinimapTurn> minimapTurns;
  final ScrollController? minimapScrollController;
  final bool showScrollToBottom;
  final bool Function()? isMounted;

  const ConversationScrollFrame({
    super.key,
    this.coordinator,
    this.child,
    this.contentBuilder,
    this.verticalPadding = const EdgeInsets.symmetric(vertical: 16),
    this.minimapTurns = const [],
    this.minimapScrollController,
    this.showScrollToBottom = true,
    this.isMounted,
  }) : assert(
         child != null || contentBuilder != null,
         'ConversationScrollFrame requires either child or contentBuilder.',
       );

  @override
  Widget build(BuildContext context) {
    final coord = coordinator;
    Widget buildFrame(BuildContext context) {
      return LayoutBuilder(
        builder: (context, constraints) {
          final viewportWidth = MediaQuery.sizeOf(context).width;
          final sizeClass = WindowSizeClass.fromWidth(viewportWidth);
          final horizontalMargin = horizontalMarginFor(sizeClass);
          final paneWidth = constraints.maxWidth.isFinite
              ? constraints.maxWidth
              : viewportWidth;
          final showMinimap =
              minimapTurns.length >= 2 &&
              sizeClass != WindowSizeClass.compact &&
              paneWidth >= minMinimapPaneWidth;
          final contentPadding = EdgeInsets.fromLTRB(
            horizontalMargin,
            verticalPadding.top,
            showMinimap
                ? horizontalMargin + minimapRightGutter
                : horizontalMargin,
            verticalPadding.bottom,
          );
          final body = contentBuilder != null
              ? contentBuilder!(context, contentPadding)
              : child!;

          final Widget scrollBody = coord == null
              ? body
              : NotificationListener<ScrollMetricsNotification>(
                  onNotification: (notification) {
                    if (!coord.isActiveChatScrollMetrics(notification)) {
                      return false;
                    }
                    return coord.handleScrollMetricsNotification(notification);
                  },
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (notification) =>
                        coord.handleScrollNotification(context, notification),
                    child: body,
                  ),
                );

          return Stack(
            children: [
              scrollBody,
              if (showMinimap)
                Positioned(
                  right: 14,
                  top: 24,
                  bottom: 64,
                  child: Center(
                    child: ConversationMinimap(
                      turns: minimapTurns,
                      scrollController: minimapScrollController,
                      maxPreviewWidth: ConversationMinimap.previewCardWidthFor(
                        paneWidth,
                      ),
                    ),
                  ),
                ),
              if (coord != null &&
                  showScrollToBottom &&
                  coord.showScrollToBottom)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 12,
                  child: Center(
                    child: AppTooltip(
                      message: coord.unreadNewCount > 0
                          ? '查看 ${coord.unreadNewCount} 条新通知'
                          : (coord.hasUnreadBelow ? '有新回复' : '回到底部'),
                      child: ConversationScrollToBottomButton(
                        key: const Key('shell.scrollToBottomPill'),
                        unread: coord.hasUnreadBelow,
                        unreadCount: coord.unreadNewCount,
                        onTap: () => coord.scrollToBottomNow(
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

    if (coord == null) {
      return buildFrame(context);
    }
    return ListenableBuilder(
      listenable: coord,
      builder: (context, _) => buildFrame(context),
    );
  }
}
