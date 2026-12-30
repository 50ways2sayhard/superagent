import 'package:equatable/equatable.dart';

import '../../../core/models/hub_models.dart';

/// Category of an unsnoozed human-attention item tracked by [AttentionSummary].
enum AttentionItemKind { ticket, plan, proposal, question }

/// Deduplicated human-attention entry suitable for diffing and native desktop
/// notification dispatch.
class AttentionItem extends Equatable {
  final String key;
  final AttentionItemKind kind;
  final String targetId;
  final String title;
  final String? subtitle;
  final String? project;
  final String? conversationTargetId;

  const AttentionItem({
    required this.key,
    required this.kind,
    required this.targetId,
    required this.title,
    this.subtitle,
    this.project,
    this.conversationTargetId,
  });

  @override
  List<Object?> get props => [
    key,
    kind,
    targetId,
    title,
    subtitle,
    project,
    conversationTargetId,
  ];
}

/// Unified, deduplicated attention summary across live Tickets, Plans,
/// Question cards, and Control Proposals, excluding archived, completed,
/// superseded, agent-targeted, or currently-snoozed items.
class AttentionSummary {
  final int totalCount;
  final Map<String, int> byProject;
  final Map<String, AttentionItem> items;

  const AttentionSummary({
    required this.totalCount,
    required this.byProject,
    this.items = const {},
  });

  static const empty = AttentionSummary(
    totalCount: 0,
    byProject: {},
    items: {},
  );

  int countForProject(String projectName) => byProject[projectName] ?? 0;

  /// Count of pending attention items outside [activeProjectScope] (including
  /// items with a different project attribution; un-scoped items in main
  /// session do not get a distinct project bucket unless attributed).
  int hiddenInOtherProjects(String? activeProjectScope) {
    final scope = activeProjectScope?.trim();
    if (scope == null || scope.isEmpty) return 0;
    var hidden = 0;
    for (final entry in byProject.entries) {
      if (entry.key != scope) {
        hidden += entry.value;
      }
    }
    return hidden;
  }
}

bool isPlanTerminal(PlanStatus status) =>
    status == PlanStatus.archived ||
    status == PlanStatus.completed ||
    status == PlanStatus.cancelled;

bool _isPlanCardRelevant(PlanStatus status) =>
    status == PlanStatus.pendingReview ||
    status == PlanStatus.pendingAcceptance ||
    status == PlanStatus.needsAttention;

/// Merges Hub-reported open human question counts per plan with unsnoozed
/// pending human `questionCard`s currently visible in [conversationItems].
Map<int, int> effectivePendingPlanQuestionCounts({
  Map<int, int> pendingPlanHumanQuestionCounts = const {},
  List<ConversationItemView> conversationItems = const [],
  int? nowMs,
}) {
  final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final counts = <int, int>{};
  for (final entry in pendingPlanHumanQuestionCounts.entries) {
    if (entry.value > 0) {
      counts[entry.key] = entry.value;
    }
  }
  final seenQuestionIds = <String>{};
  final seenByPlan = <int, int>{};
  for (final item in conversationItems) {
    final q = item.questionCard;
    if (q == null ||
        !q.isPending ||
        q.isAgentTargeted ||
        q.isSnoozedAt(effectiveNow)) {
      continue;
    }
    final planId = q.planId;
    if (planId == null || planId <= 0) continue;
    if (!seenQuestionIds.add(q.questionId)) continue;
    seenByPlan[planId] = (seenByPlan[planId] ?? 0) + 1;
  }
  for (final entry in seenByPlan.entries) {
    final prev = counts[entry.key] ?? 0;
    if (entry.value > prev) {
      counts[entry.key] = entry.value;
    }
  }
  return counts;
}

/// Returns whether [plan] requires human attention (either via its status or
/// via an open unsnoozed human question attached to the plan).
bool planNeedsPersonAttention(
  PlanSummary plan, {
  Set<int> deletedPlanIds = const {},
  Map<int, int> pendingPlanHumanQuestionCounts = const {},
}) {
  if (deletedPlanIds.contains(plan.id) || isPlanTerminal(plan.status)) {
    return false;
  }
  return plan.status.needsPerson ||
      (pendingPlanHumanQuestionCounts[plan.id] ?? 0) > 0;
}

