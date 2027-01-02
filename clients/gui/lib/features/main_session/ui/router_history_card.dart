import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../core/theme/app_theme.dart';

import '../../../core/models/composer_reply_target.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/error_callout.dart';
import '../../../core/widgets/formatting.dart';
import '../../../core/widgets/live_status_region.dart';
import '../../connect/state/connection_bloc.dart';
import '../../conversation/state/conversation_timeline.dart';
import '../../conversation/ui/conversation_bubble.dart';
import '../../governance/state/governance_bloc.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../state/main_session_bloc.dart';
import '../state/service_notice.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// A card showing one routed ask and its outcome, mapped onto the shared
/// [ConversationBubble] renderer so live and settled turns share identical
/// reading width, Markdown rendering, and 32px turn spacing.
class RouterHistoryCard extends StatelessWidget {
  final RouterChatEntry item;
  final HubConnectionState conn;
  final GovernanceState gov;
  final TicketBoardState board;
  final MainSessionState session;
  final List<ConversationItemView>? turnRoleItems;
  final List<TicketActivity> activities;
  final bool supersededByLaterTurn;
  final bool isLatestTaskTurn;
  final String? userAuthor;
  final int? userAt;
  final Widget Function(String targetId, Widget child)? wrapTarget;
  final bool userHighlighted;
  final bool replyHighlighted;
  final String? userQuoteAuthor;
  final String? userQuotePreview;
  final VoidCallback? onUserQuoteTap;
  final VoidCallback? onJumpToOrigin;
  final List<ImageAttachmentView> userImages;
  final void Function(String responderName, String previewText)?
  onReplyToResult;

  /// Reply-target metadata for text-selection quoting inside this card,
  /// excluding `author`/`preview` which are resolved at build time from the
  /// turn data. When null, quoting falls back to bare text insertion.
  final ComposerReplyTarget? quoteTargetSeed;

  /// The turn's plan card/notice was replaced by a newer card for the same plan.
  final bool planCardSuperseded;

