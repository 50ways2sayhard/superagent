import 'package:equatable/equatable.dart';

import '../../../core/models/hub_models.dart';
import '../../plans/state/plans_bloc.dart';

/// Resolves a live [PlanSummary] from [state] by [planId] first, falling back
/// to [slug] when no positive-id match is found.
PlanSummary? findLivePlanSummary(
  PlansState state, {
  required int planId,
  required String slug,
}) {
  if (planId > 0) {
    final byId = state.plansById[planId];
    if (byId != null) return byId;
  }
  if (slug.isNotEmpty) {
    return state.plansBySlug[slug];
  }
  return null;
}

/// Computes whether a plan card or notice snapshot should be treated as
/// deleted, combining its persisted [snapshotDeleted] flag with live
/// [PlansState.deletedPlanIds].
bool isPlanCardDeleted(
  PlansState? state, {
  required int planId,
  required bool snapshotDeleted,
}) {
  return snapshotDeleted ||
      (state != null && planId > 0 && state.deletedPlanIds.contains(planId));
}

String? _trimOrNull(String? raw) {
  final trimmed = raw?.trim();
  return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
}

/// Pure presentation projection shared by `InlinePlanCard` and
/// `InlinePlanNoticeCard`.
class PlanCardProjection extends Equatable {
  final int planId;
  final bool isDeleted;
  final bool superseded;
  final String effectiveSlug;
  final String effectiveTitle;
  final PlanStatus effectiveStatus;
  final String? effectiveProject;
  final String? effectiveReapprovalReason;
  final bool isPendingReapproval;
  final bool isAttentionNotice;
  final bool needsHumanAction;
  final String statusLabel;
  final bool showReapprovalBanner;
  final String? noticeKind;

  const PlanCardProjection({
    required this.planId,
    required this.isDeleted,
    required this.superseded,
    required this.effectiveSlug,
    required this.effectiveTitle,
    required this.effectiveStatus,
    required this.effectiveProject,
    required this.effectiveReapprovalReason,
    required this.isPendingReapproval,
    required this.isAttentionNotice,
    required this.needsHumanAction,
    required this.statusLabel,
    required this.showReapprovalBanner,
    this.noticeKind,
  });

  bool get isMuted => isDeleted || superseded;

  bool get isLiveExecuting =>
      !isDeleted && !superseded && effectiveStatus == PlanStatus.executing;

  bool get forceAttention => isPendingReapproval || isAttentionNotice;

  /// Projects a [PlanCardMeta] against an optional [live] plan summary.
  factory PlanCardProjection.fromPlanCard({
    required PlanCardMeta card,
    required PlanSummary? live,
    required bool isDeleted,
    required bool superseded,
  }) {
    final effectiveSlug = live?.slug ?? card.slug;
    final effectiveTitle = live?.title ?? card.title;
    final effectiveStatus = superseded
        ? (card.emittedStatus ?? card.status)
        : (live?.status ?? card.status);
    final effectiveProject = live != null ? live.project : card.project;
    final effectiveReapprovalReason = live != null
        ? _trimOrNull(live.pendingReapprovalReason)
        : _trimOrNull(card.reapprovalReason);
    final isPendingReapproval =
        !isDeleted &&
        !superseded &&
        effectiveStatus == PlanStatus.pendingReview &&
        effectiveReapprovalReason != null;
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

    return PlanCardProjection(
      planId: card.planId,
      isDeleted: isDeleted,
      superseded: superseded,
      effectiveSlug: effectiveSlug,
      effectiveTitle: effectiveTitle,
      effectiveStatus: effectiveStatus,
      effectiveProject: effectiveProject,
      effectiveReapprovalReason: effectiveReapprovalReason,
      isPendingReapproval: isPendingReapproval,
      isAttentionNotice: false,
      needsHumanAction: needsHumanAction,
      statusLabel: statusLabel,
      showReapprovalBanner: isPendingReapproval,
    );
  }

  /// Projects a [PlanNoticeMeta] against an optional [live] plan summary,
  /// preserving notice-specific flags such as [PlanNoticeMeta.noticeKind].
  factory PlanCardProjection.fromPlanNotice({
    required PlanNoticeMeta notice,
    required PlanSummary? live,
    required bool isDeleted,
    required bool superseded,
  }) {
    final effectiveSlug = live?.slug ?? notice.slug;
    final effectiveTitle = live?.title ?? notice.title;
    final effectiveStatus = superseded
        ? (notice.emittedStatus ?? notice.status)
        : (live?.status ?? notice.status);
    final effectiveProject = live != null ? live.project : notice.project;
    final effectiveReapprovalReason =
        _trimOrNull(live?.pendingReapprovalReason) ??
        _trimOrNull(notice.reapprovalReason);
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
    final statusLabel = isDeleted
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

    return PlanCardProjection(
      planId: notice.planId,
      isDeleted: isDeleted,
      superseded: superseded,
      effectiveSlug: effectiveSlug,
      effectiveTitle: effectiveTitle,
      effectiveStatus: effectiveStatus,
      effectiveProject: effectiveProject,
      effectiveReapprovalReason: effectiveReapprovalReason,
      isPendingReapproval: isReapprovalNotice,
      isAttentionNotice: isAttentionNotice,
      needsHumanAction: needsHumanAction,
      statusLabel: statusLabel,
      showReapprovalBanner: !superseded && effectiveReapprovalReason != null,
      noticeKind: notice.noticeKind,
    );
  }

  @override
  List<Object?> get props => [
    planId,
    isDeleted,
    superseded,
    effectiveSlug,
    effectiveTitle,
    effectiveStatus,
    effectiveProject,
    effectiveReapprovalReason,
    isPendingReapproval,
    isAttentionNotice,
    needsHumanAction,
    statusLabel,
    showReapprovalBanner,
    noticeKind,
  ];
}