/// Ticket IDs linked as `planningTicketId` on plans that currently represent
/// human-attention items (active or snoozed), so legacy unclosed planning
/// tickets are not double-counted or resurrected when their plan is snoozed.
Set<String> coveredPlanningTicketIds({
  required List<PlanSummary> plans,
  Set<int> deletedPlanIds = const {},
  Map<int, int> pendingPlanHumanQuestionCounts = const {},
}) {
  final ids = <String>{};
  for (final p in plans) {
    if (!planNeedsPersonAttention(
      p,
      deletedPlanIds: deletedPlanIds,
      pendingPlanHumanQuestionCounts: pendingPlanHumanQuestionCounts,
    )) {
      continue;
    }
    final tid = p.planningTicketId?.trim();
    if (tid != null && tid.isNotEmpty) {
      ids.add(tid);
    }
  }
  return ids;
}

class _AttentionSummaryCacheEntry {
  final List<TicketSummary> tickets;
  final List<PlanSummary> plans;
  final List<ConversationItemView> conversationItems;
  final Set<int> deletedPlanIds;
  final Map<int, int> pendingPlanHumanQuestionCounts;
  final int computedAtMs;
  final int? nextExpiryMs;
  final AttentionSummary result;

  const _AttentionSummaryCacheEntry({
    required this.tickets,
    required this.plans,
    required this.conversationItems,
    required this.deletedPlanIds,
    required this.pendingPlanHumanQuestionCounts,
    required this.computedAtMs,
    required this.nextExpiryMs,
    required this.result,
  });

  bool matches({
    required List<TicketSummary> tickets,
    required List<PlanSummary> plans,
    required List<ConversationItemView> conversationItems,
    required Set<int> deletedPlanIds,
    required Map<int, int> pendingPlanHumanQuestionCounts,
    required int effectiveNow,
  }) {
    if (!identical(this.tickets, tickets) ||
        !identical(this.plans, plans) ||
        !identical(this.conversationItems, conversationItems) ||
        !identical(this.deletedPlanIds, deletedPlanIds) ||
        !identical(
          this.pendingPlanHumanQuestionCounts,
          pendingPlanHumanQuestionCounts,
        )) {
      return false;
    }
    if (effectiveNow < computedAtMs) return false;
    final expiry = nextExpiryMs;
    if (expiry != null && effectiveNow >= expiry) return false;
    return true;
  }
}

const int _kAttentionSummaryCacheCapacity = 4;
final List<_AttentionSummaryCacheEntry> _attentionSummaryCache =
    <_AttentionSummaryCacheEntry>[];

/// Counter incremented each time [computeAttentionSummary] performs a full scan
/// (cache miss). Intended for test verification of memoization.
int debugAttentionSummaryComputeCount = 0;

/// Clears the [computeAttentionSummary] memoization cache and resets
/// [debugAttentionSummaryComputeCount]. Intended for tests.
void debugResetAttentionSummaryCache() {
  _attentionSummaryCache.clear();
  debugAttentionSummaryComputeCount = 0;
}