  const RouterHistoryCard({
    super.key,
    required this.item,
    required this.conn,
    required this.gov,
    required this.board,
    required this.session,
    this.turnRoleItems,
    this.activities = const [],
    this.supersededByLaterTurn = false,
    this.isLatestTaskTurn = true,
    this.userAuthor,
    this.userAt,
    this.wrapTarget,
    this.userHighlighted = false,
    this.replyHighlighted = false,
    this.userQuoteAuthor,
    this.userQuotePreview,
    this.onUserQuoteTap,
    this.onJumpToOrigin,
    this.userImages = const [],
    this.onReplyToResult,
    this.quoteTargetSeed,
    this.planCardSuperseded = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final matchedTicket = board.tickets
        .where((t) => t.id == item.ticketId)
        .firstOrNull;
    final phase = matchedTicket?.phase;
    final isWorking = (phase?.isWorking ?? false) && !supersededByLaterTurn;
    final isInactive = phase?.isInactive ?? false;
    final canArchive = phase?.canArchive ?? false;
    final roleItems =
        turnRoleItems ??
        (item.ticketId == null
            ? const <ConversationItemView>[]
            : session.conversationItems
                  .where((c) => c.isRole && c.ticketId == item.ticketId)
                  .toList());
    final assignedRole =
        matchedTicket?.role ??
        (roleItems.isNotEmpty ? roleItems.last.role : null);
    final hasCustomRole =
        assignedRole != null && assignedRole.trim().isNotEmpty;
    final responderName = hasCustomRole ? assignedRole.trim() : 'SuperAgent';
    final responderAvatar = hasCustomRole
        ? gov.avatarForRole(responderName)
        : null;
    final secondaryVerdicts = [
      for (final r in roleItems)
        if (r.role != null &&
            r.role != assignedRole &&
            r.verdict != null &&
            r.verdict!.isNotEmpty)
          (
            label: formatSecondaryReviewVerdict(r.role!, r.verdict!),
            danger: r.verdict == 'changes',
          ),
    ];
    final hasTicketRoleStream =
        item.ticketId != null &&
        session.conversationItems.any(
          (c) => c.isRole && c.ticketId == item.ticketId,
        );
    final fallbackPreview =
        (!hasTicketRoleStream &&
            item.replyPreview != null &&
            item.replyPreview!.isNotEmpty &&
            !isAckOrServiceNotice(item.replyPreview!, item.ticketId))
        ? item.replyPreview
        : null;
    final rawPreview = roleItems.isNotEmpty
        ? roleItems.last.text
        : fallbackPreview;
    final latestTaskCard = roleItems.isNotEmpty
        ? roleItems.last.taskCard
        : null;
    final latestPlanCard = roleItems.isNotEmpty
        ? roleItems.last.planCard
        : null;
    final latestPlanNotice = roleItems.isNotEmpty
        ? roleItems.last.planNotice
        : null;
    final latestQuestionCard = roleItems.isNotEmpty
        ? roleItems.last.questionCard
        : null;
    final hasPrimaryCard =
        latestTaskCard != null ||
        latestPlanNotice != null ||
        latestQuestionCard != null;
    final hasStructuredCard = hasPrimaryCard || latestPlanCard != null;
    final hasReply = rawPreview != null && rawPreview.isNotEmpty;
    final distinctTitle = matchedTicket?.displayTitle.trim();
    final showDistinctTitle =
        !hasStructuredCard &&
        distinctTitle != null &&
        distinctTitle.isNotEmpty &&
        distinctTitle != item.text.trim();
    final isRouting =
        item.ticketId == null && item.outcomeError == null && !hasReply;
    final progressLive = isWorking || isRouting;

    // Quoting any text inside this turn (the user ask or the agent reply)
    // replies to the turn result, matching the reply button behavior.
    final seed = quoteTargetSeed;
    final quoteTarget = seed != null && hasReply && seed.conversationId != null
        ? ComposerReplyTarget(
            conversationId: seed.conversationId,
            ticketId: seed.ticketId,
            author: responderName,
            preview: rawPreview,
            defaultFork: seed.defaultFork,
            isFork: seed.isFork,
            jumpTargetId: seed.jumpTargetId,
          )
        : null;

    final effectiveUserAuthor = userAuthor ?? conn.user?.login ?? '你';
    final effectiveUserAt = userAt ?? item.at ?? 0;
    final source = item.triggerId?.split(':').first;

    final userItem = ConversationItemView(
      id: 0,
      speaker: 'person',
      author: effectiveUserAuthor,
      source: source,
      triggerId: item.triggerId,
      text: item.text,
      at: effectiveUserAt,
      images: userImages,
    );

    final lastRoleItem = roleItems.isNotEmpty ? roleItems.last : null;
    final replyItem = ConversationItemView(
      id: lastRoleItem?.id ?? 0,
      speaker: hasCustomRole ? 'role' : 'router',
      author: hasCustomRole ? responderName : 'router',
      role: hasCustomRole ? responderName : null,
      origin: hasPrimaryCard
          ? ConversationOrigin.forwarded
          : lastRoleItem?.origin,
      originMeta: lastRoleItem?.originMeta,
      ticketId: matchedTicket?.id ?? item.ticketId,
      text: rawPreview ?? '',
      at: lastRoleItem?.at ?? 0,
      taskCard: latestTaskCard,
      planCard: latestPlanCard,
      planNotice: latestPlanNotice,
      questionCard: latestQuestionCard,
    );

    final retryAt = matchedTicket?.retryAt;
    final retryAttempt = matchedTicket?.retryAttempt;
    final showRetryNotice =
        !hasReply && !progressLive && !isInactive && retryAt != null;
    final showOutcomeError = !hasReply && item.outcomeError != null;
    final Widget? preBodySlot = (showRetryNotice || showOutcomeError)
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showRetryNotice)
                Row(
                  key: Key('shell.routerRetryNotice.${item.requestId}'),
                  children: [
                    Icon(
                      LucideIcons.clock,
                      size: 12,
                      color: tokens.textTertiary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        () {
                          final time = formatMessageTime(retryAt);
                          final attemptText = retryAttempt != null
                              ? '第 ${retryAttempt + 1} 次'
                              : '自动';
                          return time != null
                              ? '执行出错，等待$attemptText重试（$time）'
                              : '执行出错，等待$attemptText重试';
                        }(),
                        style: TextStyle(
                          fontSize: 12,
                          color: tokens.textTertiary,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              if (showRetryNotice && showOutcomeError)
                const SizedBox(height: 10),
              if (showOutcomeError)
                Row(
                  key: Key('shell.routerOutcomeError.${item.requestId}'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Icon(
                        LucideIcons.triangleAlert,
                        size: 14,
                        color: tokens.dangerText,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        item.outcomeError!,
                        style: theme.typography.body.sm.copyWith(
                          color: tokens.dangerText,
                          height: 1.45,
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          )
        : null;

    final Widget? replyFooterMeta = showDistinctTitle
        ? Text(
            distinctTitle,
            style: TextStyle(fontSize: 11.5, color: tokens.textTertiary),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          )
        : (item.outcomeError != null
              ? Text(
                  '分单失败',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: tokens.dangerText,
                    fontWeight: FontWeight.w500,
                  ),
                )
              : null);

    final ticketId = matchedTicket?.id;
    final showStopAction = ticketId != null && isWorking && isLatestTaskTurn;
    final showCloseAction = ticketId != null && !isInactive && isLatestTaskTurn;
    final showArchiveAction =
        ticketId != null && canArchive && isLatestTaskTurn;

    final userBubble = ConversationBubble(
      item: userItem,
      bubbleKey: Key('shell.routerUserMsg.${item.requestId}'),
      timeKey: Key('shell.routerUserTime.${item.requestId}'),
      copyButtonKey: Key('shell.routerUser.copy.${item.requestId}'),
      imagesKey: Key('shell.routerUserImages.${item.requestId}'),
      highlighted: userHighlighted,
      claimedRole: hasCustomRole ? responderName : null,
      claimedRoleAvatar: responderAvatar,
      reactionKey: Key('shell.routerReaction.${item.requestId}'),
      quoteKey: Key('shell.routerUserQuote.${item.requestId}'),
      quoteAuthor: userQuoteAuthor,
      quotePreview: userQuotePreview,
      onQuoteTap: onUserQuoteTap,
      personLeadingBadge: item.scope != null
          ? SaBadge.custom(
              variant: SaBadgeVariant.outline,
              child: Text(item.scope!),
            )
          : null,
      quoteTarget: quoteTarget,
    );

    final replyBubble = ConversationBubble(
      item: replyItem,
      avatar: responderAvatar,
      bubbleKey: Key('shell.routerReplyBody.${item.requestId}'),
      timeKey: Key('shell.routerReplyTime.${item.requestId}'),
      copyButtonKey: Key('shell.routerReply.copy.${item.requestId}'),
      highlighted: replyHighlighted,
      emphasizeError: item.outcomeError != null,
      wrapBody: wrapTarget == null
          ? null
          : (body) => wrapTarget!('routerReply:${item.requestId}', body),
      quoteKey: Key('shell.routerQuote.${item.requestId}'),
      quoteAuthor: effectiveUserAuthor,
      quotePreview: hasStructuredCard ? null : item.text,
      onQuoteTap: onJumpToOrigin,
      progressScopeKey: 'router:${item.requestId}',
      progressActivities: activities,
      progressLive: progressLive,
      progressEmptyLiveLabel: liveStatusLabel(phase, isRouting: isRouting),
      progressHasFinalReply: hasReply || hasStructuredCard,
      preBodySlot: preBodySlot,
      extraBadges: secondaryVerdicts,
      footerSlot: replyFooterMeta,
      planCardSuperseded: planCardSuperseded,
      quoteTarget: quoteTarget,
      compactTicketLink: ticketId != null,
      openTicketButtonKey: ticketId != null
          ? Key('shell.routerOpenTicket.$ticketId')
          : null,
      onOpenTicket: ticketId != null
          ? () => openTicketInRightPanel(context, ticketId)
          : null,
      replyButtonKey: Key('shell.routerReply.${item.requestId}'),
      onReply: (hasReply && onReplyToResult != null)
          ? () => onReplyToResult!(responderName, rawPreview)
          : null,
      stopTicketId: showStopAction ? ticketId : null,
      stopTicketButtonKey: showStopAction
          ? Key('shell.routerStopTicket.$ticketId')
          : null,
      onStopTicket: showStopAction
          ? () => context.read<TicketDetailBloc>().add(
              TicketStopRequested(ticketId: ticketId),
            )
          : null,
      closeTicketId: showCloseAction ? ticketId : null,
      closeTicketButtonKey: showCloseAction
          ? Key('shell.routerCloseTicket.$ticketId')
          : null,
      onCloseTicket: showCloseAction
          ? () => closeTicketWithGuard(
              context,
              ticket: matchedTicket,
              ticketId: ticketId,
              reason: (hasReply && !isWorking) ? 'satisfied' : null,
            )
          : null,
      archiveTicketId: showArchiveAction ? ticketId : null,
      archiveTicketButtonKey: showArchiveAction
          ? Key('shell.routerArchiveTicket.$ticketId')
          : null,
      onArchiveTicket: showArchiveAction
          ? () => archiveTicketWithUndo(
              context,
              ticket: matchedTicket,
              ticketId: ticketId,
              reason: (hasReply && !isWorking) ? 'satisfied' : null,
            )
          : null,
    );

    return Container(
      key: Key('shell.routerHistory.${item.requestId}'),
      margin: const EdgeInsets.only(bottom: 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          wrapTarget != null
              ? wrapTarget!('routerHistory:${item.requestId}', userBubble)
              : userBubble,
          const SizedBox(height: 10),
          replyBubble,
          if (!isWorking &&
              !isInactive &&
              matchedTicket != null &&
              matchedTicket.canRetry)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: ErrorCallout.custom(
                key: Key('shell.routerCard.error.${item.requestId}'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                borderRadius: AppVisualTokens.radiusMd,
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.triangleAlert,
                      size: 14,
                      color: tokens.dangerText,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Builder(
                        builder: (_) {
                          final errorMessage =
                              matchedTicket.statusDetail?.trim().isNotEmpty ==
                                  true
                              ? matchedTicket.statusDetail!
                              : '执行未完成，可点击重试';
                          return LiveStatusRegion(
                            label: errorMessage,
                            kind: LiveStatusKind.alert,
                            child: Text(
                              errorMessage,
                              style: theme.typography.body.xs.copyWith(
                                color: theme.colors.foreground,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          );
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    SaButton.custom(
                      key: Key('shell.routerCard.retry.${matchedTicket.id}'),
                      variant: SaButtonVariant.outline,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      leading: const Icon(LucideIcons.rotateCw, size: 12),
                      onPressed: () => context.read<TicketDetailBloc>().add(
                        TicketRetryRequested(ticketId: matchedTicket.id),
                      ),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}
