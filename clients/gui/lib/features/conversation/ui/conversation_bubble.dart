import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

import '../../../core/models/composer_reply_target.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/theme/app_visual_tokens.dart';
import '../../../core/ui_labels.dart';
import '../../../core/widgets/app_icon_button.dart';
import '../../../core/widgets/copy_button.dart';
import '../../../core/widgets/editorial_card_primitives.dart';
import '../../../core/widgets/focusable_interactive_control.dart';
import '../../../core/widgets/formatting.dart';
import '../../../core/widgets/markdown_message_body.dart';
import '../../../core/widgets/message_image_thumbnails.dart';
import '../../../core/widgets/person_bubble_shell.dart';
import '../../../core/widgets/person_source_avatar.dart';
import '../../../core/widgets/quote_intent_scope.dart';
import '../../../core/widgets/role_avatar.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../state/card_summary_formatter.dart';
import 'cards/card_renderer_registry.dart';
import 'child_report_receipt_tile.dart';
import 'main_session_progress.dart';
import 'telegram_widgets.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// G7 main-session bubble: renders `person`, `role`, or `router` messages
/// with role/verdict badges and selectable Markdown.
class ConversationBubble extends StatelessWidget {
  final ConversationItemView item;
  final String? avatar;
  final Key? bubbleKey;
  final Key? timeKey;
  final Key? copyButtonKey;
  final Key? imagesKey;
  final bool highlighted;
  final bool compactTicketLink;
  final String? claimedRole;
  final String? claimedRoleAvatar;
  final Key? reactionKey;
  final Key? quoteKey;
  final String? quoteAuthor;
  final String? quotePreview;
  final VoidCallback? onQuoteTap;
  final Key? replyButtonKey;
  final VoidCallback? onReply;
  final Key? rewindButtonKey;
  final VoidCallback? onRewindToHere;

  /// Optional leading badge placed at the top of a person bubble (e.g. scope).
  final Widget? personLeadingBadge;

  /// Optional wrapper applied around the assistant/role reply body container.
  final Widget Function(Widget body)? wrapBody;

  /// Applies error surface styling to the assistant/role reply body even when
  /// the item is role-attributed or omits `status == 'failed'`.
  final bool emphasizeError;

  /// Optional widget rendered inside the reply body after progress and before
  /// the primary card or markdown text (e.g. retry notice or outcome error).
  final Widget? preBodySlot;

  /// Additional soft badges appended to the bottom signature row (e.g.
  /// secondary cross-review verdicts).
  final List<({String label, bool danger})> extraBadges;

  /// Optional metadata widget placed at the trailing side of the bottom
  /// action/time bar (e.g. plan-channel step/ticket source link).
  final Widget? footerSlot;

  /// When set, quoting a text selection inside this bubble replies to this
  /// message (same threading as [onReply]) instead of pasting bare text.
  final ComposerReplyTarget? quoteTarget;
  final String? stopTicketId;
  final Key? stopTicketButtonKey;
  final VoidCallback? onStopTicket;
  final String? closeTicketId;
  final Key? closeTicketButtonKey;
  final VoidCallback? onCloseTicket;
  final String? archiveTicketId;
  final Key? archiveTicketButtonKey;
  final VoidCallback? onArchiveTicket;
  final Key? openTicketButtonKey;
  final String? progressScopeKey;
  final List<TicketActivity> progressActivities;
  final bool progressLive;
  final String progressEmptyLiveLabel;
  final bool progressHasFinalReply;

  /// When true (Plan Channel & Main Session), `origin == child_report` items
  /// render as Option A collapsed 1-line receipts instead of full bubbles.
  /// Defaults to false so ticket detail views stay fully expanded.
  final bool collapseChildReports;
  final String? stepKey;
  final String? stepTitle;
  final VoidCallback? onOpenTicket;

  /// The item's plan card/notice was replaced by a newer card for the same
  /// plan: it renders as history (status as emitted, no actions).
  final bool planCardSuperseded;

