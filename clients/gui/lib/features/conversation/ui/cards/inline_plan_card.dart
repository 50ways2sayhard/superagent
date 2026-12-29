import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/editorial_card_primitives.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../plans/ui/plan_accept_hooks_dialog.dart';
import '../../../shell/state/shell_layout_cubit.dart';

class InlinePlanCard extends StatelessWidget {
  final PlanCardMeta card;
  final bool superseded;

  const InlinePlanCard({
    super.key,
    required this.card,
    this.superseded = false,
  });

  @override
  Widget build(BuildContext context) {
    final plansBloc = context.read<PlansBloc?>();
    if (plansBloc != null) {
      return BlocSelector<
        PlansBloc,
        PlansState,
        ({PlanSummary? live, bool isDeleted, bool mutating})
      >(
        bloc: plansBloc,
        selector: (state) => (
          live: _findLivePlan(state),
          isDeleted:
              card.deleted ||
              (card.planId > 0 && state.deletedPlanIds.contains(card.planId)),
          mutating: state.mutating,
        ),
        builder: (ctx, slice) => _buildCard(
          ctx,
          plansBloc,
          live: slice.live,
          isDeleted: slice.isDeleted,
          mutating: slice.mutating,
        ),
      );
    }
    return _buildCard(
      context,
      null,
      live: null,
      isDeleted: card.deleted,
      mutating: false,
    );
  }

  PlanSummary? _findLivePlan(PlansState state) {
    if (card.planId > 0) {
      final byId = state.plansById[card.planId];
      if (byId != null) return byId;
    }
    if (card.slug.isNotEmpty) {
      return state.plansBySlug[card.slug];
    }
    return null;
  }

  Widget _buildCard(
    BuildContext context,
    PlansBloc? plansBloc, {
    required PlanSummary? live,
    required bool isDeleted,
    required bool mutating,
  }) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final layoutCubit = context.read<ShellLayoutCubit?>();
    final effectiveSlug = live?.slug ?? card.slug;
    final effectiveTitle = live?.title ?? card.title;
    final effectiveSummary = live?.summary ?? card.summary;
    final effectiveStatus = superseded
        ? (card.emittedStatus ?? card.status)
        : (live?.status ?? card.status);
    final effectiveVersion = superseded
        ? (card.emittedVersion ?? card.version)
        : (live?.version ?? card.version);
    final effectiveStepCount = superseded
        ? (card.emittedStepCount ?? card.stepCount)
        : (live?.stepCount ?? card.stepCount);
    final effectiveProject = live != null ? live.project : card.project;
    final effectiveReapprovalReason = live != null
        ? (live.pendingReapprovalReason?.trim().isNotEmpty == true
              ? live.pendingReapprovalReason!.trim()
              : null)
        : (card.reapprovalReason?.trim().isNotEmpty == true
              ? card.reapprovalReason!.trim()
              : null);
    final isPendingReapproval =
        !isDeleted &&
        !superseded &&
        effectiveStatus == PlanStatus.pendingReview &&
        effectiveReapprovalReason != null;
    final totalTaskCount = superseded ? 0 : (live?.totalTaskCount ?? 0);
    final completedTaskCount = superseded ? 0 : (live?.completedTaskCount ?? 0);
    final backlogTaskCount = superseded ? 0 : (live?.backlogTaskCount ?? 0);
    final hasUnexpandedSteps =
        !superseded &&
        (live != null
            ? live.hasUnexpandedSteps
            : (effectiveStatus == PlanStatus.pendingReview &&
                  effectiveStepCount > 0));
    final canApproveReapproval = isPendingReapproval && plansBloc != null;
    final canExecute =
        !isDeleted &&
        hasUnexpandedSteps &&
        effectiveStatus != PlanStatus.cancelled &&
        effectiveStatus != PlanStatus.archived &&
        plansBloc != null;
    final canAccept =
        !isDeleted &&
        effectiveStatus == PlanStatus.pendingAcceptance &&
        plansBloc != null;
    final canStartBacklog =
        !isDeleted &&
        backlogTaskCount > 0 &&
        effectiveStatus != PlanStatus.cancelled &&
        effectiveStatus != PlanStatus.archived &&
        plansBloc != null;

    final statusLabel = isDeleted
        ? '已删除'
        : isPendingReapproval
        ? '待重审'
        : effectiveStatus.label;
    final needsHumanAction =
        !isDeleted &&
        !superseded &&
        (isPendingReapproval ||
            effectiveStatus == PlanStatus.pendingReview ||
            effectiveStatus == PlanStatus.pendingAcceptance ||
            effectiveStatus == PlanStatus.needsAttention);
    final cardTone = planStatusTone(
      effectiveStatus,
      muted: isDeleted || superseded,
      forceAttention: isPendingReapproval,
    );
    final cardIcon = planStatusIcon(
      effectiveStatus,
      muted: isDeleted || superseded,
      forceAttention: isPendingReapproval,
    );