AttentionSummary computeAttentionSummary({
  required List<TicketSummary> tickets,
  required List<PlanSummary> plans,
  required List<ConversationItemView> conversationItems,
  Set<int> deletedPlanIds = const {},
  Map<int, int> pendingPlanHumanQuestionCounts = const {},
  int? nowMs,
}) {
  final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  for (var i = _attentionSummaryCache.length - 1; i >= 0; i--) {
    final entry = _attentionSummaryCache[i];
    if (entry.matches(
      tickets: tickets,
      plans: plans,
      conversationItems: conversationItems,
      deletedPlanIds: deletedPlanIds,
      pendingPlanHumanQuestionCounts: pendingPlanHumanQuestionCounts,
      effectiveNow: effectiveNow,
    )) {
      return entry.result;
    }
  }

  debugAttentionSummaryComputeCount++;
  int? nextExpiryMs;
  void noteFutureExpiry(int? timestampMs) {
    if (timestampMs == null || timestampMs <= effectiveNow) return;
    if (nextExpiryMs == null || timestampMs < nextExpiryMs!) {
      nextExpiryMs = timestampMs;
    }
  }

  final seenKeys = <String>{};
  final byProject = <String, int>{};
  final items = <String, AttentionItem>{};

  final ticketById = <String, TicketSummary>{for (final t in tickets) t.id: t};
  final planById = <int, PlanSummary>{for (final p in plans) p.id: p};

  final mergedPlanQuestions = effectivePendingPlanQuestionCounts(
    pendingPlanHumanQuestionCounts: pendingPlanHumanQuestionCounts,
    conversationItems: conversationItems,
    nowMs: effectiveNow,
  );
  final coveredPlanningIds = coveredPlanningTicketIds(
    plans: plans,
    deletedPlanIds: deletedPlanIds,
    pendingPlanHumanQuestionCounts: mergedPlanQuestions,
  );

  void record(
    String key,
    String? projectName, {
    required AttentionItemKind kind,
    required String targetId,
    required String title,
    String? subtitle,
    String? conversationTargetId,
  }) {
    if (!seenKeys.add(key)) return;
    final p = projectName?.trim();
    final normalizedProject = (p != null && p.isNotEmpty) ? p : null;
    if (normalizedProject != null) {
      byProject[normalizedProject] = (byProject[normalizedProject] ?? 0) + 1;
    }
    items[key] = AttentionItem(
      key: key,
      kind: kind,
      targetId: targetId,
      title: title,
      subtitle: subtitle,
      project: normalizedProject,
      conversationTargetId: conversationTargetId,
    );
  }

  // Pass 1: Live Plans.
  for (final p in plans) {
    noteFutureExpiry(p.snoozedUntil);
    if (!planNeedsPersonAttention(
          p,
          deletedPlanIds: deletedPlanIds,
          pendingPlanHumanQuestionCounts: mergedPlanQuestions,
        ) ||
        p.isSnoozedAt(effectiveNow)) {
      continue;
    }
    final planTitle = p.title.trim().isNotEmpty
        ? p.title.trim()
        : (p.slug.trim().isNotEmpty ? p.slug.trim() : '计划 #${p.id}');
    record(
      'plan:${p.id}',
      p.project,
      kind: AttentionItemKind.plan,
      targetId: '${p.id}',
      title: planTitle,
      subtitle: p.status.needsPerson ? p.status.label : '待回答',
    );
  }

  // Pass 2: Live Tickets (excluding legacy planning tickets already represented
  // by an attention Plan).
  for (final t in tickets) {
    noteFutureExpiry(t.snoozedUntil);
    if (t.phase.isInactive ||
        !t.phase.needsPerson ||
        t.isSnoozedAt(effectiveNow) ||
        coveredPlanningIds.contains(t.id)) {
      continue;
    }
    final ticketTitle = t.title.trim().isNotEmpty
        ? t.title.trim()
        : (t.shortName.trim().isNotEmpty ? t.shortName.trim() : t.id);
    record(
      'ticket:${t.id}',
      t.projectLabel,
      kind: AttentionItemKind.ticket,
      targetId: t.id,
      title: ticketTitle,
      subtitle: t.displayPhaseLabel,
    );
  }

  // Pass 3a: Latest plan card / notice per plan in conversation when `plans`
  // list has not yet hydrated it.
  final latestPlanMsgIdByPlan = <int, int>{};
  for (final item in conversationItems) {
    final pid = item.planCard?.planId ?? item.planNotice?.planId;
    if (pid != null && pid > 0) {
      final prev = latestPlanMsgIdByPlan[pid];
      if (prev == null || item.id > prev) {
        latestPlanMsgIdByPlan[pid] = item.id;
      }
    }
  }

  for (final item in conversationItems) {
    final pid = item.planCard?.planId ?? item.planNotice?.planId;
    if (pid != null &&
        pid > 0 &&
        latestPlanMsgIdByPlan[pid] == item.id &&
        !planById.containsKey(pid) &&
        !deletedPlanIds.contains(pid)) {
      final cardStatus =
          item.planCard?.status ??
          item.planNotice?.status ??
          PlanStatus.unknown;
      final cardDeleted =
          (item.planCard?.deleted ?? false) ||
          (item.planNotice?.deleted ?? false);
      if (!cardDeleted && _isPlanCardRelevant(cardStatus)) {
        final proj = item.planCard?.project ?? item.planNotice?.project;
        final rawTitle = item.planCard?.title ?? item.planNotice?.title ?? '';
        final rawSlug = item.planCard?.slug ?? item.planNotice?.slug ?? '';
        final planTitle = rawTitle.trim().isNotEmpty
            ? rawTitle.trim()
            : (rawSlug.trim().isNotEmpty ? rawSlug.trim() : '计划 #$pid');
        record(
          'plan:$pid',
          proj,
          kind: AttentionItemKind.plan,
          targetId: '$pid',
          title: planTitle,
          subtitle: cardStatus.label,
        );
      }
    }
  }

  // Pass 3b: Pending proposals & human questions in conversation, deduplicating
  // any item already represented by its owning ticket or plan.
  for (final item in conversationItems) {
    final convTarget = item.id > 0 ? 'conv:${item.id}' : null;
    for (final prop in item.allProposalCards) {
      if (!prop.isPending) continue;
      if (prop.expiresAt > 0) {
        noteFutureExpiry(prop.expiresAt);
        if (prop.expiresAt <= effectiveNow) continue;
      }
      final propTitle = prop.summary.trim().isNotEmpty
          ? prop.summary.trim()
          : '待确认操作';
      final tid = prop.sourceTicketId?.trim();
      if (tid != null && tid.isNotEmpty) {
        if (coveredPlanningIds.contains(tid) ||
            seenKeys.contains('ticket:$tid')) {
          continue;
        }
        final sourceTicket = ticketById[tid];
        if (sourceTicket != null &&
            (sourceTicket.phase.isInactive ||
                sourceTicket.isSnoozedAt(effectiveNow))) {
          continue;
        }
        record(
          'proposal:${prop.proposalId}',
          sourceTicket?.projectLabel,
          kind: AttentionItemKind.proposal,
          targetId: prop.proposalId,
          title: propTitle,
          subtitle: '待确认提案',
          conversationTargetId: convTarget,
        );
      } else {
        record(
          'proposal:${prop.proposalId}',
          null,
          kind: AttentionItemKind.proposal,
          targetId: prop.proposalId,
          title: propTitle,
          subtitle: '待确认提案',
          conversationTargetId: convTarget,
        );
      }
    }

    final q = item.questionCard;
    if (q != null && q.isPending && !q.isAgentTargeted) {
      noteFutureExpiry(q.snoozedUntil);
    }
    if (q == null ||
        !q.isPending ||
        q.isAgentTargeted ||
        q.isSnoozedAt(effectiveNow)) {
      continue;
    }
    final questionTitle = (q.title?.trim().isNotEmpty ?? false)
        ? q.title!.trim()
        : (q.questions.isNotEmpty && q.questions.first.prompt.trim().isNotEmpty
              ? q.questions.first.prompt.trim()
              : '待回答问题');
    final tid = q.ticketId?.trim();
    final matchedTicket = (tid != null && tid.isNotEmpty)
        ? ticketById[tid]
        : null;
    if (tid != null && tid.isNotEmpty) {
      if (coveredPlanningIds.contains(tid) ||
          seenKeys.contains('ticket:$tid')) {
        continue;
      }
      if (matchedTicket != null &&
          (matchedTicket.phase.isInactive ||
              matchedTicket.isSnoozedAt(effectiveNow))) {
        continue;
      }
    }
    final pid = q.planId;
    final matchedPlan = (pid != null && pid > 0) ? planById[pid] : null;
    if (pid != null && pid > 0) {
      if (deletedPlanIds.contains(pid) || seenKeys.contains('plan:$pid')) {
        continue;
      }
      if (matchedPlan != null &&
          (isPlanTerminal(matchedPlan.status) ||
              matchedPlan.isSnoozedAt(effectiveNow))) {
        continue;
      }
      final proj = matchedPlan?.project ?? matchedTicket?.projectLabel;
      final planTitle =
          matchedPlan != null && matchedPlan.title.trim().isNotEmpty
          ? matchedPlan.title.trim()
          : questionTitle;
      record(
        'plan:$pid',
        proj,
        kind: AttentionItemKind.plan,
        targetId: '$pid',
        title: planTitle,
        subtitle: '待回答',
        conversationTargetId: convTarget,
      );
      continue;
    }
    record(
      'question:${q.questionId}',
      matchedTicket?.projectLabel,
      kind: AttentionItemKind.question,
      targetId: q.questionId,
      title: questionTitle,
      subtitle: '待回答',
      conversationTargetId: convTarget,
    );
  }

  // Pass 4: Fallback for open plan human questions whose plan is not yet in `plans`.
  for (final entry in mergedPlanQuestions.entries) {
    final planId = entry.key;
    if (entry.value <= 0 ||
        deletedPlanIds.contains(planId) ||
        planById.containsKey(planId) ||
        seenKeys.contains('plan:$planId')) {
      continue;
    }
    record(
      'plan:$planId',
      null,
      kind: AttentionItemKind.plan,
      targetId: '$planId',
      title: '计划 #$planId',
      subtitle: '待回答',
    );
  }

  final result = AttentionSummary(
    totalCount: seenKeys.length,
    byProject: Map<String, int>.unmodifiable(byProject),
    items: Map<String, AttentionItem>.unmodifiable(items),
  );
  if (_attentionSummaryCache.length >= _kAttentionSummaryCacheCapacity) {
    _attentionSummaryCache.removeAt(0);
  }
  _attentionSummaryCache.add(
    _AttentionSummaryCacheEntry(
      tickets: tickets,
      plans: plans,
      conversationItems: conversationItems,
      deletedPlanIds: deletedPlanIds,
      pendingPlanHumanQuestionCounts: pendingPlanHumanQuestionCounts,
      computedAtMs: effectiveNow,
      nextExpiryMs: nextExpiryMs,
      result: result,
    ),
  );
  return result;
}

