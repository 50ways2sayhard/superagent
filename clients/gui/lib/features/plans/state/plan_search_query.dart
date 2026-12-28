import '../../../core/models/hub_models.dart';
import '../../../core/search/structured_search_query.dart';

String _normalizePlanStatus(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '待确认' || 'pendingreview' => 'pending_review',
    '待验收' || 'pendingacceptance' => 'pending_acceptance',
    '进行中' || 'inprogress' => 'in_progress',
    '执行中' => 'executing',
    '待介入' || 'needsattention' => 'needs_attention',
    '规划中' => 'drafting',
    '已完成' || '完成' => 'completed',
    '已取消' => 'cancelled',
    '已归档' || '归档' => 'archived',
    '全部' => 'all',
    _ => v,
  };
}

String _planStatusLabel(String value) => switch (value) {
  'pending_review' => '待确认',
  'pending_acceptance' => '待验收',
  'in_progress' => '进行中',
  'executing' => '执行中',
  'needs_attention' => '待介入',
  'drafting' => '规划中',
  'completed' => '已完成',
  'cancelled' => '已取消',
  'archived' => '已归档',
  'all' => '全部',
  _ => PlanStatus.fromWire(value).label,
};

final StructuredSearchSchema kPlanSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'status',
      label: '状态',
      description: '待确认 / 待验收 / 进行中 / 已完成 / 已归档',
      displayValueFormatter: _planStatusLabel,
    ),
    const StructuredQualifierSpec(
      key: 'project',
      aliases: ['repo'],
      label: '项目',
      description: '按所属项目筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'role',
      label: '角色',
      description: '按编排或参与角色筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'is',
      label: '属性',
      description: '待你决定 / 活跃 / 已暂缓 / 已归档 / 待回答',
    ),
  ],
  quickFilters: const [
    StructuredQuickFilterSpec(
      id: 'is.attention',
      qualifierKey: 'is',
      value: 'attention',
      label: '待你决定',
    ),
    StructuredQuickFilterSpec(
      id: 'status.in_progress',
      qualifierKey: 'status',
      value: 'in_progress',
      label: '进行中',
    ),
    StructuredQuickFilterSpec(
      id: 'status.completed',
      qualifierKey: 'status',
      value: 'completed',
      label: '已完成',
    ),
    StructuredQuickFilterSpec(
      id: 'status.archived',
      qualifierKey: 'status',
      value: 'archived',
      label: '已归档',
    ),
  ],
  normalizeValue: (key, raw) {
    if (key == 'status') return _normalizePlanStatus(raw);
    return raw.trim().toLowerCase();
  },
);

StructuredSearchQuery parsePlanSearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kPlanSearchSchema);

bool _matchesPlanStatus(PlanSummary p, String rawValue) {
  final v = _normalizePlanStatus(rawValue);
  return switch (v) {
    'all' => true,
    'pending_review' => p.status == PlanStatus.pendingReview,
    'pending_acceptance' => p.status == PlanStatus.pendingAcceptance,
    'in_progress' => p.status.isInProgress,
    'executing' => p.status == PlanStatus.executing,
    'needs_attention' => p.status == PlanStatus.needsAttention,
    'drafting' => p.status == PlanStatus.drafting,
    'completed' =>
      p.status == PlanStatus.completed || p.status == PlanStatus.cancelled,
    'cancelled' => p.status == PlanStatus.cancelled,
    'archived' => p.status == PlanStatus.archived,
    _ => p.status.wire.toLowerCase() == v || p.status.label.toLowerCase() == v,
  };
}

bool matchesPlanSearchQuery(
  StructuredSearchQuery query,
  PlanSummary p, {
  String legacyStatusFilter = 'all',
  int pendingQuestions = 0,
  int? nowMs,
}) {
  final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final hasExplicitStatus =
      query.hasQualifier('status') ||
      query.hasQualifier('is', value: 'archived');

  if (!hasExplicitStatus) {
    final statusOk = switch (legacyStatusFilter) {
      'pending_review' => p.status == PlanStatus.pendingReview,
      'pending_acceptance' => p.status == PlanStatus.pendingAcceptance,
      'in_progress' => p.status.isInProgress,
      'completed' =>
        p.status == PlanStatus.completed || p.status == PlanStatus.cancelled,
      'archived' => p.status == PlanStatus.archived,
      _ => p.status != PlanStatus.archived,
    };
    if (!statusOk) return false;
  }

  if (!query.hasActiveFilters) return true;

  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'status' => _matchesPlanStatus(p, v),
        'project' =>
          (p.project?.trim().toLowerCase() == v) ||
              (p.projectId?.trim().toLowerCase() == v),
        'role' =>
          (p.orchestratorRole?.trim().toLowerCase() == v) ||
              (p.authorRole?.trim().toLowerCase() == v) ||
              p.roles.any((r) => r.trim().toLowerCase() == v),
        'is' => switch (v) {
          'attention' || '待你决定' => p.status.needsPerson || pendingQuestions > 0,
          'active' || '活跃' => p.status.isActive,
          'snoozed' || '已暂缓' => p.isSnoozedAt(effectiveNow),
          'archived' || '已归档' => p.status.isArchived,
          'question' || 'questions' || '待回答' => pendingQuestions > 0,
          _ => false,
        },
        _ => false,
      };
    },
    buildHaystack: () => [
      p.title,
      p.slug,
      'plan:${p.slug}',
      '#${p.id}',
      p.summary,
      p.project ?? '',
      p.orchestratorRole ?? '',
      p.authorRole ?? '',
      ...p.roles,
      p.status.wire,
      p.status.label,
    ].join(' '),
  );
}

