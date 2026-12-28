import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../state/ticket_detail_bloc.dart';

/// Opens [ticketId] inside the unified Work stage's inline Ticket Detail
/// Inspector without taking over the main chat session or disturbing the
/// Right Dock developer tools (Files / Terminal).
void openTicketInRightPanel(
  BuildContext context,
  String ticketId, {
  InspectorTab tab = InspectorTab.tasks,
}) {
  final detailBloc = context.read<TicketDetailBloc?>();
  if (detailBloc == null) return;
  final layoutCubit = context.read<ShellLayoutCubit?>();
  detailBloc.add(TicketPanelOpened(ticketId));
  if (layoutCubit != null) {
    layoutCubit.selectInspectorTab(tab);
    final state = layoutCubit.state;
    final inWorkPlans =
        state.section == NavSection.work && state.boardViewMode == 'plans';
    if (inWorkPlans) {
      layoutCubit.openWork(mode: 'plans');
    } else if (state.boardViewMode == 'plans') {
      layoutCubit.openWork(mode: 'kanban');
    } else {
      layoutCubit.openWork();
    }
  }
}

/// Closes [ticket], prompting confirmation first if the ticket is currently running,
/// and shows a completion toast once closed when idle/paused.
Future<void> closeTicketWithGuard(
  BuildContext context, {
  required TicketSummary? ticket,
  required String ticketId,
  String? reason,
}) async {
  final bloc = context.read<TicketDetailBloc>();
  final toast = ActionToastScope.maybeOf(context);
  if (ticket?.phase.isWorking == true) {
    final confirmed = await showConfirmActionDialog(
      context,
      title: '确定直接结束运行中的工单？',
      description:
          '工单 $ticketId 仍在执行中，结束会直接标记为已完成并停止工作区。如果只是想先暂停执行并补充指令，请使用「停止」。',
      confirmLabel: '直接结束',
      destructive: true,
    );
    if (!confirmed) return;
  }
  bloc.add(TicketCloseRequested(ticketId: ticketId, reason: reason));
  toast?.showInfo('已结束工单 $ticketId（发送新消息可随时重开）');
}

/// Archives [ticketId] immediately and surfaces a 5-second Undo toast.
void archiveTicketWithUndo(
  BuildContext context, {
  required String ticketId,
  String? reason,
}) {
  final bloc = context.read<TicketDetailBloc>();
  final toast = ActionToastScope.maybeOf(context);
  bloc.add(TicketArchiveRequested(ticketId: ticketId, reason: reason));
  toast?.showUndo(
    message: '已归档工单 $ticketId',
    onUndo: () => bloc.add(TicketUnarchiveRequested(ticketId: ticketId)),
  );
}
