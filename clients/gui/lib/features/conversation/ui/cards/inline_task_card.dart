import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:url_launcher/url_launcher.dart';

import '../../../../core/models/composer_reply_target.dart';
import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/editorial_card_primitives.dart';
import '../../../../core/widgets/focusable_interactive_control.dart';
import '../../../../core/widgets/formatting.dart';
import '../../../../core/widgets/markdown_message_body.dart';
import '../../../../core/widgets/quote_intent_scope.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../../core/widgets/ticket_worker_chip.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../../tickets/state/ticket_board_cubit.dart';
import '../../../tickets/ui/shared/ticket_actions.dart';
import '../../state/card_summary_formatter.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Compact live-hydrated task entry & summary card rendered in the main
/// session inbox via [ConversationBubble].
class InlineTaskCard extends StatelessWidget {
  final TaskCardMeta card;
  final ComposerReplyTarget? quoteTarget;

  const InlineTaskCard({super.key, required this.card, this.quoteTarget});

  @override
  Widget build(BuildContext context) {
    final boardCubit = context.read<TicketBoardCubit?>();
    if (boardCubit != null) {
      return BlocSelector<TicketBoardCubit, TicketBoardState, TicketSummary?>(
        bloc: boardCubit,
        selector: (state) => state.summaryById(card.ticketId),
        builder: (ctx, live) => _buildCard(ctx, live),
      );
    }
    return _buildCard(context, null);
  }

  void _openTicket(BuildContext context) {
    openTicketInRightPanel(context, card.ticketId);
  }

  void _openPlan(BuildContext context, [int? targetPlanId]) {
    final planId = targetPlanId ?? card.planId;
    if (planId == null) return;
    context.read<PlansBloc?>()?.add(PlanSelected(planId));
    context.read<ShellLayoutCubit?>()?.openWork(mode: 'plans');
  }