/// Returns unsnoozed attention items present in [current] whose deduplication
/// key was not present in [previous].
List<AttentionItem> diffNewAttentionItems({
  required AttentionSummary previous,
  required AttentionSummary current,
}) {
  if (current.items.isEmpty) return const [];
  final added = <AttentionItem>[];
  for (final entry in current.items.entries) {
    if (!previous.items.containsKey(entry.key)) {
      added.add(entry.value);
    }
  }
  return added;
}

/// Counts unsnoozed pending-decision tickets and plans inside [projectScope]
/// that were hidden by the active search filter (Level 1 bubbling in Right Tasks tab).
int hiddenAttentionBySearch(
  List<TicketSummary> allTickets,
  List<TicketSummary> filteredTickets, {
  List<PlanSummary> allPlans = const [],
  List<PlanSummary> filteredPlans = const [],
  Set<int> deletedPlanIds = const {},
  Map<int, int> pendingPlanHumanQuestionCounts = const {},
  List<ConversationItemView> conversationItems = const [],
  String? projectScope,
  int? nowMs,
}) {
  final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final scope = projectScope?.trim();
  final mergedPlanQuestions = effectivePendingPlanQuestionCounts(
    pendingPlanHumanQuestionCounts: pendingPlanHumanQuestionCounts,
    conversationItems: conversationItems,
    nowMs: effectiveNow,
  );
  final coveredPlanningIds = coveredPlanningTicketIds(
    plans: allPlans,
    deletedPlanIds: deletedPlanIds,
    pendingPlanHumanQuestionCounts: mergedPlanQuestions,
  );
  final visibleTicketIds = {for (final t in filteredTickets) t.id};
  final visiblePlanIds = {for (final p in filteredPlans) p.id};
  var hidden = 0;
  for (final t in allTickets) {
    if (t.phase.isInactive ||
        !t.phase.needsPerson ||
        t.isSnoozedAt(effectiveNow) ||
        coveredPlanningIds.contains(t.id)) {
      continue;
    }
    if (scope != null && scope.isNotEmpty && t.projectLabel != scope) {
      continue;
    }
    if (!visibleTicketIds.contains(t.id)) {
      hidden++;
    }
  }
  for (final p in allPlans) {
    if (!planNeedsPersonAttention(
          p,
          deletedPlanIds: deletedPlanIds,
          pendingPlanHumanQuestionCounts: mergedPlanQuestions,
        ) ||
        p.isSnoozedAt(effectiveNow)) {
      continue;
    }
    if (scope != null && scope.isNotEmpty && p.project?.trim() != scope) {
      continue;
    }
    if (!visiblePlanIds.contains(p.id)) {
      hidden++;
    }
  }
  return hidden;
}
