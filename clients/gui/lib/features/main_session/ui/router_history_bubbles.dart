import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/ui_labels.dart';
import '../../conversation/state/card_summary_formatter.dart'
    show formatCardSummaryMarkdown, isExternalPersonSource;
import '../../conversation/ui/cards/inline_plan_card.dart';
import '../../conversation/ui/cards/inline_plan_notice_card.dart';
import '../../conversation/ui/cards/inline_task_card.dart';
import '../../../core/widgets/copy_button.dart';
import '../../../core/widgets/formatting.dart';
import '../../../core/widgets/markdown_message_body.dart';
import '../../../core/widgets/message_image_thumbnails.dart';
import '../../../core/widgets/person_bubble_shell.dart';
import '../../../core/widgets/person_source_avatar.dart';
import '../../../core/widgets/uniform_selection_area.dart';
import '../../../core/widgets/quote_intent_scope.dart';
import '../../../core/widgets/role_avatar.dart';
import '../../../core/models/composer_reply_target.dart';
import '../../conversation/state/conversation_timeline.dart';
import '../../conversation/ui/cards/inline_question_card.dart';
import '../../conversation/ui/main_session_progress.dart';
import '../../conversation/ui/telegram_widgets.dart';
import '../../../core/widgets/app_icon_button.dart';

/// User ask bubble inside a routed [RouterHistoryCard] turn.
class RouterHistoryUserBubble extends StatelessWidget {
  final RouterChatEntry item;
  final String userAuthor;
  final bool highlighted;
  final String? quoteAuthor;
  final String? quotePreview;
  final VoidCallback? onQuoteTap;
  final bool hasCustomRole;
  final String responderName;
  final String? responderAvatar;
  final String? userTimeText;
  final List<ImageAttachmentView> images;

  /// When set, quoting a text selection inside this bubble replies to the
  /// turn result instead of pasting bare quote text.
  final ComposerReplyTarget? quoteTarget;

  const RouterHistoryUserBubble({
    super.key,
    required this.item,
    required this.userAuthor,
    this.highlighted = false,
    this.quoteAuthor,
    this.quotePreview,
    this.onQuoteTap,
    required this.hasCustomRole,
    required this.responderName,
    this.responderAvatar,
    this.userTimeText,
    this.images = const [],
    this.quoteTarget,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final source = item.triggerId?.split(':').first;
    final isExternal = isExternalPersonSource(source);
    final sourceMeta = isExternal
        ? SourceDisplayScope.maybeOf(context)?.resolve(source)
        : null;
    return PersonBubbleShell(
      key: Key('shell.routerUserMsg.${item.requestId}'),
      highlighted: highlighted,
      showExternalHeader: isExternal,
      // Router history entries are GUI-originated asks; the trigger id's
      // `<source>:<kind>:<requestId>` prefix keeps the avatar accurate if the
      // stored history ever picks up entries from another channel.
      avatar: PersonSourceAvatar(source: source),
      meta: PersonBubbleMeta(
        speaker: userAuthor,
        showSpeaker: isExternal,
        sourceLabel: isExternal
            ? (sourceMeta?.label ?? defaultExternalSourceLabel(source))
            : null,
        sourceTooltip: isExternal ? sourceMeta?.integrationId : null,
        timeText: userTimeText,
        timeKey: Key('shell.routerUserTime.${item.requestId}'),
      ),
      reaction: hasCustomRole
          ? TelegramReactionPill(
              pillKey: Key('shell.routerReaction.${item.requestId}'),
              roleLabel: responderName,
              avatar: responderAvatar,
            )
          : null,
      children: [
        if (item.scope != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: FBadge(
              variant: FBadgeVariant.outline,
              child: Text(item.scope!),
            ),
          ),
        if (quotePreview != null && quotePreview!.trim().isNotEmpty) ...[
          TelegramReplyQuote(
            quoteKey: Key('shell.routerUserQuote.${item.requestId}'),
            author: quoteAuthor ?? '用户',
            preview: quotePreview!,
            onTap: onQuoteTap,
          ),
          const SizedBox(height: 8),
        ],
        if (item.text.isNotEmpty)
          quoteTarget != null
              ? QuoteSourceScope(
                  target: quoteTarget!,
                  child: UniformSelectionArea(
                    child: Text(
                      item.text,
                      style: theme.typography.body.sm.copyWith(
                        fontSize: 14.5,
                        height: 1.62,
                      ),
                    ),
                  ),
                )
              : UniformSelectionArea(
                  child: Text(
                    item.text,
                    style: theme.typography.body.sm.copyWith(
                      fontSize: 14.5,
                      height: 1.62,
                    ),
                  ),
                ),
        if (images.isNotEmpty) ...[
          if (item.text.isNotEmpty) const SizedBox(height: 8),
          MessageImageThumbnails(
            key: Key('shell.routerUserImages.${item.requestId}'),
            images: images,
          ),
        ],
      ],
    );
  }
}

/// Reply bubble inside a routed [RouterHistoryCard] turn.
class RouterHistoryReplyBubble extends StatelessWidget {
  final RouterChatEntry item;
  final double maxWidth;
  final bool spinActive;
  final Color borderColor;
  final bool hasCustomRole;
  final String responderName;
  final String? responderAvatar;
  final String? replyTimeText;
  final List<ConversationItemView> secondaryVerdicts;
  final bool showDistinctTitle;
  final String? distinctTitle;
  final int? lastRoleItemId;
  final String? ticketId;
  final bool isEnded;
  final bool canArchive;
  final bool isWorking;
  final bool isLatestTaskTurn;
  final VoidCallback? onStopTicket;
  final VoidCallback? onCloseTicket;
  final VoidCallback? onArchiveTicket;
  final VoidCallback? onOpenTicket;
  final void Function(String responderName, String previewText)?
  onReplyToResult;
  final Widget Function(Widget child)? wrapReplyTarget;
  final bool replyHighlighted;
  final String userAuthor;
  final VoidCallback? onJumpToOrigin;
  final List<TicketActivity> activities;
  final TicketPhase? phase;
  final int? retryAt;
  final int? retryAttempt;
  final bool isRouting;
  final String? rawPreview;
  final TaskCardMeta? taskCard;
  final PlanCardMeta? planCard;
  final PlanNoticeMeta? planNotice;
  final QuestionCardMeta? questionCard;
  final bool planCardSuperseded;

