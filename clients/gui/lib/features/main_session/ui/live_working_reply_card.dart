import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../../../core/widgets/formatting.dart';
import '../../../core/widgets/role_avatar.dart';
import '../../conversation/state/conversation_timeline.dart';
import '../../conversation/ui/main_session_progress.dart';
import '../../conversation/ui/telegram_widgets.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/live_status_region.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Live reply card shown in the main session beneath an unanswered `person`
/// bubble on a working ticket (e.g., Turn 2+ follow-ups or sessions whose local
/// `routerHistory` was cleared), mirroring `RouterHistoryCard`'s reply side.
class LiveWorkingReplyCard extends StatelessWidget {
  final ConversationItemView personItem;
  final TicketSummary ticket;
  final String? roleAvatar;
  final List<TicketActivity> activities;
  final VoidCallback? onJumpToOrigin;

  const LiveWorkingReplyCard({
    super.key,
    required this.personItem,
    required this.ticket,
    this.roleAvatar,
    required this.activities,
    this.onJumpToOrigin,
  });

  @override
  Widget build(BuildContext context) {
    final isWorking = ticket.phase.isWorking;
    final assignedRole = ticket.role?.trim();
    final hasCustomRole = assignedRole != null && assignedRole.isNotEmpty;
    final responderName = hasCustomRole ? assignedRole : 'SuperAgent';
    final distinctTitle = ticket.displayTitle.trim();
    final showDistinctTitle =
        distinctTitle.isNotEmpty && distinctTitle != personItem.text.trim();
    final tokens = context.visualTokens;

    return Column(
      key: Key('shell.conversation.workingReply.${personItem.id}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: tokens.hairline, width: 1.5),
            ),
          ),
          padding: const EdgeInsets.only(left: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TelegramReplyQuote(
                quoteKey: Key(
                  'shell.conversation.workingQuote.${personItem.id}',
                ),
                author: personItem.author,
                preview: personItem.text,
                expandWidth: true,
                onTap: onJumpToOrigin,
              ),
              const SizedBox(height: 10),
              MainSessionProgressView(
                scopeKey: 'conv:${personItem.id}',
                activities: activities,
                live: isWorking,
                emptyLiveLabel: liveStatusLabel(ticket.phase),
              ),
              if (ticket.isRetrying && !isWorking) ...[
                const SizedBox(height: 8),
                _RetryNoticeRow(
                  noticeKey: Key(
                    'shell.conversation.workingRetry.${personItem.id}',
                  ),
                  retryAt: ticket.retryAt!,
                  retryAttempt: ticket.retryAttempt,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        MessageSignatureRow(
          avatar: hasCustomRole
              ? RoleAvatar(
                  roleName: responderName,
                  avatar: roleAvatar,
                  size: kConversationAvatarSize,
                )
              : const DefaultAgentAvatar(size: kConversationAvatarSize),
          speaker: responderName,
          metaItems: [
            if (showDistinctTitle)
              Text(
                distinctTitle,
                style: TextStyle(fontSize: 11.5, color: tokens.textTertiary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            if (isWorking)
              Text(
                liveStatusLabel(ticket.phase),
                style: TextStyle(fontSize: 11.5, color: tokens.textTertiary),
              ),
          ],
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (ticket.phase.isWorking)
                AppIconButton(
                  key: Key('shell.conversation.workingStop.${personItem.id}'),
                  semanticLabel: '停止执行',
                  variant: SaButtonVariant.ghost,
                  size: SaButtonSize.xs,
                  onPress: () => context.read<TicketDetailBloc>().add(
                    TicketStopRequested(ticketId: ticket.id),
                  ),
                  child: Icon(
                    LucideIcons.circleStop,
                    size: 13,
                    color: tokens.dangerText,
                  ),
                ),
              AppIconButton(
                key: Key('shell.conversation.workingClose.${personItem.id}'),
                semanticLabel: '结束工单',
                variant: SaButtonVariant.ghost,
                size: SaButtonSize.xs,
                onPress: () => closeTicketWithGuard(
                  context,
                  ticket: ticket,
                  ticketId: ticket.id,
                ),
                child: const Icon(LucideIcons.circleCheck, size: 13),
              ),
              AppIconButton(
                key: Key('shell.conversation.workingOpen.${personItem.id}'),
                semanticLabel: '查看工单详情',
                variant: SaButtonVariant.ghost,
                size: SaButtonSize.xs,
                onPress: () => openTicketInRightPanel(context, ticket.id),
                child: const Icon(LucideIcons.squareArrowOutUpRight, size: 13),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _RetryNoticeRow extends StatelessWidget {
  final Key noticeKey;
  final int retryAt;
  final int? retryAttempt;

  const _RetryNoticeRow({
    required this.noticeKey,
    required this.retryAt,
    this.retryAttempt,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final time = formatMessageTime(retryAt);
    final attemptText = retryAttempt != null
        ? '第 ${retryAttempt! + 1} 次'
        : '自动';
    final label = time != null
        ? '执行出错，等待$attemptText重试（$time）'
        : '执行出错，等待$attemptText重试';
    return Row(
      key: noticeKey,
      children: [
        Icon(LucideIcons.clock, size: 12, color: theme.colors.mutedForeground),
        const SizedBox(width: 6),
        Expanded(
          child: LiveStatusRegion(
            label: label,
            kind: LiveStatusKind.alert,
            child: Text(
              label,
              style: theme.typography.body.xs.copyWith(
                color: theme.colors.mutedForeground,
              ),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ],
    );
  }
}
