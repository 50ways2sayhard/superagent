import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../core/models/hub_models.dart';
import '../../connect/state/connection_bloc.dart';
import '../../governance/state/governance_bloc.dart';
import '../state/main_session_bloc.dart';
import '../state/service_notice.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import '../../tickets/ui/shared/ticket_actions.dart';
import '../../../core/widgets/error_callout.dart';
import '../../../core/widgets/formatting.dart';
import '../../../core/widgets/live_status_region.dart';
import '../../../core/widgets/motion_preferences.dart';
import '../../../core/models/composer_reply_target.dart';
import 'router_history_bubbles.dart';
import '../../../core/theme/app_visual_tokens.dart';

/// A card showing one routed ask and its outcome. While the dispatched ticket
/// is in a `working/*` phase it animates: a rotating loader beside the bot
/// icon, a pulsing border highlight, and a live phase badge.
class RouterHistoryCard extends StatefulWidget {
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
  State<RouterHistoryCard> createState() => _RouterHistoryCardState();
}

class _RouterHistoryCardState extends State<RouterHistoryCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _spin;

  @override
  void initState() {
    super.initState();
    _spin = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
  }

  bool _computeSpinActive() {
    final item = widget.item;
    final matchedTicket = widget.board.tickets
        .where((t) => t.id == item.ticketId)
        .firstOrNull;
    final phase = matchedTicket?.phase;
    final isWorking =
        (phase?.isWorking ?? false) && !widget.supersededByLaterTurn;
    final roleItems =
        widget.turnRoleItems ??
        (item.ticketId == null
            ? const <ConversationItemView>[]
            : widget.session.conversationItems
                  .where((c) => c.isRole && c.ticketId == item.ticketId)
                  .toList());
    final hasTicketRoleStream =
        item.ticketId != null &&
        widget.session.conversationItems.any(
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
    final hasReply = rawPreview != null && rawPreview.isNotEmpty;
    final isRouting =
        item.ticketId == null && item.outcomeError == null && !hasReply;
    return isWorking || isRouting;
  }

  void _syncSpin(bool spinActive) {
    final shouldAnimate = spinActive && shouldRunRepeatingMotion(context);
    if (shouldAnimate && !_spin.isAnimating) {
      _spin.repeat();
    } else if (!shouldAnimate && (_spin.isAnimating || _spin.value != 0)) {
      _spin
        ..stop()
        ..value = 0;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncSpin(_computeSpinActive());
  }

  @override
  void didUpdateWidget(covariant RouterHistoryCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncSpin(_computeSpinActive());
  }

  @override
  void dispose() {
    _spin.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final item = widget.item;
    final matchedTicket = widget.board.tickets
        .where((t) => t.id == item.ticketId)
        .firstOrNull;
    final phase = matchedTicket?.phase;
    final isWorking =
        (phase?.isWorking ?? false) && !widget.supersededByLaterTurn;
    final isInactive = phase?.isInactive ?? false;
    final canArchive = phase?.canArchive ?? false;
    final roleItems =
        widget.turnRoleItems ??
        (item.ticketId == null
            ? const <ConversationItemView>[]
            : widget.session.conversationItems
                  .where((c) => c.isRole && c.ticketId == item.ticketId)
                  .toList());
    final assignedRole =
        matchedTicket?.role ??
        (roleItems.isNotEmpty ? roleItems.last.role : null);
    final hasCustomRole =
        assignedRole != null && assignedRole.trim().isNotEmpty;
    final responderName = hasCustomRole ? assignedRole.trim() : 'SuperAgent';
    final responderAvatar = hasCustomRole
        ? widget.gov.avatarForRole(responderName)
        : null;
    final secondaryVerdicts = [
      for (final r in roleItems)
        if (r.role != null &&
            r.role != assignedRole &&
            r.verdict != null &&
            r.verdict!.isNotEmpty)
          r,
    ];
    final hasTicketRoleStream =
        item.ticketId != null &&
        widget.session.conversationItems.any(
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
    final hasStructuredCard =
        latestTaskCard != null ||
        latestPlanCard != null ||
        latestPlanNotice != null ||
        latestQuestionCard != null;
    final hasReply = rawPreview != null && rawPreview.isNotEmpty;
    final distinctTitle = matchedTicket?.displayTitle.trim();
    final showDistinctTitle =
        !hasStructuredCard &&
        distinctTitle != null &&
        distinctTitle.isNotEmpty &&
        distinctTitle != item.text.trim();
    final isRouting =
        item.ticketId == null && item.outcomeError == null && !hasReply;
    final spinActive = isWorking || isRouting;

    // Quoting any text inside this turn (the user ask or the agent reply)
    // replies to the turn result, matching the reply button behavior.
    final seed = widget.quoteTargetSeed;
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
    return AnimatedBuilder(
      animation: _spin,
      builder: (context, _) {
        final isDark = theme.colors.brightness == Brightness.dark;
        final t = _spin.value;
        final baseBorder = context.visualTokens.borderSubtle;
        final activeBorder = Color.lerp(
          baseBorder,
          Color.lerp(
            context.visualTokens.borderFocus,
            theme.colors.primary,
            isDark ? 0.22 : 0.18,
          )!,
          isDark ? 0.55 : 0.68,
        )!;
        // Gentle border pulse while the spin animation is running; steady
        // active highlight when spin is active under reduced motion; settled
        // otherwise.
        final Color borderColor;
        if (_spin.isAnimating) {
          final pulse = (0.5 - (t - 0.5).abs()) * 2;
          borderColor = Color.lerp(baseBorder, activeBorder, pulse)!;
        } else if (spinActive) {
          borderColor = activeBorder;
        } else {
          borderColor = baseBorder;
        }
        final userAuthor = widget.userAuthor ?? widget.conn.user?.login ?? '你';
        final userTimeText = formatMessageTime(widget.userAt ?? item.at);
        final replyTimeText = roleItems.isNotEmpty
            ? formatMessageTime(roleItems.last.at)
            : null;

        return LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 720.0;
            final replyMax = (maxWidth * 0.84).clamp(260.0, 720.0);
            return Container(
              key: Key('shell.routerHistory.${item.requestId}'),
              margin: const EdgeInsets.only(bottom: 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  () {
                    final userBubble = RouterHistoryUserBubble(
                      item: item,
                      userAuthor: userAuthor,
                      highlighted: widget.userHighlighted,
                      quoteAuthor: widget.userQuoteAuthor,
                      quotePreview: widget.userQuotePreview,
                      onQuoteTap: widget.onUserQuoteTap,
                      hasCustomRole: hasCustomRole,
                      responderName: responderName,
                      responderAvatar: responderAvatar,
                      userTimeText: userTimeText,
                      images: widget.userImages,
                      quoteTarget: quoteTarget,
                    );
                    final wrap = widget.wrapTarget;
                    return wrap != null
                        ? wrap('routerHistory:${item.requestId}', userBubble)
                        : userBubble;
                  }(),
                  const SizedBox(height: 10),
                  RouterHistoryReplyBubble(
                    item: item,
                    maxWidth: replyMax,
                    spinActive: spinActive,
                    borderColor: borderColor,
                    hasCustomRole: hasCustomRole,
                    responderName: responderName,
                    responderAvatar: responderAvatar,
                    replyTimeText: replyTimeText,
                    secondaryVerdicts: secondaryVerdicts,
                    showDistinctTitle: showDistinctTitle,
                    distinctTitle: distinctTitle,
                    lastRoleItemId: roleItems.isNotEmpty
                        ? roleItems.last.id
                        : null,
                    ticketId: matchedTicket?.id,
                    isEnded: isInactive,
                    canArchive: canArchive,
                    isWorking: isWorking,
                    isLatestTaskTurn: widget.isLatestTaskTurn,
                    onStopTicket: matchedTicket == null || !isWorking
                        ? null
                        : () => context.read<TicketDetailBloc>().add(
                            TicketStopRequested(ticketId: matchedTicket.id),
                          ),
                    onCloseTicket: matchedTicket == null
                        ? null
                        : () => closeTicketWithGuard(
                            context,
                            ticket: matchedTicket,
                            ticketId: matchedTicket.id,
                            reason: (hasReply && !isWorking)
                                ? 'satisfied'
                                : null,
                          ),
                    onArchiveTicket: matchedTicket == null || !canArchive
                        ? null
                        : () => archiveTicketWithUndo(
                            context,
                            ticket: matchedTicket,
                            ticketId: matchedTicket.id,
                            reason: (hasReply && !isWorking)
                                ? 'satisfied'
                                : null,
                          ),
                    onOpenTicket: matchedTicket == null
                        ? null
                        : () =>
                              openTicketInRightPanel(context, matchedTicket.id),
                    onReplyToResult: widget.onReplyToResult,
                    wrapReplyTarget: widget.wrapTarget == null
                        ? null
                        : (child) => widget.wrapTarget!(
                            'routerReply:${item.requestId}',
                            child,
                          ),
                    replyHighlighted: widget.replyHighlighted,
                    userAuthor: userAuthor,
                    onJumpToOrigin: widget.onJumpToOrigin,
                    activities: widget.activities,
                    phase: phase,
                    retryAt: matchedTicket?.retryAt,
                    retryAttempt: matchedTicket?.retryAttempt,
                    isRouting: isRouting,
                    rawPreview: rawPreview,
                    taskCard: latestTaskCard,
                    planCard: latestPlanCard,
                    planNotice: latestPlanNotice,
                    questionCard: latestQuestionCard,
                    planCardSuperseded: widget.planCardSuperseded,
                    quoteTarget: quoteTarget,
                  ),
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
                              FLucideIcons.triangleAlert,
                              size: 14,
                              color: context.visualTokens.dangerText,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Builder(
                                builder: (_) {
                                  final errorMessage =
                                      matchedTicket.statusDetail
                                              ?.trim()
                                              .isNotEmpty ==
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
                            FButton(
                              key: Key(
                                'shell.routerCard.retry.${matchedTicket.id}',
                              ),
                              variant: FButtonVariant.outline,
                              size: FButtonSizeVariant.xs,
                              mainAxisSize: MainAxisSize.min,
                              prefix: const Icon(
                                FLucideIcons.rotateCw,
                                size: 12,
                              ),
                              onPress: () =>
                                  context.read<TicketDetailBloc>().add(
                                    TicketRetryRequested(
                                      ticketId: matchedTicket.id,
                                    ),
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
          },
        );
      },
    );
  }
}