  /// When set, quoting a text selection inside this bubble replies to the
  /// turn result instead of pasting bare quote text.
  final ComposerReplyTarget? quoteTarget;

  const RouterHistoryReplyBubble({
    super.key,
    required this.item,
    required this.maxWidth,
    required this.spinActive,
    required this.borderColor,
    required this.hasCustomRole,
    required this.responderName,
    this.responderAvatar,
    this.replyTimeText,
    this.secondaryVerdicts = const [],
    required this.showDistinctTitle,
    this.distinctTitle,
    this.lastRoleItemId,
    this.ticketId,
    required this.isEnded,
    this.canArchive = false,
    this.isWorking = false,
    required this.isLatestTaskTurn,
    this.onStopTicket,
    this.onCloseTicket,
    this.onArchiveTicket,
    this.onOpenTicket,
    this.onReplyToResult,
    this.wrapReplyTarget,
    this.replyHighlighted = false,
    required this.userAuthor,
    this.onJumpToOrigin,
    this.activities = const [],
    this.phase,
    this.retryAt,
    this.retryAttempt,
    required this.isRouting,
    this.rawPreview,
    this.taskCard,
    this.planCard,
    this.planNotice,
    this.questionCard,
    this.planCardSuperseded = false,
    this.quoteTarget,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final hasReply = rawPreview != null && rawPreview!.isNotEmpty;
    final hasError = item.outcomeError != null;
    final bodyRadius = BorderRadius.circular(hasError ? 14 : 12);

    final hasQuote =
        taskCard == null &&
        planCard == null &&
        planNotice == null &&
        questionCard == null;
    final hasProgress = spinActive || activities.isNotEmpty;
    final hasRetry = !hasReply && !spinActive && !isEnded && retryAt != null;
    final hasErrorRow = !hasReply && item.outcomeError != null;
    final hasPreBody = hasQuote || hasProgress || hasRetry || hasErrorRow;
    final hasStopAction =
        ticketId != null &&
        isWorking &&
        isLatestTaskTurn &&
        onStopTicket != null;
    final hasCloseAction =
        ticketId != null &&
        !isEnded &&
        isLatestTaskTurn &&
        onCloseTicket != null;
    final hasArchiveAction =
        ticketId != null &&
        canArchive &&
        isLatestTaskTurn &&
        onArchiveTicket != null;
    final hasReplyAction = hasReply && onReplyToResult != null;
    final hasOpenAction = ticketId != null && onOpenTicket != null;
    final hasActions =
        hasStopAction ||
        hasCloseAction ||
        hasArchiveAction ||
        hasReplyAction ||
        hasReply ||
        hasOpenAction;

    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: BubbleHoverTracker(
          builder: (context, hovered) => Column(
            key: lastRoleItemId != null
                ? Key('shell.roleBubble.$lastRoleItemId')
                : null,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              () {
                final body = AnimatedContainer(
                  duration: const Duration(milliseconds: 240),
                  curve: Curves.easeOut,
                  padding: hasError
                      ? const EdgeInsets.symmetric(horizontal: 14, vertical: 12)
                      : EdgeInsets.zero,
                  decoration: BoxDecoration(
                    color: hasError
                        ? tokens.dangerSurface
                        : tokens.dangerSurface.withValues(alpha: 0.0),
                    borderRadius: bodyRadius,
                    border: hasError
                        ? Border.all(
                            color: tokens.dangerText.withValues(alpha: 0.28),
                          )
                        : null,
                  ),
                  foregroundDecoration: highlightOverlayDecoration(
                    context,
                    borderRadius: bodyRadius,
                    highlighted: replyHighlighted,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (taskCard == null &&
                          planCard == null &&
                          planNotice == null &&
                          questionCard == null)
                        TelegramReplyQuote(
                          quoteKey: Key('shell.routerQuote.${item.requestId}'),
                          author: userAuthor,
                          preview: item.text,
                          expandWidth: true,
                          onTap: onJumpToOrigin,
                        ),
                      if (spinActive || activities.isNotEmpty) ...[
                        if (taskCard == null &&
                            planCard == null &&
                            planNotice == null &&
                            questionCard == null)
                          const SizedBox(height: 10),
                        MainSessionProgressView(
                          scopeKey: 'router:${item.requestId}',
                          activities: activities,
                          live: spinActive,
                          emptyLiveLabel: liveStatusLabel(
                            phase,
                            isRouting: isRouting,
                          ),
                          hasFinalReply:
                              hasReply ||
                              taskCard != null ||
                              planCard != null ||
                              planNotice != null ||
                              questionCard != null,
                        ),
                      ],
                      if (!hasReply &&
                          !spinActive &&
                          !isEnded &&
                          retryAt != null) ...[
                        const SizedBox(height: 8),
                        Row(
                          key: Key('shell.routerRetryNotice.${item.requestId}'),
                          children: [
                            Icon(
                              FLucideIcons.clock,
                              size: 12,
                              color: tokens.textTertiary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                () {
                                  final time = formatMessageTime(retryAt);
                                  final attemptText = retryAttempt != null
                                      ? '第 ${retryAttempt! + 1} 次'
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
                      ],
                      if (!hasReply && item.outcomeError != null) ...[
                        const SizedBox(height: 10),
                        Row(
                          key: Key(
                            'shell.routerOutcomeError.${item.requestId}',
                          ),
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Icon(
                                FLucideIcons.triangleAlert,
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
                      if (taskCard != null) ...[
                        if (hasPreBody) const SizedBox(height: 10),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                FLucideIcons.cornerDownRight,
                                size: 12,
                                color: tokens.textTertiary,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  [
                                    '来自任务',
                                    if (responderName.trim().isNotEmpty)
                                      responderName.trim(),
                                    if (taskCard!.ticketId.trim().isNotEmpty)
                                      taskCard!.ticketId.trim(),
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                    color: tokens.textTertiary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        InlineTaskCard(
                          card: taskCard!,
                          quoteTarget: quoteTarget,
                        ),
                      ] else if (questionCard != null) ...[
                        if (hasPreBody) const SizedBox(height: 10),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                FLucideIcons.cornerDownRight,
                                size: 12,
                                color: tokens.textTertiary,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  [
                                    '来自任务',
                                    if (responderName.trim().isNotEmpty)
                                      responderName.trim(),
                                    if (questionCard!.ticketId != null &&
                                        questionCard!.ticketId!
                                            .trim()
                                            .isNotEmpty)
                                      questionCard!.ticketId!.trim(),
                                  ].join(' · '),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                    color: tokens.textTertiary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        InlineQuestionCard(card: questionCard!),
                      ] else if (planNotice != null) ...[
                        if (hasPreBody) const SizedBox(height: 10),
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                FLucideIcons.cornerDownRight,
                                size: 12,
                                color: tokens.textTertiary,
                              ),
                              const SizedBox(width: 5),
                              Flexible(
                                child: Text(
                                  '转发自 @plan:${planNotice!.slug}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                    color: tokens.textTertiary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        InlinePlanNoticeCard(
                          notice: planNotice!,
                          superseded: planCardSuperseded,
                        ),
                      ] else if (hasReply) ...[
                        if (hasPreBody) const SizedBox(height: 10),
                        quoteTarget != null
                            ? QuoteSourceScope(
                                target: quoteTarget!,
                                child: MarkdownMessageBody(
                                  data: planCard != null
                                      ? formatCardSummaryMarkdown(
                                          rawPreview!,
                                          maxLines: 3,
                                        )
                                      : rawPreview!,
                                  style: theme.typography.body.sm.copyWith(
                                    fontSize: 14.5,
                                    height: 1.62,
                                    color: tokens.textPrimary,
                                  ),
                                ),
                              )
                            : MarkdownMessageBody(
                                data: planCard != null
                                    ? formatCardSummaryMarkdown(
                                        rawPreview!,
                                        maxLines: 3,
                                      )
                                    : rawPreview!,
                                style: theme.typography.body.sm.copyWith(
                                  fontSize: 14.5,
                                  height: 1.62,
                                  color: tokens.textPrimary,
                                ),
                              ),
                      ],
                      if (planCard != null) ...[
                        const SizedBox(height: 10),
                        InlinePlanCard(
                          card: planCard!,
                          superseded: planCardSuperseded,
                        ),
                      ],
                    ],
                  ),
                );
                return wrapReplyTarget != null ? wrapReplyTarget!(body) : body;
              }(),
              const SizedBox(height: 12),
              MessageSignatureRow(
                avatar: hasCustomRole
                    ? RoleAvatar(
                        roleName: responderName,
                        avatar: responderAvatar,
                        size: kConversationAvatarSize,
                      )
                    : const DefaultAgentAvatar(size: kConversationAvatarSize),
                speaker: responderName,
                badges: [
                  for (final sec in secondaryVerdicts)
                    _ReplySoftBadge(
                      label: formatSecondaryReviewVerdict(
                        sec.role ?? '',
                        sec.verdict ?? '',
                      ),
                      danger: sec.verdict == 'changes',
                    ),
                ],
                metaItems: [
                  if (showDistinctTitle && distinctTitle != null)
                    Text(
                      distinctTitle!,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: tokens.textTertiary,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    )
                  else if (item.outcomeError != null)
                    Text(
                      '分单失败',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: tokens.dangerText,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  if (replyTimeText != null)
                    Text(
                      replyTimeText!,
                      key: Key('shell.routerReplyTime.${item.requestId}'),
                      style: TextStyle(
                        fontSize: 11.5,
                        color: tokens.textTertiary,
                      ),
                    ),
                ],
                trailing: hasActions
                    ? HoverRevealActions(
                        visible: hovered,
                        restOpacity: 0.45,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (hasStopAction)
                              AppIconButton(
                                key: Key('shell.routerStopTicket.$ticketId'),
                                semanticLabel: '停止执行',
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                onPress: onStopTicket,
                                child: Icon(
                                  FLucideIcons.circleStop,
                                  size: 13,
                                  color: tokens.dangerText,
                                ),
                              ),
                            if (hasCloseAction)
                              AppIconButton(
                                key: Key('shell.routerCloseTicket.$ticketId'),
                                semanticLabel: '结束工单',
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                onPress: onCloseTicket,
                                child: const Icon(
                                  FLucideIcons.circleCheck,
                                  size: 13,
                                ),
                              ),
                            if (hasArchiveAction)
                              AppIconButton(
                                key: Key('shell.routerArchiveTicket.$ticketId'),
                                semanticLabel: '归档工单',
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                onPress: onArchiveTicket,
                                child: const Icon(
                                  FLucideIcons.archive,
                                  size: 13,
                                ),
                              ),
                            if (hasReplyAction)
                              AppIconButton(
                                key: Key('shell.routerReply.${item.requestId}'),
                                semanticLabel: '回复',
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                onPress: () => onReplyToResult!(
                                  responderName,
                                  rawPreview!,
                                ),
                                child: const Icon(
                                  FLucideIcons.messageCircleReply,
                                  size: 13,
                                ),
                              ),
                            if (hasReply)
                              CopyButton(
                                key: Key(
                                  'shell.routerReply.copy.${item.requestId}',
                                ),
                                text: rawPreview!,
                              ),
                            if (hasOpenAction)
                              AppIconButton(
                                key: Key('shell.routerOpenTicket.$ticketId'),
                                semanticLabel: '查看工单详情',
                                variant: FButtonVariant.ghost,
                                size: FButtonSizeVariant.xs,
                                onPress: onOpenTicket,
                                child: const Icon(
                                  FLucideIcons.squareArrowOutUpRight,
                                  size: 13,
                                ),
                              ),
                          ],
                        ),
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact soft verdict badge for router history reply headers.
class _ReplySoftBadge extends StatelessWidget {
  final String label;
  final bool danger;

  const _ReplySoftBadge({required this.label, this.danger = false});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: danger ? tokens.dangerSurface : tokens.hover,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w500,
          color: danger ? tokens.dangerText : tokens.textSecondary,
        ),
      ),
    );
  }
}