StructuredSearchFacets buildPlanSearchFacets(
  List<PlanSummary> plans, {
  Map<int, int> pendingQuestions = const {},
  int? nowMs,
}) {
  final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  final projectCounts = <String, int>{};
  final roleCounts = <String, int>{};

  var pendingReviewCount = 0;
  var pendingAcceptanceCount = 0;
  var inProgressCount = 0;
  var completedCount = 0;
  var archivedCount = 0;
  var attentionCount = 0;
  var activeCount = 0;
  var snoozedCount = 0;
  var questionCount = 0;

  for (final p in plans) {
    final proj = p.project?.trim();
    if (proj != null && proj.isNotEmpty) {
      projectCounts[proj] = (projectCounts[proj] ?? 0) + 1;
    }

    final seenRoles = <String>{};
    final orch = p.orchestratorRole?.trim();
    if (orch != null && orch.isNotEmpty) seenRoles.add(orch);
    final author = p.authorRole?.trim();
    if (author != null && author.isNotEmpty) seenRoles.add(author);
    for (final r in p.roles) {
      final trimmed = r.trim();
      if (trimmed.isNotEmpty) seenRoles.add(trimmed);
    }
    for (final r in seenRoles) {
      roleCounts[r] = (roleCounts[r] ?? 0) + 1;
    }

    final pq = pendingQuestions[p.id] ?? 0;
    if (p.status == PlanStatus.pendingReview) pendingReviewCount++;
    if (p.status == PlanStatus.pendingAcceptance) pendingAcceptanceCount++;
    if (p.status.isInProgress) inProgressCount++;
    if (p.status == PlanStatus.completed || p.status == PlanStatus.cancelled) {
      completedCount++;
    }
    if (p.status == PlanStatus.archived) archivedCount++;
    if (p.status.needsPerson || pq > 0) attentionCount++;
    if (p.status.isActive) activeCount++;
    if (p.isSnoozedAt(effectiveNow)) snoozedCount++;
    if (pq > 0) questionCount++;
  }

  return StructuredSearchFacets(
    byKey: {
      'status': [
        if (pendingReviewCount > 0)
          StructuredFacetValue(
            value: 'pending_review',
            label: '待确认',
            count: pendingReviewCount,
          ),
        if (pendingAcceptanceCount > 0)
          StructuredFacetValue(
            value: 'pending_acceptance',
            label: '待验收',
            count: pendingAcceptanceCount,
          ),
        if (inProgressCount > 0)
          StructuredFacetValue(
            value: 'in_progress',
            label: '进行中',
            count: inProgressCount,
          ),
        if (completedCount > 0)
          StructuredFacetValue(
            value: 'completed',
            label: '已完成',
            count: completedCount,
          ),
        if (archivedCount > 0)
          StructuredFacetValue(
            value: 'archived',
            label: '已归档',
            count: archivedCount,
          ),
        if (plans.isNotEmpty)
          StructuredFacetValue(
            value: 'all',
            label: '全部（含已归档）',
            count: plans.length,
          ),
      ],
      'project': StructuredSearchFacets.sortFacets([
        for (final e in projectCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'role': StructuredSearchFacets.sortFacets([
        for (final e in roleCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'is': [
        if (attentionCount > 0)
          StructuredFacetValue(
            value: 'attention',
            label: '待你决定',
            count: attentionCount,
          ),
        if (activeCount > 0)
          StructuredFacetValue(
            value: 'active',
            label: '活跃中',
            count: activeCount,
          ),
        if (snoozedCount > 0)
          StructuredFacetValue(
            value: 'snoozed',
            label: '已暂缓',
            count: snoozedCount,
          ),
        if (archivedCount > 0)
          StructuredFacetValue(
            value: 'archived',
            label: '已归档',
            count: archivedCount,
          ),
        if (questionCount > 0)
          StructuredFacetValue(
            value: 'question',
            label: '待回答',
            count: questionCount,
          ),
      ],
    },
  );
}
