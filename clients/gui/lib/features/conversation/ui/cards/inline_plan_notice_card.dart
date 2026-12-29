import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:forui/forui.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/theme/app_visual_tokens.dart';
import '../../../../core/widgets/editorial_card_primitives.dart';
import '../../../../core/widgets/markdown_message_body.dart';
import '../../../../core/widgets/status_indicators.dart';
import '../../../plans/state/plans_bloc.dart';
import '../../../plans/ui/plan_accept_hooks_dialog.dart';
import '../../../shell/state/shell_layout_cubit.dart';
import '../../state/card_summary_formatter.dart';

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
              notice.deleted ||
              (notice.planId > 0 &&
                  state.deletedPlanIds.contains(notice.planId)),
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
      isDeleted: notice.deleted,
      mutating: false,
    );
  }

  PlanSummary? _findLivePlan(PlansState state) {
    if (notice.planId > 0) {
      final byId = state.plansById[notice.planId];
      if (byId != null) return byId;
    }
    if (notice.slug.isNotEmpty) {
      return state.plansBySlug[notice.slug];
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
    final effectiveSlug = live?.slug ?? notice.slug;
    final effectiveTitle = live?.title ?? notice.title;
    final effectiveStatus = superseded
        ? (notice.emittedStatus ?? notice.status)
        : (live?.status ?? notice.status);
    final effectiveProject = live != null ? live.project : notice.project;
    final completed = superseded
        ? (notice.emittedCompletedTaskCount ?? notice.completedTaskCount)
        : (live?.completedTaskCount ?? notice.completedTaskCount);
    final total = superseded
        ? (notice.emittedTotalTaskCount ?? notice.totalTaskCount)
        : (live?.totalTaskCount ?? notice.totalTaskCount);
    final effectiveReapprovalReason =
        (live?.pendingReapprovalReason?.trim().isNotEmpty ?? false)
        ? live!.pendingReapprovalReason!.trim()
        : (notice.reapprovalReason?.trim().isNotEmpty ?? false)
        ? notice.reapprovalReason!.trim()
        : null;
    final isReapprovalNotice =
        !isDeleted &&
        !superseded &&
        (notice.noticeKind == 'reapproval_required' ||
            (effectiveStatus == PlanStatus.pendingReview &&
                effectiveReapprovalReason != null));
    final isAttentionNotice =
        !isDeleted &&
        !superseded &&
        (notice.noticeKind == 'attention' ||
            effectiveStatus == PlanStatus.needsAttention);
    final canAccept =
        !isDeleted &&
        !superseded &&
        effectiveStatus == PlanStatus.pendingAcceptance &&
        plansBloc != null;
    final canApproveReapproval =
        isReapprovalNotice &&
        effectiveStatus == PlanStatus.pendingReview &&
        plansBloc != null;

    final badgeLabel = isDeleted
        ? '已删除'
        : isReapprovalNotice
        ? '待重审'
        : effectiveStatus.label;

    final needsHumanAction =
        !isDeleted &&
        !superseded &&
        (isAttentionNotice ||
            isReapprovalNotice ||
            effectiveStatus == PlanStatus.pendingAcceptance ||
            effectiveStatus == PlanStatus.needsAttention ||
            effectiveStatus == PlanStatus.pendingReview);
    final noticeTone = planStatusTone(
      effectiveStatus,
      muted: isDeleted || superseded,
      forceAttention: isReapprovalNotice || isAttentionNotice,
    );
    final noticeIcon = planStatusIcon(
      effectiveStatus,
      muted: isDeleted || superseded,
      forceAttention: isReapprovalNotice || isAttentionNotice,
    );

    return EditorialCardSurface(
      cardKey: Key('shell.conversation.planNotice.$effectiveSlug'),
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
              tone: noticeTone,
              live:
                  !isDeleted &&
                  !superseded &&
                  effectiveStatus == PlanStatus.executing,
              size: 13.5,
              iconOverride: noticeIcon,
            ),
            statusLabel: badgeLabel,
            statusMuted: isDeleted || superseded,
            metaSegments: [
              '@plan:$effectiveSlug',
              '任务 $completed/$total',
              if (effectiveProject != null) '#$effectiveProject',
              if (superseded) '历史',
            ],
          ),
          const SizedBox(height: 10),
          Text(
            effectiveTitle,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.typography.body.md.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: (isDeleted || superseded)
                  ? tokens.textTertiary
                  : tokens.textPrimary,
              height: 1.35,
            ),
          ),
          if (notice.summary.trim().isNotEmpty) ...[
            const SizedBox(height: 6),
            MarkdownMessageBody(
              data: formatCardSummaryMarkdown(notice.summary, maxLines: 4),
              style: theme.typography.body.sm.copyWith(
                fontSize: 13.5,
                height: 1.52,
                color: tokens.textSecondary,
              ),
            ),
          ],
          if (!superseded && effectiveReapprovalReason != null) ...[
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
              (canAccept ||
                  canApproveReapproval ||
                  (plansBloc != null && layoutCubit != null))) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (canApproveReapproval)
                  FButton(
                    key: Key(
                      'shell.planNotice.approveReapproval.$effectiveSlug',
                    ),
                    variant: FButtonVariant.primary,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: mutating
                        ? null
                        : () => plansBloc.add(
                            PlanExecuted(notice.planId, mode: 'auto'),
                          ),
                    child: const Text('批准变更并继续'),
                  ),
                if (canAccept)
                  FButton(
                    key: Key('shell.planNotice.accept.$effectiveSlug'),
                    variant: FButtonVariant.primary,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: mutating
                        ? null
                        : () =>
                              confirmAndAcceptPlanById(context, notice.planId),
                    child: const Text('验收通过'),
                  ),
                if (layoutCubit != null)
                  FButton(
                    key: Key('shell.planNotice.open.$effectiveSlug'),
                    variant: FButtonVariant.secondary,
                    size: FButtonSizeVariant.xs,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () {
                      plansBloc.add(PlanSelected(notice.planId));
                      layoutCubit.openWork(mode: 'plans');
                    },
                    child: Text(
                      notice.noticeKind == 'pending_acceptance'
                          ? '查看结项总结'
                          : '查看计划详情',
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
