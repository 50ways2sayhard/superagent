import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/conversation/state/plan_card_projection.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';

void main() {
  group('findLivePlanSummary', () {
    const planById = PlanSummary(
      id: 10,
      slug: 'auth-v2',
      title: 'Auth V2',
      status: PlanStatus.executing,
      project: 'core',
    );
    const planBySlug = PlanSummary(
      id: 20,
      slug: 'legacy-slug',
      title: 'Legacy Slug Plan',
      status: PlanStatus.pendingReview,
      project: 'web',
    );
    const state = PlansState(plans: [planById, planBySlug]);

    test('resolves by planId first when planId > 0', () {
      expect(
        findLivePlanSummary(state, planId: 10, slug: 'legacy-slug'),
        planById,
      );
    });

    test('falls back to slug when planId is not found or <= 0', () {
      expect(
        findLivePlanSummary(state, planId: 999, slug: 'legacy-slug'),
        planBySlug,
      );
      expect(
        findLivePlanSummary(state, planId: 0, slug: 'legacy-slug'),
        planBySlug,
      );
    });

    test('returns null when neither planId nor slug matches', () {
      expect(
        findLivePlanSummary(state, planId: 999, slug: 'missing-plan'),
        isNull,
      );
      expect(findLivePlanSummary(state, planId: 0, slug: ''), isNull);
    });
  });

  group('isPlanCardDeleted', () {
    test('honors snapshotDeleted even without PlansState', () {
      expect(
        isPlanCardDeleted(null, planId: 10, snapshotDeleted: true),
        isTrue,
      );
      expect(
        isPlanCardDeleted(null, planId: 10, snapshotDeleted: false),
        isFalse,
      );
    });

    test('checks PlansState.deletedPlanIds only when planId > 0', () {
      const state = PlansState(deletedPlanIds: {0, 42});
      expect(
        isPlanCardDeleted(state, planId: 42, snapshotDeleted: false),
        isTrue,
      );
      expect(
        isPlanCardDeleted(state, planId: 7, snapshotDeleted: false),
        isFalse,
      );
      expect(
        isPlanCardDeleted(state, planId: 0, snapshotDeleted: false),
        isFalse,
      );
    });
  });

  group('PlanCardProjection.fromPlanCard', () {
    const baseCard = PlanCardMeta(
      planId: 12,
      slug: 'old-slug',
      title: 'Snapshot Title',
      summary: 'Snapshot summary',
      status: PlanStatus.pendingReview,
      version: 2,
      stepCount: 3,
      project: 'alpha',
      reapprovalReason: '  Snapshot reason  ',
      emittedStatus: PlanStatus.drafting,
      emittedVersion: 1,
      emittedStepCount: 2,
    );

    const livePlan = PlanSummary(
      id: 12,
      slug: 'live-slug',
      title: 'Live Title',
      summary: 'Live summary',
      status: PlanStatus.executing,
      project: 'beta',
      version: 3,
      stepCount: 4,
    );

    test('prefers live plan fields when active and not superseded', () {
      final p = PlanCardProjection.fromPlanCard(
        card: baseCard,
        live: livePlan,
        isDeleted: false,
        superseded: false,
      );

      expect(p.effectiveSlug, 'live-slug');
      expect(p.effectiveTitle, 'Live Title');
      expect(p.effectiveStatus, PlanStatus.executing);
      expect(p.effectiveProject, 'beta');
      // Live plan has null pendingReapprovalReason, clearing stale snapshot reason.
      expect(p.effectiveReapprovalReason, isNull);
      expect(p.isPendingReapproval, isFalse);
      expect(p.showReapprovalBanner, isFalse);
      expect(p.needsHumanAction, isFalse);
      expect(p.statusLabel, PlanStatus.executing.label);
      expect(p.isLiveExecuting, isTrue);
      expect(p.isMuted, isFalse);
      expect(p.noticeKind, isNull);
    });

    test('preserves emittedStatus and mutes when superseded', () {
      final p = PlanCardProjection.fromPlanCard(
        card: baseCard,
        live: livePlan,
        isDeleted: false,
        superseded: true,
      );

      expect(p.effectiveStatus, PlanStatus.drafting);
      expect(p.statusLabel, PlanStatus.drafting.label);
      expect(p.isMuted, isTrue);
      expect(p.isLiveExecuting, isFalse);
      expect(p.needsHumanAction, isFalse);
      expect(p.isPendingReapproval, isFalse);
      expect(p.showReapprovalBanner, isFalse);
    });

    test('marks deleted cards with deleted label and no human action', () {
      final p = PlanCardProjection.fromPlanCard(
        card: baseCard,
        live: null,
        isDeleted: true,
        superseded: false,
      );

      expect(p.isDeleted, isTrue);
      expect(p.isMuted, isTrue);
      expect(p.statusLabel, '已删除');
      expect(p.needsHumanAction, isFalse);
      expect(p.isPendingReapproval, isFalse);
      expect(p.showReapprovalBanner, isFalse);
    });

    test(
      'derives reapproval from live pendingReapprovalReason or snapshot',
      () {
        final fromSnapshot = PlanCardProjection.fromPlanCard(
          card: baseCard,
          live: null,
          isDeleted: false,
          superseded: false,
        );
        expect(fromSnapshot.effectiveReapprovalReason, 'Snapshot reason');
        expect(fromSnapshot.isPendingReapproval, isTrue);
        expect(fromSnapshot.showReapprovalBanner, isTrue);
        expect(fromSnapshot.statusLabel, '待重审');
        expect(fromSnapshot.needsHumanAction, isTrue);
        expect(fromSnapshot.forceAttention, isTrue);

        const liveReapproval = PlanSummary(
          id: 12,
          slug: 'live-slug',
          title: 'Live Title',
          status: PlanStatus.pendingReview,
          pendingReapprovalReason: '  Scope changed  ',
        );
        final fromLive = PlanCardProjection.fromPlanCard(
          card: baseCard,
          live: liveReapproval,
          isDeleted: false,
          superseded: false,
        );
        expect(fromLive.effectiveReapprovalReason, 'Scope changed');
        expect(fromLive.isPendingReapproval, isTrue);
        expect(fromLive.showReapprovalBanner, isTrue);
        expect(fromLive.statusLabel, '待重审');
        expect(fromLive.needsHumanAction, isTrue);
      },
    );
  });

  group('PlanCardProjection.fromPlanNotice', () {
    const baseNotice = PlanNoticeMeta(
      planId: 30,
      slug: 'notice-slug',
      title: 'Notice Title',
      status: PlanStatus.pendingReview,
      noticeKind: 'reapproval_required',
      summary: 'Please review changes',
      project: 'alpha',
      reapprovalReason: '  Notice reason  ',
      emittedStatus: PlanStatus.pendingAcceptance,
    );

    test('preserves noticeKind and reapproval banner derivation', () {
      const liveWithoutReason = PlanSummary(
        id: 30,
        slug: 'notice-live',
        title: 'Notice Live Title',
        status: PlanStatus.pendingReview,
        project: null,
      );
      final p = PlanCardProjection.fromPlanNotice(
        notice: baseNotice,
        live: liveWithoutReason,
        isDeleted: false,
        superseded: false,
      );

      expect(p.noticeKind, 'reapproval_required');
      expect(p.effectiveSlug, 'notice-live');
      expect(p.effectiveTitle, 'Notice Live Title');
      expect(p.effectiveProject, isNull);
      expect(p.effectiveReapprovalReason, 'Notice reason');
      expect(p.isPendingReapproval, isTrue);
      expect(p.showReapprovalBanner, isTrue);
      expect(p.statusLabel, '待重审');
      expect(p.needsHumanAction, isTrue);
      expect(p.forceAttention, isTrue);
    });

    test('preserves attention notice flags', () {
      const attentionNotice = PlanNoticeMeta(
        planId: 31,
        slug: 'attn-plan',
        title: 'Attention Plan',
        status: PlanStatus.executing,
        noticeKind: 'attention',
        summary: 'Blocked step',
      );
      final p = PlanCardProjection.fromPlanNotice(
        notice: attentionNotice,
        live: null,
        isDeleted: false,
        superseded: false,
      );

      expect(p.noticeKind, 'attention');
      expect(p.isAttentionNotice, isTrue);
      expect(p.isPendingReapproval, isFalse);
      expect(p.forceAttention, isTrue);
      expect(p.needsHumanAction, isTrue);
      expect(p.statusLabel, PlanStatus.executing.label);
    });

    test('preserves emittedStatus when superseded and hides banner', () {
      final p = PlanCardProjection.fromPlanNotice(
        notice: baseNotice,
        live: null,
        isDeleted: false,
        superseded: true,
      );

      expect(p.effectiveStatus, PlanStatus.pendingAcceptance);
      expect(p.statusLabel, PlanStatus.pendingAcceptance.label);
      expect(p.isMuted, isTrue);
      expect(p.needsHumanAction, isFalse);
      expect(p.isPendingReapproval, isFalse);
      expect(p.showReapprovalBanner, isFalse);
    });

    test('marks deleted notice with deleted label and muted state', () {
      final p = PlanCardProjection.fromPlanNotice(
        notice: baseNotice,
        live: null,
        isDeleted: true,
        superseded: false,
      );

      expect(p.isDeleted, isTrue);
      expect(p.isMuted, isTrue);
      expect(p.statusLabel, '已删除');
      expect(p.needsHumanAction, isFalse);
      expect(p.isPendingReapproval, isFalse);
      expect(p.isAttentionNotice, isFalse);
    });
  });
}