  VoidCallback? _linkActionFor(BuildContext context, String link) {
    final trimmed = link.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('@plan:')) {
      final slug = trimmed.substring(6).trim();
      final plansBloc = context.read<PlansBloc?>();
      final layoutCubit = context.read<ShellLayoutCubit?>();
      if (plansBloc == null || layoutCubit == null) return null;
      int? targetId;
      if (card.planId != null && card.planSlug == slug) {
        targetId = card.planId;
      } else {
        targetId = plansBloc.state.planBySlug(slug)?.id;
      }
      if (targetId == null) return null;
      final resolvedId = targetId;
      return () => _openPlan(context, resolvedId);
    }
    final uri = Uri.tryParse(trimmed);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      return () => launchUrl(uri, mode: LaunchMode.externalApplication);
    }
    return null;
  }

  IconData _linkIconFor(String link) {
    final trimmed = link.trim();
    if (trimmed.startsWith('@plan:')) return LucideIcons.listChecks;
    final uri = Uri.tryParse(trimmed);
    if (uri != null && (uri.scheme == 'http' || uri.scheme == 'https')) {
      return LucideIcons.externalLink;
    }
    return LucideIcons.link;
  }

  Widget _buildCard(BuildContext context, TicketSummary? live) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final effectivePhase = live?.phase ?? card.phase;
    final effectiveNeedsPerson = live?.phase.needsPerson ?? card.needsPerson;
    final effectiveTitle = (live?.displayTitle.trim().isNotEmpty ?? false)
        ? live!.displayTitle
        : (card.title.trim().isNotEmpty ? card.title : card.ticketId);
    final effectiveProject = live?.project ?? live?.scope ?? card.project;
    final effectiveRole = live?.role ?? card.role;

    String normToken(String s) =>
        s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    final projectRoleDuplicate =
        effectiveProject != null &&
        effectiveRole != null &&
        normToken(effectiveProject) == normToken(effectiveRole);

    final taskTone = live != null
        ? ticketStatusTone(live)
        : ticketPhaseStatusTone(
            effectivePhase,
            needsPerson: effectiveNeedsPerson,
          );
    final taskIcon = live != null
        ? ticketStatusIcon(live)
        : ticketPhaseStatusIcon(effectivePhase);
    final statusLabel = live?.displayPhaseLabel ?? effectivePhase.label;
    final elapsed = formatCompactElapsed(live?.updatedAt ?? live?.createdAt);
    final metaParts = <String>[
      if (card.planSlug != null && card.planSlug!.isNotEmpty)
        '@plan:${card.planSlug}${card.stepKey != null && card.stepKey!.isNotEmpty ? ' · ${card.stepKey}' : ''}',
      if (effectiveProject != null && effectiveProject.isNotEmpty)
        '#$effectiveProject',
    ];
    final footerHandle = [
      if (effectiveRole != null &&
          effectiveRole.isNotEmpty &&
          !projectRoleDuplicate)
        effectiveRole,
      card.ticketId,
    ].join(' · ');

    final formattedSummary = formatCardSummaryMarkdown(
      card.summary,
      maxLines: card.hasFullReport ? 4 : null,
    );
    final summaryWidget = MarkdownMessageBody(
      data: formattedSummary,
      style: theme.typography.body.sm.copyWith(
        fontSize: 13.5,
        height: 1.52,
        color: tokens.textSecondary,
      ),
    );

    final openLabel = effectiveNeedsPerson
        ? '去处理'
        : (card.hasFullReport ? '查看完整结果' : '查看任务');

    final showActions =
        card.hasFullReport || effectiveNeedsPerson || card.planId != null;

    return EditorialCardSurface(
      cardKey: Key('shell.conversation.taskCard.${card.ticketId}'),
      variant: effectiveNeedsPerson
          ? EditorialCardVariant.elevated
          : EditorialCardVariant.soft,
      radius: SaTokens.radiusDefault,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EditorialMetaHeader(
            leading: StatusIcon(
              tone: taskTone,
              live: effectivePhase == TicketPhase.working,
              size: 13.5,
              iconOverride: taskIcon,
            ),
            statusLabel: statusLabel,
            statusMuted: effectivePhase.isInactive,
            elapsed: elapsed,
            metaSegments: metaParts,
            trailing: live?.worker != null
                ? TicketWorkerChip(
                    key: Key('shell.taskCard.worker.${card.ticketId}'),
                    worker: live!.worker!,
                  )
                : null,
          ),
          const SizedBox(height: 10),
          Text(
            effectiveTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.typography.body.md.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: tokens.textPrimary,
              height: 1.35,
            ),
          ),
          if (card.summary.trim().isNotEmpty) ...[
            const SizedBox(height: 8),
            quoteTarget != null
                ? QuoteSourceScope(target: quoteTarget!, child: summaryWidget)
                : summaryWidget,
          ],
          if (card.links.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [
                for (final link in card.links.take(3))
                  Builder(
                    builder: (chipCtx) {
                      final action = _linkActionFor(chipCtx, link);
                      Widget buildChipBody(bool hovered) => Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: hovered ? tokens.active : tokens.hoverSubtle,
                          borderRadius: BorderRadius.circular(
                            AppVisualTokens.radiusXs,
                          ),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _linkIconFor(link),
                              size: 11,
                              color: hovered
                                  ? tokens.textPrimary
                                  : tokens.textSecondary,
                            ),
                            const SizedBox(width: 4),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 240),
                              child: Text(
                                link,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: hovered
                                      ? tokens.textPrimary
                                      : tokens.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                      if (action == null) return buildChipBody(false);
                      return FocusableInteractiveControl(
                        onTap: action,
                        borderRadius: BorderRadius.circular(
                          AppVisualTokens.radiusXs,
                        ),
                        builder: (context, hovered, _) =>
                            buildChipBody(hovered),
                      );
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          EditorialCardFooter(
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  LucideIcons.squareTerminal,
                  size: 12.5,
                  color: tokens.textTertiary,
                ),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    '@$footerHandle',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: tokens.textTertiary),
                  ),
                ),
              ],
            ),
            actions: showActions
                ? [
                    if (card.planId != null &&
                        context.read<PlansBloc?>() != null &&
                        context.read<ShellLayoutCubit?>() != null)
                      SaButton.custom(
                        key: Key('shell.taskCard.openPlan.${card.planId}'),
                        variant: SaButtonVariant.outline,
                        size: SaButtonSize.xs,
                        mainAxisSize: MainAxisSize.min,
                        onPressed: () => _openPlan(context),
                        child: const Text('查看计划'),
                      ),
                    SaButton.custom(
                      key: Key('shell.taskCard.open.${card.ticketId}'),
                      variant: effectiveNeedsPerson
                          ? SaButtonVariant.primary
                          : SaButtonVariant.secondary,
                      size: SaButtonSize.xs,
                      mainAxisSize: MainAxisSize.min,
                      onPressed: () => _openTicket(context),
                      child: Text(openLabel),
                    ),
                  ]
                : const [],
          ),
        ],
      ),
    );
  }
}