    return EditorialCardSurface(
      cardKey: Key('shell.conversation.planCard.$effectiveSlug'),
      variant: needsHumanAction
          ? EditorialCardVariant.elevated
          : EditorialCardVariant.soft,
      radius: 16.0,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EditorialMetaHeader(
            leading: StatusIcon(
              tone: cardTone,
              live:
                  !isDeleted &&
                  !superseded &&
                  effectiveStatus == PlanStatus.executing,
              size: 13.5,
              iconOverride: cardIcon,
            ),
            statusLabel: statusLabel,
            statusMuted: isDeleted || superseded,
            metaSegments: [
              if (effectiveProject != null && effectiveProject.isNotEmpty)
                '#$effectiveProject',
              if (superseded) '历史',
            ],
          ),
          const SizedBox(height: 10),
          Text(
            effectiveTitle,
            style: theme.typography.body.md.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: isDeleted || superseded
                  ? tokens.textTertiary
                  : tokens.textPrimary,
              height: 1.35,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '@plan:$effectiveSlug · v$effectiveVersion · $effectiveStepCount 个步骤${totalTaskCount > 0 ? ' · 任务 $completedTaskCount/$totalTaskCount' : ''}${effectiveProject != null ? ' · $effectiveProject' : ''}${superseded ? ' · 历史' : ''}',
            style: theme.typography.body.xs.copyWith(
              fontSize: 12,
              color: tokens.textTertiary,
            ),
          ),
          if (effectiveSummary.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              effectiveSummary,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.typography.body.xs.copyWith(
                fontSize: 13,
                color: tokens.textSecondary,
                height: 1.45,
              ),
            ),
          ],
          if (isPendingReapproval) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.dangerSurface,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              ),
              child: Text(
                '重审原因：$effectiveReapprovalReason',
                style: theme.typography.body.xs.copyWith(
                  color: tokens.dangerText,
                  height: 1.45,
                ),
              ),
            ),
          ],
          if (!isDeleted &&
              !superseded &&
              (canApproveReapproval ||
                  canExecute ||
                  canAccept ||
                  canStartBacklog ||
                  (plansBloc != null && layoutCubit != null))) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (canAccept)
                  FButton(
                    key: Key('shell.planCard.accept.$effectiveSlug'),
                    variant: FButtonVariant.primary,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: mutating
                        ? null
                        : () => confirmAndAcceptPlanById(context, card.planId),
                    child: const Text('验收通过'),
                  ),
                if (canApproveReapproval && !canExecute)
                  FButton(
                    key: Key('shell.planCard.approve.$effectiveSlug'),
                    variant: FButtonVariant.primary,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: mutating
                        ? null
                        : () => plansBloc.add(
                            PlanExecuted(card.planId, mode: 'auto'),
                          ),
                    child: const Text('批准变更并继续'),
                  ),
                if (canExecute) ...[
                  FButton(
                    key: Key('shell.planCard.approve.$effectiveSlug'),
                    variant: FButtonVariant.primary,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: mutating
                        ? null
                        : () => plansBloc.add(
                            PlanExecuted(card.planId, mode: 'auto'),
                          ),
                    child: Text(isPendingReapproval ? '批准变更并继续' : '批准并执行'),
                  ),
                  FButton(
                    key: Key('shell.planCard.backlog.$effectiveSlug'),
                    variant: FButtonVariant.outline,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: mutating
                        ? null
                        : () => plansBloc.add(
                            PlanExecuted(card.planId, mode: 'backlog'),
                          ),
                    child: const Text('仅生成任务'),
                  ),
                ],
                if (canStartBacklog)
                  FButton(
                    key: Key('shell.planCard.startBacklog.$effectiveSlug'),
                    variant: FButtonVariant.primary,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: mutating
                        ? null
                        : () => plansBloc.add(PlanBacklogStarted(card.planId)),
                    child: Text('启动待执行任务 ($backlogTaskCount)'),
                  ),
                if (layoutCubit != null)
                  FButton(
                    key: Key('shell.planCard.open.$effectiveSlug'),
                    variant: FButtonVariant.secondary,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () {
                      plansBloc.add(PlanSelected(card.planId));
                      layoutCubit.openWork(mode: 'plans');
                    },
                    child: const Text('查看计划详情'),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
