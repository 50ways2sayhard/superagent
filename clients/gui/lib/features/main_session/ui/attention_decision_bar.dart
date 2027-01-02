import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../shell/state/shell_layout_cubit.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../../../core/widgets/editorial_card_primitives.dart';
import '../../../core/widgets/status_indicators.dart';
import '../state/main_session_bloc.dart';

import 'package:superagent_ui/superagent_ui.dart';

int? _findPendingProposalItemId(
  List<ConversationItemView> items,
  String ticketId,
) {
  final targetTicketId = ticketId.trim();
  for (var i = items.length - 1; i >= 0; i--) {
    final item = items[i];
    for (final prop in item.allProposalCards) {
      if (prop.isPending && prop.sourceTicketId?.trim() == targetTicketId) {
        return item.id;
      }
    }
  }
  return null;
}

/// Attention / 票拟批红交互栏：当 Ticket 处于 `person/*` 阶段时提示人工决断
class AttentionDecisionBar extends StatelessWidget {
  final TicketSummary ticket;

  const AttentionDecisionBar({super.key, required this.ticket});

  void _openPendingProposal(BuildContext context) {
    final layoutCubit = context.read<ShellLayoutCubit?>();
    if (layoutCubit == null) return;
    final mainSession = context.read<MainSessionBloc?>();
    final itemId = mainSession == null
        ? null
        : _findPendingProposalItemId(
            mainSession.state.conversationItems,
            ticket.id,
          );
    if (itemId != null) {
      layoutCubit.openMainSessionMessage('conv:$itemId');
    } else {
      layoutCubit.selectSection(NavSection.workbench);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isReview = ticket.phase == TicketPhase.personReview;
    final isPendingApproval = ticket.isPendingApproval;
    final isNormalReview = isReview && !isPendingApproval;
    final promptText = switch (ticket.phase) {
      TicketPhase.personReview =>
        isPendingApproval
            ? '待审批：请在主会话确认卡片中审批变更提案（确认后工单将自动结束），或在下方输入修订意见继续调整'
            : '待你决定 (${ticket.phase.label})：可在下方输入修订意见继续跟进，或验收通过并关闭工单',
      TicketPhase.personAnswer =>
        ticket.isStopped
            ? '任务已停止：可在下方输入新指令继续执行，或直接结束/归档工单'
            : '待你决定 (${ticket.phase.label})：Agent 正在等待你的回答，请在下方输入框直接回复',
      _ => '待你决定 (${ticket.phase.label})：请在下方输入处理指令继续会话，或结束当前工单',
    };

    return EditorialCardSurface(
      cardKey: const Key('shell.attentionCard'),
      variant: EditorialCardVariant.elevated,
      radius: 14.0,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrow = constraints.maxWidth < 460;
          final actions = Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (isPendingApproval)
                SaButton.custom(
                  key: const Key('shell.attentionOpenProposalButton'),
                  variant: SaButtonVariant.primary,
                  size: SaButtonSize.xs,
                  mainAxisSize: MainAxisSize.min,
                  onPressed: () => _openPendingProposal(context),
                  child: const Text('前往主会话审批'),
                ),
              SaButton.custom(
                key: const Key('shell.attentionApproveButton'),
                variant: isNormalReview
                    ? SaButtonVariant.primary
                    : SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: () => closeTicketWithGuard(
                  context,
                  ticket: ticket,
                  ticketId: ticket.id,
                  reason: isNormalReview ? 'approved' : 'closed',
                ),
                child: Text(
                  isPendingApproval ? '直接结束' : (isReview ? '验收通过并结束' : '结束工单'),
                ),
              ),
              SaButton.custom(
                key: const Key('shell.attentionArchiveButton'),
                variant: SaButtonVariant.outline,
                size: SaButtonSize.xs,
                mainAxisSize: MainAxisSize.min,
                onPressed: () => archiveTicketWithUndo(
                  context,
                  ticket: ticket,
                  ticketId: ticket.id,
                  reason: isNormalReview ? 'approved' : 'closed',
                ),
                child: const Text('归档'),
              ),
            ],
          );
          final messageRow = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: StatusIcon(tone: StatusTone.attention, size: 15),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  promptText,
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: tokens.textPrimary,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          );
          if (isNarrow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [messageRow, const SizedBox(height: 8), actions],
            );
          }
          return Row(
            children: [
              Expanded(child: messageRow),
              const SizedBox(width: 10),
              actions,
            ],
          );
        },
      ),
    );
  }
}
