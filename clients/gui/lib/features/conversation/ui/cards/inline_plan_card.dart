import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../state/plan_card_projection.dart';
import 'inline_plan_card_shell.dart';

import 'package:superagent_ui/superagent_ui.dart';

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
    return InlinePlanCardShell(
      planId: card.planId,
      slug: card.slug,
      snapshotDeleted: card.deleted,
      cardKeyPrefix: 'shell.conversation.planCard',
      project: (live, isDeleted) => PlanCardProjection.fromPlanCard(
        card: card,
        live: live,
        isDeleted: isDeleted,
        superseded: superseded,
      ),
      metaSegmentsBuilder: (data) {
        final project = data.projection.effectiveProject;
        return [
          if (project != null && project.isNotEmpty) '#$project',
          if (superseded) '历史',
        ];
      },
      bodyBuilder: _buildBody,
      actionsBuilder: _buildActions,
    );
  }

  List<Widget> _buildBody(BuildContext context, PlanCardShellData data) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final live = data.live;
    final projection = data.projection;
    final effectiveSummary = live?.summary ?? card.summary;
    final effectiveVersion = superseded
        ? (card.emittedVersion ?? card.version)
        : (live?.version ?? card.version);
    final effectiveStepCount = superseded
        ? (card.emittedStepCount ?? card.stepCount)
        : (live?.stepCount ?? card.stepCount);
    final totalTaskCount = superseded ? 0 : (live?.totalTaskCount ?? 0);
    final completedTaskCount = superseded ? 0 : (live?.completedTaskCount ?? 0);

    return [
      const SizedBox(height: 4),
      Text(
        '@plan:${projection.effectiveSlug} · v$effectiveVersion · $effectiveStepCount 个步骤${totalTaskCount > 0 ? ' · 任务 $completedTaskCount/$totalTaskCount' : ''}${projection.effectiveProject != null ? ' · ${projection.effectiveProject}' : ''}${superseded ? ' · 历史' : ''}',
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
    ];
  }

  List<Widget> _buildActions(BuildContext context, PlanCardShellData data) {
    final plansBloc = data.plansBloc;
    if (plansBloc == null) return const [];
    final layoutCubit = data.layoutCubit;
    final live = data.live;
    final projection = data.projection;
    final effectiveSlug = projection.effectiveSlug;
    final effectiveStatus = projection.effectiveStatus;
    final effectiveStepCount = superseded
        ? (card.emittedStepCount ?? card.stepCount)
        : (live?.stepCount ?? card.stepCount);
    final backlogTaskCount = superseded ? 0 : (live?.backlogTaskCount ?? 0);
    final hasUnexpandedSteps =
        !superseded &&
        (live != null
            ? live.hasUnexpandedSteps
            : (effectiveStatus == PlanStatus.pendingReview &&
                  effectiveStepCount > 0));
    final isPendingReapproval = projection.isPendingReapproval;
    final canApproveReapproval = isPendingReapproval;
    final canExecute =
        !projection.isDeleted &&
        hasUnexpandedSteps &&
        effectiveStatus != PlanStatus.cancelled &&
        effectiveStatus != PlanStatus.archived;
    final canAccept =
        !projection.isDeleted &&
        effectiveStatus == PlanStatus.pendingAcceptance;
    final canStartBacklog =
        !projection.isDeleted &&
        backlogTaskCount > 0 &&
        effectiveStatus != PlanStatus.cancelled &&
        effectiveStatus != PlanStatus.archived;

    return [
      if (canAccept)
        buildPlanCardAcceptButton(
          context,
          buttonKey: Key('shell.planCard.accept.$effectiveSlug'),
          planId: card.planId,
          mutating: data.mutating,
        ),
      if (canApproveReapproval && !canExecute)
        buildPlanCardApproveAutoButton(
          buttonKey: Key('shell.planCard.approve.$effectiveSlug'),
          plansBloc: plansBloc,
          planId: card.planId,
          mutating: data.mutating,
          label: '批准变更并继续',
        ),
      if (canExecute) ...[
        buildPlanCardApproveAutoButton(
          buttonKey: Key('shell.planCard.approve.$effectiveSlug'),
          plansBloc: plansBloc,
          planId: card.planId,
          mutating: data.mutating,
          label: isPendingReapproval ? '批准变更并继续' : '批准并执行',
        ),
        SaButton.custom(
          key: Key('shell.planCard.backlog.$effectiveSlug'),
          variant: SaButtonVariant.outline,
          size: SaButtonSize.xs,
          mainAxisSize: MainAxisSize.min,
          onPressed: data.mutating
              ? null
              : () => plansBloc.add(PlanExecuted(card.planId, mode: 'backlog')),
          child: const Text('仅生成任务'),
        ),
      ],
      if (canStartBacklog)
        SaButton.custom(
          key: Key('shell.planCard.startBacklog.$effectiveSlug'),
          variant: SaButtonVariant.primary,
          size: SaButtonSize.xs,
          mainAxisSize: MainAxisSize.min,
          onPressed: data.mutating
              ? null
              : () => plansBloc.add(PlanBacklogStarted(card.planId)),
          child: Text('启动待执行任务 ($backlogTaskCount)'),
        ),
      if (layoutCubit != null)
        buildPlanCardOpenButton(
          buttonKey: Key('shell.planCard.open.$effectiveSlug'),
          plansBloc: plansBloc,
          layoutCubit: layoutCubit,
          planId: card.planId,
          label: '查看计划详情',
        ),
    ];
  }
}
