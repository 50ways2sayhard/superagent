import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../../shell/state/right_dock_cubit.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../state/ticket_detail_bloc.dart';

/// Opens [ticketId] inside the unified Right Dock's `ticket` tab (or opens
/// the Dock's on-demand `context` tab when [tab] is [InspectorTab.context])
/// without taking over the main chat session or stacking nested sidebars.
void openTicketInRightPanel(
  BuildContext context,
  String ticketId, {
  InspectorTab tab = InspectorTab.tasks,
}) {
  final detailBloc = context.read<TicketDetailBloc?>();
  if (detailBloc == null) return;
  final layoutCubit = context.read<ShellLayoutCubit?>();
  final dockCubit = context.read<RightDockCubit?>();
  detailBloc.add(TicketPanelOpened(ticketId));
  final sizeClass = WindowSizeClass.fromWidth(MediaQuery.sizeOf(context).width);
  if (tab == InspectorTab.context) {
    dockCubit?.openTicketTab(ticketId, activate: false);
    dockCubit?.openContextTab();
  } else {
    dockCubit?.openTicketTab(ticketId, activate: true);
    layoutCubit?.selectInspectorTab(tab);
  }
  layoutCubit?.openInspector(sizeClass: sizeClass);
}

/// Closes [ticket], prompting confirmation first if the ticket is currently
/// running or has a pending control proposal awaiting approval.
/// Confirmation or error toasts are emitted once [TicketDetailBloc] confirms the
/// Hub outcome via [TicketActionOutcomeListener].
Future<void> closeTicketWithGuard(
  BuildContext context, {
  required TicketSummary? ticket,
  required String ticketId,
  String? reason,
}) async {
  final bloc = context.read<TicketDetailBloc>();
  if (ticket?.phase.isInProgress == true) {
    final confirmed = await showConfirmActionDialog(
      context,
      title: '确定直接结束运行中的工单？',
      description:
          '工单 $ticketId 仍在执行中，结束会直接标记为已完成并停止工作区。如果只是想先暂停执行并补充指令，请使用「停止」。',
      confirmLabel: '直接结束',
      destructive: true,
    );
    if (!confirmed || bloc.isClosed) return;
  } else if (ticket?.isPendingApproval == true) {
    final confirmed = await showConfirmActionDialog(
      context,
      title: '确定直接结束待审批工单？',
      description:
          '工单 $ticketId 仍有未审批的变更提案，直接结束不会审批或执行该提案。如需执行变更，请先前往主会话确认卡片审批。',
      confirmLabel: '直接结束',
      destructive: true,
    );
    if (!confirmed || bloc.isClosed) return;
  }
  bloc.add(TicketCloseRequested(ticketId: ticketId, reason: reason));
}

/// Dispatches [TicketArchiveRequested] for [ticketId], prompting confirmation
/// first if [ticket] has a pending control proposal awaiting approval.
/// The 5-second Undo toast or error toast is emitted once [TicketDetailBloc]
/// confirms the Hub outcome via [TicketActionOutcomeListener].
Future<void> archiveTicketWithUndo(
  BuildContext context, {
  TicketSummary? ticket,
  required String ticketId,
  String? reason,
}) async {
  final bloc = context.read<TicketDetailBloc>();
  if (ticket?.isPendingApproval == true) {
    final confirmed = await showConfirmActionDialog(
      context,
      title: '确定直接归档待审批工单？',
      description: '工单 $ticketId 仍有未审批的变更提案，归档不会审批或执行该提案。如需执行变更，请先前往主会话确认卡片审批。',
      confirmLabel: '直接归档',
      destructive: true,
    );
    if (!confirmed || bloc.isClosed) return;
  }
  bloc.add(TicketArchiveRequested(ticketId: ticketId, reason: reason));
}

/// Mounts a [BlocListener] inside [ActionToastHost] that surfaces confirmed
/// ticket close, archive, and unarchive outcomes regardless of which stage is open.
class TicketActionOutcomeListener extends StatelessWidget {
  final Widget child;

  const TicketActionOutcomeListener({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return BlocListener<TicketDetailBloc, TicketDetailState>(
      listenWhen: (prev, next) =>
          prev.actionOutcomeNonce != next.actionOutcomeNonce &&
          next.lastActionOutcome != null,
      listener: (context, detail) {
        final outcome = detail.lastActionOutcome;
        if (outcome == null) return;
        final toast = ActionToastScope.maybeOf(context);
        if (toast == null) return;
        if (!outcome.succeeded) {
          toast.showError(outcome.errorMessage ?? '操作失败');
          return;
        }
        switch (outcome.kind) {
          case TicketActionKind.close:
            toast.showInfo('已结束工单 ${outcome.ticketId}（发送新消息可随时重开）');
          case TicketActionKind.archive:
            final bloc = context.read<TicketDetailBloc>();
            toast.showUndo(
              message: '已归档工单 ${outcome.ticketId}',
              onUndo: () => bloc.add(
                TicketUnarchiveRequested(ticketId: outcome.ticketId),
              ),
            );
          case TicketActionKind.unarchive:
            toast.showInfo('已取消归档工单 ${outcome.ticketId}');
          case TicketActionKind.rewind:
            toast.showInfo('已回退工单 ${outcome.ticketId} 工作区（已自动保存回退前备份检查点）');
          case TicketActionKind.branch:
            toast.showInfo('已创建分支工单 ${outcome.ticketId}');
        }
      },
      child: child,
    );
  }
}
