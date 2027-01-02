import '../../../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/markdown_message_body.dart';
import '../../state/card_summary_formatter.dart';
import '../../state/plan_card_projection.dart';
import 'inline_plan_card_shell.dart';

class InlinePlanNoticeCard extends StatelessWidget {
  final PlanNoticeMeta notice;
  final bool superseded;

  const InlinePlanNoticeCard({
    super.key,
    required this.notice,
    this.superseded = false,
  });

  @override
  Widget build(BuildContext context) {
    return InlinePlanCardShell(
      planId: notice.planId,
      slug: notice.slug,
      snapshotDeleted: notice.deleted,
      cardKeyPrefix: 'shell.conversation.planNotice',
      titleMaxLines: 2,
      titleOverflow: TextOverflow.ellipsis,
      project: (live, isDeleted) => PlanCardProjection.fromPlanNotice(
        notice: notice,
        live: live,
        isDeleted: isDeleted,
        superseded: superseded,
      ),
      metaSegmentsBuilder: (data) {
        final live = data.live;
        final projection = data.projection;
        final completed = superseded
            ? (notice.emittedCompletedTaskCount ?? notice.completedTaskCount)
            : (live?.completedTaskCount ?? notice.completedTaskCount);
        final total = superseded
            ? (notice.emittedTotalTaskCount ?? notice.totalTaskCount)
            : (live?.totalTaskCount ?? notice.totalTaskCount);
        return [
          '@plan:${projection.effectiveSlug}',
          '任务 $completed/$total',
          if (projection.effectiveProject != null)
            '#${projection.effectiveProject}',
          if (superseded) '历史',
        ];
      },
      bodyBuilder: _buildBody,
      actionsBuilder: _buildActions,
    );
  }

  List<Widget> _buildBody(BuildContext context, PlanCardShellData data) {
    if (notice.summary.trim().isEmpty) return const [];
    final theme = context.theme;
    final tokens = context.visualTokens;
    return [
      const SizedBox(height: 6),
      MarkdownMessageBody(
        data: formatCardSummaryMarkdown(notice.summary, maxLines: 4),
        style: theme.typography.body.sm.copyWith(
          fontSize: 13.5,
          height: 1.52,
          color: tokens.textSecondary,
        ),
      ),
    ];
  }

  List<Widget> _buildActions(BuildContext context, PlanCardShellData data) {
    final plansBloc = data.plansBloc;
    if (plansBloc == null) return const [];
    final layoutCubit = data.layoutCubit;
    final projection = data.projection;
    final effectiveSlug = projection.effectiveSlug;
    final canAccept =
        !projection.isDeleted &&
        !superseded &&
        projection.effectiveStatus == PlanStatus.pendingAcceptance;
    final canApproveReapproval =
        projection.isPendingReapproval &&
        projection.effectiveStatus == PlanStatus.pendingReview;

    return [
      if (canApproveReapproval)
        buildPlanCardApproveAutoButton(
          buttonKey: Key('shell.planNotice.approveReapproval.$effectiveSlug'),
          plansBloc: plansBloc,
          planId: notice.planId,
          mutating: data.mutating,
          label: '批准变更并继续',
        ),
      if (canAccept)
        buildPlanCardAcceptButton(
          context,
          buttonKey: Key('shell.planNotice.accept.$effectiveSlug'),
          planId: notice.planId,
          mutating: data.mutating,
        ),
      if (layoutCubit != null)
        buildPlanCardOpenButton(
          buttonKey: Key('shell.planNotice.open.$effectiveSlug'),
          plansBloc: plansBloc,
          layoutCubit: layoutCubit,
          planId: notice.planId,
          label: notice.noticeKind == 'pending_acceptance'
              ? '查看结项总结'
              : '查看计划详情',
        ),
    ];
  }
}