  const ConversationBubble({
    super.key,
    required this.item,
    this.avatar,
    this.bubbleKey,
    this.timeKey,
    this.copyButtonKey,
    this.imagesKey,
    this.highlighted = false,
    this.compactTicketLink = true,
    this.claimedRole,
    this.claimedRoleAvatar,
    this.reactionKey,
    this.quoteKey,
    this.quoteAuthor,
    this.quotePreview,
    this.onQuoteTap,
    this.replyButtonKey,
    this.onReply,
    this.rewindButtonKey,
    this.onRewindToHere,
    this.personLeadingBadge,
    this.wrapBody,
    this.emphasizeError = false,
    this.preBodySlot,
    this.extraBadges = const [],
    this.footerSlot,
    this.quoteTarget,
    this.stopTicketId,
    this.stopTicketButtonKey,
    this.onStopTicket,
    this.closeTicketId,
    this.closeTicketButtonKey,
    this.onCloseTicket,
    this.archiveTicketId,
    this.archiveTicketButtonKey,
    this.onArchiveTicket,
    this.openTicketButtonKey,
    this.progressScopeKey,
    this.progressActivities = const [],
    this.progressLive = false,
    this.progressEmptyLiveLabel = '正在思考并执行…',
    this.progressHasFinalReply = true,
    this.collapseChildReports = false,
    this.stepKey,
    this.stepTitle,
    this.onOpenTicket,
    this.planCardSuperseded = false,
  });

  /// Wraps [body] in a [QuoteSourceScope] when [quoteTarget] is available,
  /// so text-selection quoting inside this bubble replies to the message.
  Widget _wrapQuoteSource(Widget body) {
    final target = quoteTarget;
    if (target == null) return body;
    return QuoteSourceScope(target: target, child: body);
  }

  static String _statusBadgeLabel(String raw) => switch (raw) {
    'waiting' => '待补充',
    'blocked' => '受阻',
    'failed' => '失败',
    'dropped' => '已放弃',
    _ => raw,
  };

  String _forwardedProvenanceLabel() {
    final meta = item.originMeta;
    if (item.taskCards.length > 1) {
      return '汇总回报 · ${item.taskCards.length} 项任务';
    }
    final planSlug =
        meta?.planSlug ??
        item.planNotice?.slug ??
        item.planCard?.slug ??
        item.questionCard?.planSlug;
    if (meta?.sourceKind == 'plan' ||
        item.planNotice != null ||
        item.planCard != null ||
        item.questionCard?.callerKind == 'plan') {
      final slugLabel = (planSlug != null && planSlug.isNotEmpty)
          ? '@plan:$planSlug'
          : (meta?.planId != null
                ? '计划 #${meta!.planId}'
                : (item.questionCard?.planId != null
                      ? '计划 #${item.questionCard!.planId}'
                      : '计划'));
      final roleLabel = (meta?.role ?? item.questionCard?.role ?? item.role)
          ?.trim();
      if (roleLabel != null && roleLabel.isNotEmpty) {
        return '转发自 $slugLabel · $roleLabel';
      }
      return '转发自 $slugLabel';
    }
    final ticketRef =
        meta?.ticketId ??
        item.taskCard?.ticketId ??
        item.questionCard?.ticketId ??
        item.ticketId;
    final roleRef =
        (meta?.role ??
                item.taskCard?.role ??
                item.questionCard?.role ??
                item.role)
            ?.trim();
    if (item.taskCard != null || (ticketRef != null && ticketRef.isNotEmpty)) {
      final parts = <String>[
        '来自任务',
        if (roleRef != null && roleRef.isNotEmpty) roleRef,
        if (ticketRef != null && ticketRef.isNotEmpty) ticketRef,
      ];
      return parts.join(' · ');
    }
    return '转发消息';
  }

