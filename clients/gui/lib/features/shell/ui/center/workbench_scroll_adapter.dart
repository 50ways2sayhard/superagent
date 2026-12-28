import '../../../../core/models/hub_models.dart';
import '../../../connect/state/connection_bloc.dart';
import '../../../conversation/ui/chat_scroll_coordinator.dart';
import '../../../main_session/state/main_session_bloc.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../../tickets/state/ticket_detail_bloc.dart';
import '../../state/shell_layout_cubit.dart';

/// Adapts shell/workbench BLoC states into narrow [ChatSlotState] snapshots for
/// [ChatScrollCoordinator] so the conversation scroll engine stays BLoC-agnostic.
abstract final class WorkbenchScrollAdapter {
  static String? chatScrollSlotIdFor(
    ShellLayoutState layout,
    TicketDetailState detail,
  ) {
    if (layout.section != NavSection.workbench) return null;
    return 'shell.scroll.router';
  }

  static bool ticketDataLoaded(TicketDetailState prev, TicketDetailState next) {
    return !identical(next.inputs, prev.inputs) ||
        !identical(next.messages, prev.messages) ||
        !identical(next.activity, prev.activity);
  }

  static bool isTicketAwaitingInitialLoad(TicketDetailState detail) {
    return detail.isLoading &&
        detail.inputs.isEmpty &&
        detail.messages.isEmpty &&
        detail.activity.isEmpty;
  }

  static int activityTotalCount(Map<String, List<TicketActivity>> activities) {
    var total = 0;
    for (final list in activities.values) {
      total += list.length;
    }
    return total;
  }

  static bool chatContentChanged({
    required TicketDetailState prevDetail,
    required TicketDetailState nextDetail,
    required MainSessionState prevSession,
    required MainSessionState nextSession,
    required TicketBoardState prevBoard,
    required TicketBoardState nextBoard,
  }) {
    final tailChanged =
        nextSession.conversationCursor > prevSession.conversationCursor ||
        (nextSession.conversationItems.isNotEmpty &&
            (prevSession.conversationItems.isEmpty ||
                nextSession.conversationItems.last.id !=
                    prevSession.conversationItems.last.id));
    return tailChanged ||
        nextSession.routerHistory.length != prevSession.routerHistory.length ||
        activityTotalCount(nextBoard.activities) !=
            activityTotalCount(prevBoard.activities);
  }

  static bool _isSlotReady(
    String? slotId,
    TicketDetailState detail,
    MainSessionState session,
  ) {
    if (slotId == null) return true;
    if (slotId == 'shell.scroll.router') return session.initialLoaded;
    return true;
  }

  static ({ChatSlotState prev, ChatSlotState next}) diffSlotStates({
    required ShellLayoutState prevLayout,
    required ShellLayoutState nextLayout,
    required HubConnectionState prevConn,
    required HubConnectionState nextConn,
    required TicketBoardState prevBoard,
    required TicketBoardState nextBoard,
    required TicketDetailState prevDetail,
    required TicketDetailState nextDetail,
    required MainSessionState prevSession,
    required MainSessionState nextSession,
  }) {
    final prevSlot = chatScrollSlotIdFor(prevLayout, prevDetail);
    final nextSlot = chatScrollSlotIdFor(nextLayout, nextDetail);
    final contentChanged = chatContentChanged(
      prevDetail: prevDetail,
      nextDetail: nextDetail,
      prevSession: prevSession,
      nextSession: nextSession,
      prevBoard: prevBoard,
      nextBoard: nextBoard,
    );
    var backgroundNonPersonAdded = 0;
    var personMessageArrived = false;
    if (nextSlot == 'shell.scroll.router' &&
        prevSlot == nextSlot &&
        contentChanged &&
        prevSession.conversationItems.isNotEmpty) {
      final prevTailId = prevSession.conversationItems.last.id;
      final newItems = [
        for (final item in nextSession.conversationItems)
          if (item.id > prevTailId) item,
      ];
      final isPureBackgroundPush =
          newItems.isNotEmpty && newItems.every((item) => !item.isPerson);
      if (isPureBackgroundPush) {
        backgroundNonPersonAdded = newItems.length;
      } else {
        personMessageArrived = newItems.any((item) => item.isPerson);
      }
    }
    return (
      prev: ChatSlotState(
        slotId: prevSlot,
        dataReady: _isSlotReady(prevSlot, prevDetail, prevSession),
        isSending: prevSession.sending,
      ),
      next: ChatSlotState(
        slotId: nextSlot,
        dataReady: _isSlotReady(nextSlot, nextDetail, nextSession),
        resetSlotId: (prevSession.initialLoaded && !nextSession.initialLoaded)
            ? 'shell.scroll.router'
            : null,
        contentChanged: contentChanged,
        isSending: nextSession.sending,
        sendErrorAppeared:
            nextConn.errorMessage != prevConn.errorMessage &&
            nextConn.errorMessage != null,
        backgroundNonPersonAdded: backgroundNonPersonAdded,
        personMessageArrived: personMessageArrived,
      ),
    );
  }
}
