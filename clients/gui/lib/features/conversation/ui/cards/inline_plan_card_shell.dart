import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/editorial_card_primitives.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../plans/ui/plan_accept_hooks_dialog.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../state/plan_card_projection.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Resolved inputs passed to [InlinePlanCardShell] builders after subscribing
/// to [PlansBloc] and projecting the live plan state.
class PlanCardShellData {
  final PlansBloc? plansBloc;
  final ShellLayoutCubit? layoutCubit;
  final PlanSummary? live;
  final PlanCardProjection projection;
  final bool mutating;

  const PlanCardShellData({
    required this.plansBloc,
    required this.layoutCubit,
    required this.live,
    required this.projection,
    required this.mutating,
  });
}

/// Shared UI shell for conversation plan cards and plan notice cards.
///
/// Subscribes narrowly to [PlansBloc] via [BlocSelector] (preserving zero
/// rebuilds on unrelated plan activity updates), renders the shared
/// [EditorialCardSurface], [EditorialMetaHeader], title, reapproval banner,
/// and action button [Wrap].
class InlinePlanCardShell extends StatelessWidget {
  final int planId;
  final String slug;
  final bool snapshotDeleted;
  final String cardKeyPrefix;
  final int? titleMaxLines;
  final TextOverflow? titleOverflow;
  final PlanCardProjection Function(PlanSummary? live, bool isDeleted) project;
  final List<String> Function(PlanCardShellData data) metaSegmentsBuilder;
  final List<Widget> Function(BuildContext context, PlanCardShellData data)
  bodyBuilder;
  final List<Widget> Function(BuildContext context, PlanCardShellData data)
  actionsBuilder;

  const InlinePlanCardShell({
    super.key,
    required this.planId,
    required this.slug,
    required this.snapshotDeleted,
    required this.cardKeyPrefix,
    this.titleMaxLines,
    this.titleOverflow,
    required this.project,
    required this.metaSegmentsBuilder,
    required this.bodyBuilder,
    required this.actionsBuilder,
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
          live: findLivePlanSummary(state, planId: planId, slug: slug),
          isDeleted: isPlanCardDeleted(
            state,
            planId: planId,
            snapshotDeleted: snapshotDeleted,
          ),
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
      isDeleted: snapshotDeleted,
      mutating: false,
    );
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
    final projection = project(live, isDeleted);
    final data = PlanCardShellData(
      plansBloc: plansBloc,
      layoutCubit: layoutCubit,
      live: live,
      projection: projection,
      mutating: mutating,
    );

    final cardTone = planStatusTone(
      projection.effectiveStatus,
      muted: projection.isMuted,
      forceAttention: projection.forceAttention,
    );
    final cardIcon = planStatusIcon(
      projection.effectiveStatus,
      muted: projection.isMuted,
      forceAttention: projection.forceAttention,
    );
    final actions = !projection.isDeleted && !projection.superseded
        ? actionsBuilder(context, data)
        : const <Widget>[];

    return EditorialCardSurface(
      cardKey: Key('$cardKeyPrefix.${projection.effectiveSlug}'),
      variant: projection.needsHumanAction
          ? EditorialCardVariant.elevated
          : EditorialCardVariant.soft,
      radius: SaTokens.radiusDefault,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          EditorialMetaHeader(
            leading: StatusIcon(
              tone: cardTone,
              live: projection.isLiveExecuting,
              size: 13.5,
              iconOverride: cardIcon,
            ),
            statusLabel: projection.statusLabel,
            statusMuted: projection.isMuted,
            metaSegments: metaSegmentsBuilder(data),
          ),
          const SizedBox(height: 10),
          Text(
            projection.effectiveTitle,
            maxLines: titleMaxLines,
            overflow: titleOverflow,
            style: theme.typography.body.md.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: projection.isMuted
                  ? tokens.textTertiary
                  : tokens.textPrimary,
              height: 1.35,
            ),
          ),
          ...bodyBuilder(context, data),
          if (projection.showReapprovalBanner &&
              projection.effectiveReapprovalReason != null) ...[
            const SizedBox(height: 8),
            // live-region-static
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.dangerSurface,
                borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
              ),
              child: Text(
                '重审原因：${projection.effectiveReapprovalReason}',
                style: theme.typography.body.xs.copyWith(
                  color: tokens.dangerText,
                  height: 1.45,
                ),
              ),
            ),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 6, children: actions),
          ],
        ],
      ),
    );
  }
}

/// Builds the shared primary accept button wired to [confirmAndAcceptPlanById]
/// (which checks plan hooks and dispatches [PlanAccepted]).
Widget buildPlanCardAcceptButton(
  BuildContext context, {
  required Key buttonKey,
  required int planId,
  required bool mutating,
}) {
  return SaButton.custom(
    key: buttonKey,
    variant: SaButtonVariant.primary,
    size: SaButtonSize.xs,
    mainAxisSize: MainAxisSize.min,
    onPressed: mutating
        ? null
        : () => confirmAndAcceptPlanById(context, planId),
    child: const Text('验收通过'),
  );
}

/// Builds the shared primary approve/execute button dispatching
/// [PlanExecuted] with `mode: 'auto'`.
Widget buildPlanCardApproveAutoButton({
  required Key buttonKey,
  required PlansBloc plansBloc,
  required int planId,
  required bool mutating,
  required String label,
}) {
  return SaButton.custom(
    key: buttonKey,
    variant: SaButtonVariant.primary,
    size: SaButtonSize.xs,
    mainAxisSize: MainAxisSize.min,
    onPressed: mutating
        ? null
        : () => plansBloc.add(PlanExecuted(planId, mode: 'auto')),
    child: Text(label),
  );
}

/// Builds the shared secondary button that selects the plan via [PlanSelected]
/// and switches the shell to Work → Plans mode via [ShellLayoutCubit.openWork].
Widget buildPlanCardOpenButton({
  required Key buttonKey,
  required PlansBloc plansBloc,
  required ShellLayoutCubit layoutCubit,
  required int planId,
  required String label,
}) {
  return SaButton.custom(
    key: buttonKey,
    variant: SaButtonVariant.secondary,
    size: SaButtonSize.xs,
    mainAxisSize: MainAxisSize.min,
    onPressed: () {
      plansBloc.add(PlanSelected(planId));
      layoutCubit.openWork(mode: 'plans');
    },
    child: Text(label),
  );
}