  Widget _buildSystemStrip(
    BuildContext context, {
    required double maxWidth,
    required String? timeText,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isDanger = item.status == 'failed' || item.status == 'blocked';
    final borderRadius = BorderRadius.circular(AppVisualTokens.radiusMd);
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: EditorialReceiptSurface(
          cardKey: bubbleKey ?? Key('shell.conversation.${item.id}'),
          danger: isDanger,
          padding: const EdgeInsets.fromLTRB(12, 6, 10, 8),
          foregroundDecoration: highlightOverlayDecoration(
            context,
            borderRadius: borderRadius,
            highlighted: highlighted,
          ),
          child: Column(
            key: Key('shell.conversation.systemStrip.${item.id}'),
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  SizedBox(
                    width: 16,
                    child: Center(
                      child: Icon(
                        isDanger
                            ? FLucideIcons.triangleAlert
                            : FLucideIcons.info,
                        size: 13.5,
                        color: isDanger
                            ? tokens.dangerText
                            : tokens.textTertiary,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '系统通知',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.25,
                      leadingDistribution: TextLeadingDistribution.even,
                      fontWeight: FontWeight.w600,
                      color: isDanger
                          ? tokens.dangerText
                          : tokens.textSecondary,
                    ),
                  ),
                  if (item.status != null &&
                      item.status!.isNotEmpty &&
                      item.status != 'ready') ...[
                    const SizedBox(width: 6),
                    _SoftBadge(
                      label: _statusBadgeLabel(item.status!),
                      danger:
                          item.status == 'blocked' ||
                          item.status == 'failed' ||
                          item.status == 'dropped',
                    ),
                  ],
                  const Spacer(),
                  if (timeText != null)
                    Text(
                      timeText,
                      key: Key('shell.conversation.time.${item.id}'),
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.2,
                        color: tokens.textTertiary,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  const SizedBox(width: 2),
                  CopyButton(
                    key: Key('shell.conversation.copy.${item.id}'),
                    text: item.text,
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Padding(
                padding: const EdgeInsets.only(left: 24),
                child: MarkdownMessageBody(
                  data: item.text,
                  style: theme.typography.body.xs.copyWith(
                    fontSize: 12.5,
                    height: 1.48,
                    color: isDanger ? tokens.dangerText : tokens.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final String speakerLabel;
    if (item.isPerson) {
      speakerLabel = item.author;
    } else if (item.isRole) {
      speakerLabel = item.role ?? item.author;
    } else {
      speakerLabel = item.author == 'router' ? 'SuperAgent' : item.author;
    }
    final timeText = formatMessageTime(item.at);

    return LayoutBuilder(
      builder: (context, constraints) {
        final maxWidth = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : 720.0;
        // The reading column is already capped at 768px upstream, so role
        // and router replies use the full column width.
        final replyMax = maxWidth;

        if (item.isPerson) {
          final isExternal = isExternalPersonSource(item.source);
          final sourceMeta = isExternal
              ? SourceDisplayScope.maybeOf(context)?.resolve(item.source)
              : null;
          return PersonBubbleShell(
            bubbleKey: bubbleKey ?? Key('shell.conversation.${item.id}'),
            highlighted: highlighted,
            showExternalHeader: isExternal,
            avatar: PersonSourceAvatar(source: item.source),
            meta: PersonBubbleMeta(
              speaker: speakerLabel,
              showSpeaker: isExternal,
              sourceLabel: isExternal
                  ? (sourceMeta?.label ??
                        defaultExternalSourceLabel(item.source))
                  : null,
              sourceTooltip: isExternal ? sourceMeta?.integrationId : null,
              timeText: timeText,
              timeKey: timeKey ?? Key('shell.conversation.time.${item.id}'),
              actions: [
                if (onRewindToHere != null)
                  AppIconButton(
                    key:
                        rewindButtonKey ??
                        Key('shell.conversation.rewind.${item.id}'),
                    semanticLabel: '回退到此处',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: onRewindToHere,
                    child: const Icon(FLucideIcons.history, size: 13),
                  ),
                if (onReply != null)
                  AppIconButton(
                    key: replyButtonKey,
                    semanticLabel: '回复',
                    variant: SaButtonVariant.ghost,
                    size: SaButtonSize.xs,
                    onPress: onReply,
                    child: const Icon(
                      FLucideIcons.messageCircleReply,
                      size: 13,
                    ),
                  ),
                if (item.text.isNotEmpty)
                  CopyButton(
                    key:
                        copyButtonKey ??
                        Key('shell.conversation.copy.${item.id}'),
                    text: item.text,
                  ),
              ],
            ),
            reaction: (claimedRole != null && claimedRole!.trim().isNotEmpty)
                ? TelegramReactionPill(
                    pillKey: reactionKey,
                    roleLabel: claimedRole!.trim(),
                    avatar: claimedRoleAvatar,
                  )
                : null,
            children: [
              if (personLeadingBadge != null) ...[
                personLeadingBadge!,
                const SizedBox(height: 6),
              ],
              if (quotePreview != null && quotePreview!.trim().isNotEmpty) ...[
                TelegramReplyQuote(
                  quoteKey: quoteKey,
                  author: quoteAuthor ?? '用户',
                  preview: quotePreview!,
                  onTap: onQuoteTap,
                ),
                const SizedBox(height: 8),
              ],
              if (item.text.isNotEmpty)
                _wrapQuoteSource(
                  MarkdownMessageBody(
                    data: item.text,
                    style: theme.typography.body.sm.copyWith(
                      fontSize: 14.5,
                      height: 1.62,
                    ),
                  ),
                ),
              if (item.images.isNotEmpty) ...[
                if (item.text.isNotEmpty) const SizedBox(height: 8),
                MessageImageThumbnails(
                  key: imagesKey ?? Key('shell.conversation.images.${item.id}'),
                  images: item.images,
                ),
              ],
            ],
          );
        }

        final effectiveOrigin = item.effectiveOrigin;
        if (collapseChildReports &&
            effectiveOrigin == ConversationOrigin.childReport) {
          return ConstrainedBox(
            constraints: BoxConstraints(maxWidth: replyMax),
            child: ChildReportReceiptTile(
              item: item,
              avatar: avatar,
              stepKey: stepKey ?? item.originMeta?.stepKey,
              stepTitle: stepTitle ?? item.originMeta?.stepTitle,
              bubbleKey: bubbleKey,
              highlighted: highlighted,
              onOpenTicket:
                  onOpenTicket ??
                  (item.ticketId != null
                      ? () => openTicketInRightPanel(context, item.ticketId!)
                      : null),
              onReply: onReply,
              replyButtonKey: replyButtonKey,
              quoteTarget: quoteTarget,
            ),
          );
        }

        if (effectiveOrigin == ConversationOrigin.system &&
            item.planChangeReceipt == null) {
          return _buildSystemStrip(
            context,
            maxWidth: replyMax,
            timeText: timeText,
          );
        }

        final isForwarded = effectiveOrigin == ConversationOrigin.forwarded;
        final hasStructuredCard = CardRendererRegistry.hasPrimaryStructuredCard(
          item,
        );
        final cardContext = ConversationCardContext(
          item: item,
          quoteTarget: quoteTarget,
          planCardSuperseded: planCardSuperseded,
          wrapQuoteSource: _wrapQuoteSource,
        );
        final primaryCardBody = CardRendererRegistry.buildPrimaryBody(
          context,
          cardContext,
        );
        final trailingAttachments =
            CardRendererRegistry.buildTrailingAttachments(context, cardContext);
        final isRouterFailed =
            emphasizeError || (item.isRouter && item.status == 'failed');
        final bodyRadius = BorderRadius.circular(
          isRouterFailed
              ? AppVisualTokens.radiusLg
              : AppVisualTokens.radiusCard,
        );

        final hasQuote =
            quotePreview != null && quotePreview!.trim().isNotEmpty;
        final hasProgress = progressLive || progressActivities.isNotEmpty;
        final hasPrimaryContent =
            primaryCardBody != null || item.text.isNotEmpty;
        final hasOpenTicketAction = compactTicketLink && item.ticketId != null;

        final actionButtons = <Widget>[
          if (stopTicketId != null && onStopTicket != null)
            AppIconButton(
              key:
                  stopTicketButtonKey ??
                  Key('shell.conversation.stopTicket.${item.id}'),
              semanticLabel: '停止执行',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress: onStopTicket,
              child: Icon(
                FLucideIcons.circleStop,
                size: 13,
                color: tokens.dangerText,
              ),
            ),
          if (item.text.isNotEmpty)
            CopyButton(
              key: copyButtonKey ?? Key('shell.conversation.copy.${item.id}'),
              text: item.text,
            ),
          if (onReply != null)
            AppIconButton(
              key: replyButtonKey,
              semanticLabel: '回复',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress: onReply,
              child: const Icon(FLucideIcons.messageCircleReply, size: 13),
            ),
          if (onRewindToHere != null)
            AppIconButton(
              key:
                  rewindButtonKey ??
                  Key('shell.conversation.rewind.${item.id}'),
              semanticLabel: '回退到此处',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress: onRewindToHere,
              child: const Icon(FLucideIcons.history, size: 13),
            ),
          if (hasOpenTicketAction)
            AppIconButton(
              key:
                  openTicketButtonKey ??
                  Key('shell.conversation.openTicket.${item.id}'),
              semanticLabel: '查看工单详情',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress:
                  onOpenTicket ??
                  () => openTicketInRightPanel(context, item.ticketId!),
              child: const Icon(FLucideIcons.squareArrowOutUpRight, size: 13),
            ),
          if (closeTicketId != null && onCloseTicket != null)
            AppIconButton(
              key:
                  closeTicketButtonKey ??
                  Key('shell.conversation.closeTicket.${item.id}'),
              semanticLabel: '结束工单',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress: onCloseTicket,
              child: const Icon(FLucideIcons.circleCheck, size: 13),
            ),
          if (archiveTicketId != null && onArchiveTicket != null)
            AppIconButton(
              key:
                  archiveTicketButtonKey ??
                  Key('shell.conversation.archiveTicket.${item.id}'),
              semanticLabel: '归档工单',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress: onArchiveTicket,
              child: const Icon(FLucideIcons.archive, size: 13),
            ),
        ];

        final bodyContainer = AnimatedContainer(
          key: bubbleKey ?? Key('shell.conversation.${item.id}'),
          duration: FocusableInteractiveControl.transitionDuration(
            context,
            normal: const Duration(milliseconds: 220),
          ),
          curve: Curves.easeOut,
          padding: isRouterFailed
              ? const EdgeInsets.symmetric(horizontal: 14, vertical: 12)
              : (isForwarded && !hasStructuredCard
                    ? const EdgeInsets.only(left: 10)
                    : EdgeInsets.zero),
          decoration: BoxDecoration(
            color: isRouterFailed ? tokens.dangerSurface : null,
            borderRadius: isForwarded && !hasStructuredCard ? null : bodyRadius,
            border: isRouterFailed
                ? Border.all(color: tokens.alertBorder)
                : (isForwarded && !hasStructuredCard
                      ? Border(
                          left: BorderSide(
                            color: tokens.borderSubtle,
                            width: 2,
                          ),
                        )
                      : null),
          ),
          foregroundDecoration: highlightOverlayDecoration(
            context,
            borderRadius: bodyRadius,
            highlighted: highlighted,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (hasQuote) ...[
                TelegramReplyQuote(
                  quoteKey: quoteKey,
                  author: quoteAuthor ?? '用户',
                  preview: quotePreview!,
                  expandWidth: true,
                  onTap: onQuoteTap,
                ),
                if (hasProgress || preBodySlot != null || hasPrimaryContent)
                  const SizedBox(height: 10),
              ],
              if (hasProgress) ...[
                MainSessionProgressView(
                  scopeKey: progressScopeKey ?? 'conv:${item.id}',
                  activities: progressActivities,
                  live: progressLive,
                  emptyLiveLabel: progressEmptyLiveLabel,
                  hasFinalReply: progressHasFinalReply,
                ),
                if (preBodySlot != null || hasPrimaryContent)
                  const SizedBox(height: 10),
              ],
              if (preBodySlot != null) ...[
                preBodySlot!,
                if (hasPrimaryContent) const SizedBox(height: 10),
              ],
              if (primaryCardBody != null)
                primaryCardBody
              else if (item.text.isNotEmpty)
                _wrapQuoteSource(
                  MarkdownMessageBody(
                    data: item.planCard != null
                        ? formatCardSummaryMarkdown(item.text, maxLines: 3)
                        : item.text,
                    style: theme.typography.body.sm.copyWith(
                      fontSize: 14.5,
                      height: 1.62,
                      color: tokens.textPrimary,
                    ),
                  ),
                ),
              ...trailingAttachments,
            ],
          ),
        );

        return Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: replyMax),
            child: BubbleHoverTracker(
              builder: (context, hovered) => Column(
                key: item.isRole && item.id > 0
                    ? Key('shell.roleBubble.${item.id}')
                    : null,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (isForwarded) ...[
                    Padding(
                      key: Key('shell.conversation.provenance.${item.id}'),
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
                              _forwardedProvenanceLabel(),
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
                  ],
                  wrapBody != null ? wrapBody!(bodyContainer) : bodyContainer,
                  const SizedBox(height: 12),
                  MessageSignatureRow(
                    avatar: item.isRole
                        ? RoleAvatar(
                            roleName: speakerLabel,
                            avatar: avatar,
                            size: kConversationAvatarSize,
                          )
                        : const DefaultAgentAvatar(
                            size: kConversationAvatarSize,
                          ),
                    speaker: speakerLabel,
                    badges: [
                      if (item.status != null &&
                          item.status!.isNotEmpty &&
                          item.status != 'ready' &&
                          item.planNotice == null &&
                          item.questionCard == null &&
                          !(item.taskCard != null && item.status == 'waiting'))
                        _SoftBadge(
                          label: _statusBadgeLabel(item.status!),
                          danger:
                              item.status == 'blocked' ||
                              item.status == 'failed' ||
                              item.status == 'dropped',
                        ),
                      if (item.verdict != null && item.verdict!.isNotEmpty)
                        _SoftBadge(
                          label: reviewVerdictLabel(item.verdict!),
                          danger: item.verdict == 'changes',
                        ),
                      for (final extra in extraBadges)
                        _SoftBadge(label: extra.label, danger: extra.danger),
                    ],
                    metaItems: [
                      ?footerSlot,
                      if (timeText != null)
                        Text(
                          timeText,
                          key:
                              timeKey ??
                              Key('shell.conversation.time.${item.id}'),
                          style: TextStyle(
                            fontSize: 11.5,
                            color: tokens.textTertiary,
                          ),
                        ),
                    ],
                    trailing: actionButtons.isNotEmpty
                        ? HoverRevealActions(
                            visible: hovered,
                            restOpacity: 0.45,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: actionButtons,
                            ),
                          )
                        : null,
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Compact soft status/verdict badge: quiet `hover` fill for neutral
/// states, `dangerSurface`/`dangerText` for failed/blocked/changes.
class _SoftBadge extends StatelessWidget {
  final String label;
  final bool danger;

  const _SoftBadge({required this.label, this.danger = false});

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: danger ? tokens.dangerSurface : tokens.hover,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusFull),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 10.5,
          height: 1.2,
          leadingDistribution: TextLeadingDistribution.even,
          fontWeight: FontWeight.w500,
          color: danger ? tokens.dangerText : tokens.textSecondary,
        ),
      ),
    );
  }
}
