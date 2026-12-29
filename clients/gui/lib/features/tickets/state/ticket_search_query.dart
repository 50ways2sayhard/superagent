import '../../../core/models/hub_models.dart';
import '../../../core/search/structured_search_query.dart';

String _normalizeTicketStatus(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '待你决定' || '待处理' || 'needs_person' || 'person' => 'attention',
    '待验收' || 'review' => 'person/review',
    '待回答' || 'answer' => 'person/answer',
    '待拍板' || 'blocked' => 'person/blocked',
    '异常待处理' || '异常' || 'failed' => 'person/failed',
    '进行中' || '执行中' || 'active' => 'working',
    '排队中' || 'queued' => 'working/queued',
    '空闲' || '监听中' || '空闲/监听中' => 'idle',
    '已结束' || '结束' || 'done' || 'closed' => 'ended',
    '已归档' || '归档' => 'archived',
    _ => v,
  };
}

String _ticketStatusLabel(String value) => switch (value) {
  'attention' => '待你决定',
  'working' => '进行中',
  'idle' => '空闲 / 监听',
  'ended' => '已结束',
  'archived' => '已归档',
  _ => TicketPhase.fromWire(value).label,
};

final StructuredSearchSchema kTicketSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'status',
      aliases: ['phase'],
      label: '状态',
      description: '待你决定 / 进行中 / 空闲 / 已结束 / 已归档',
      displayValueFormatter: _ticketStatusLabel,
    ),
    const StructuredQualifierSpec(
      key: 'project',
      aliases: ['repo', 'scope'],
      label: '项目',
      description: '按所属项目筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'role',
      label: '角色',
      description: '按负责角色筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'is',
      label: '属性',
      description: '待你决定 / 进行中 / 已暂缓 / 已归档 / 含 PR',
    ),
    const StructuredQualifierSpec(
      key: 'source',
      label: '来源',
      description: '按触发来源筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'has',
      label: '包含',
      description: 'pr / deps / plan',
      showInTopLevel: false,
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
      id: 'is.working',
      qualifierKey: 'is',
      value: 'working',
      label: '进行中',
    ),
    StructuredQuickFilterSpec(
      id: 'is.snoozed',
      qualifierKey: 'is',
      value: 'snoozed',
      label: '已暂缓',
    ),
    StructuredQuickFilterSpec(
      id: 'is.archived',
      qualifierKey: 'is',
      value: 'archived',
      label: '已归档',
    ),
  ],
  normalizeValue: (key, raw) {
    if (key == 'status') return _normalizeTicketStatus(raw);
    return raw.trim().toLowerCase();
  },
);

const int _kParsedTicketQueryCacheCapacity = 16;
final Map<String, StructuredSearchQuery> _parsedTicketQueryCache =
    <String, StructuredSearchQuery>{};

/// Counter incremented on each [parseTicketSearchQuery] cache miss.
/// Intended for test verification of query parse memoization.
int debugTicketSearchParseCount = 0;

/// Counter incremented on each [buildTicketSearchFacets] cache miss.
/// Intended for test verification of facet memoization.
int debugTicketSearchFacetsBuildCount = 0;

/// Clears memoization caches and resets debug counters in this file.
void debugResetTicketSearchCaches() {
  _parsedTicketQueryCache.clear();
  _ticketSearchFacetsCache.clear();
  debugTicketSearchParseCount = 0;
  debugTicketSearchFacetsBuildCount = 0;
}

StructuredSearchQuery parseTicketSearchQuery(String input) {
  final cached = _parsedTicketQueryCache[input];
  if (cached != null) return cached;
  debugTicketSearchParseCount++;
  final parsed = StructuredSearchQuery.parse(input, kTicketSearchSchema);
  if (_parsedTicketQueryCache.length >= _kParsedTicketQueryCacheCapacity) {
    _parsedTicketQueryCache.remove(_parsedTicketQueryCache.keys.first);
  }
  _parsedTicketQueryCache[input] = parsed;
  return parsed;
}

/// Returns whether [query] contains any time-dependent `is:snoozed` predicate.
bool ticketSearchQueryDependsOnNow(StructuredSearchQuery query) {
  for (final token in query.tokens) {
    if (token.kind != StructuredTokenKind.qualifier) continue;
    if (token.qualifierKey != 'is') continue;
    for (final rawVal in token.values) {
      final v = rawVal.trim().toLowerCase();
      if (v == 'snoozed' || v == '已暂缓') return true;
    }
  }
  return false;
}

/// Returns whether [query] explicitly filters for archived tickets via
/// `is:archived` or `status:archived` / `phase:archived`.
bool ticketSearchQueryRequestsArchived(StructuredSearchQuery query) {
  for (final token in query.tokens) {
    if (token.kind != StructuredTokenKind.qualifier || token.negated) continue;
    if (token.qualifierKey == 'is') {
      for (final rawVal in token.values) {
        final v = rawVal.trim().toLowerCase();
        if (v == 'archived' || v == '已归档') return true;
      }
    } else if (token.qualifierKey == 'status') {
      for (final rawVal in token.values) {
        if (_normalizeTicketStatus(rawVal) == 'archived') return true;
      }
    }
  }
  return false;
}

bool _matchesTicketStatus(TicketSummary t, String rawValue) {
  final v = _normalizeTicketStatus(rawValue);
  return switch (v) {
    'attention' => t.phase.needsPerson,
    'working' => t.phase.isWorking,
    'idle' => t.phase == TicketPhase.idle || t.phase == TicketPhase.unknown,
    'ended' => t.phase.isEnded,
    'archived' => t.phase.isArchived,
    'open' => !t.phase.isInactive,
    _ => t.phase.wire.toLowerCase() == v || t.phase.label.toLowerCase() == v,
  };
}

bool _matchesTicketIs(TicketSummary t, String rawValue, int nowMs) {
  final v = rawValue.trim().toLowerCase();
  return switch (v) {
    'attention' || '待你决定' => t.phase.needsPerson,
    'working' || '进行中' => t.phase.isWorking,
    'idle' ||
    '空闲' => t.phase == TicketPhase.idle || t.phase == TicketPhase.unknown,
    'snoozed' || '已暂缓' => t.isSnoozedAt(nowMs),
    'ended' || '已结束' => t.phase.isEnded,
    'archived' || '已归档' => t.phase.isArchived,
    'open' => !t.phase.isInactive,
    'pr' => t.follows.isNotEmpty,
    'plan' || '计划' => t.planId != null,
    _ => false,
  };
}

bool _matchesTicketHas(TicketSummary t, String rawValue) => switch (rawValue
    .trim()
    .toLowerCase()) {
  'pr' => t.follows.isNotEmpty,
  'deps' || 'dep' || 'depends' => t.dependsOn.isNotEmpty || t.blocks.isNotEmpty,
  'plan' || '计划' => t.planId != null,
  _ => false,
};

bool matchesTicketSearchQuery(
  StructuredSearchQuery query,
  TicketSummary t, {
  int? nowMs,
}) {
  if (!query.hasActiveFilters) return true;
  final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'status' => _matchesTicketStatus(t, v),
        'project' =>
          t.projectLabel.trim().toLowerCase() == v ||
              (t.project?.trim().toLowerCase() == v) ||
              (t.projectId?.trim().toLowerCase() == v),
        'role' => t.role?.trim().toLowerCase() == v,
        'is' => _matchesTicketIs(t, v, effectiveNow),
        'source' => t.source?.trim().toLowerCase() == v,
        'has' => _matchesTicketHas(t, v),
        _ => false,
      };
    },
    buildHaystack: () => [
      t.id,
      t.displayTitle,
      t.shortName,
      t.projectLabel,
      t.role ?? '',
      t.source ?? '',
      t.phase.wire,
      t.phase.label,
      t.worker?.profile ?? '',
      t.worker?.agent ?? '',
    ].join(' '),
  );
}

bool matchesTicketQueryForPlan(
  StructuredSearchQuery query,
  PlanSummary p, {
  int? nowMs,
}) {
  if (!query.hasActiveFilters) return true;
  final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'project' =>
          (p.project?.trim().toLowerCase() == v) ||
              (p.projectId?.trim().toLowerCase() == v),
        'role' =>
          (p.orchestratorRole?.trim().toLowerCase() == v) ||
              (p.authorRole?.trim().toLowerCase() == v) ||
              p.roles.any((r) => r.trim().toLowerCase() == v),
        'status' => switch (_normalizeTicketStatus(v)) {
          'attention' => p.status.needsPerson,
          'working' => p.status.isInProgress,
          'archived' => p.status.isArchived,
          'ended' =>
            p.status == PlanStatus.completed ||
                p.status == PlanStatus.cancelled,
          final norm =>
            p.status.wire.toLowerCase() == norm ||
                p.status.label.toLowerCase() == norm,
        },
        'is' => switch (v) {
          'attention' || '待你决定' => p.status.needsPerson,
          'snoozed' || '已暂缓' => p.isSnoozedAt(effectiveNow),
          'plan' || '计划' => true,
          'archived' || '已归档' => p.status.isArchived,
          'working' || '进行中' => p.status.isInProgress,
          'open' => !p.status.isArchived,
          _ => false,
        },
        'has' => switch (v) {
          'plan' || '计划' => true,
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
      p.project ?? '',
      p.summary,
      p.status.wire,
      p.status.label,
      p.orchestratorRole ?? '',
      p.authorRole ?? '',
      ...p.roles,
    ].join(' '),
  );
}

class _TicketSearchFacetsCacheEntry {
  final List<TicketSummary> tickets;
  final int computedAtMs;
  final int? nextExpiryMs;
  final StructuredSearchFacets result;

  const _TicketSearchFacetsCacheEntry({
    required this.tickets,
    required this.computedAtMs,
    required this.nextExpiryMs,
    required this.result,
  });

  bool matches(List<TicketSummary> tickets, int effectiveNow) {
    if (!identical(this.tickets, tickets)) return false;
    if (effectiveNow < computedAtMs) return false;
    final expiry = nextExpiryMs;
    if (expiry != null && effectiveNow >= expiry) return false;
    return true;
  }
}

const int _kTicketSearchFacetsCacheCapacity = 4;
final List<_TicketSearchFacetsCacheEntry> _ticketSearchFacetsCache =
    <_TicketSearchFacetsCacheEntry>[];

StructuredSearchFacets buildTicketSearchFacets(
  List<TicketSummary> tickets, {
  int? nowMs,
}) {
  final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
  for (var i = _ticketSearchFacetsCache.length - 1; i >= 0; i--) {
    final entry = _ticketSearchFacetsCache[i];
    if (entry.matches(tickets, effectiveNow)) {
      return entry.result;
    }
  }

  debugTicketSearchFacetsBuildCount++;
  int? nextExpiryMs;
  void noteFutureExpiry(int? timestampMs) {
    if (timestampMs == null || timestampMs <= effectiveNow) return;
    if (nextExpiryMs == null || timestampMs < nextExpiryMs!) {
      nextExpiryMs = timestampMs;
    }
  }

  final projectCounts = <String, int>{};
  final roleCounts = <String, int>{};
  final sourceCounts = <String, int>{};

  var attentionCount = 0;
  var workingCount = 0;
  var idleCount = 0;
  var endedCount = 0;
  var archivedCount = 0;
  var snoozedCount = 0;
  var prCount = 0;
  var planCount = 0;
  var depsCount = 0;

  for (final t in tickets) {
    noteFutureExpiry(t.snoozedUntil);
    final proj = t.projectLabel.trim();
    if (proj.isNotEmpty) {
      projectCounts[proj] = (projectCounts[proj] ?? 0) + 1;
    }
    final role = t.role?.trim();
    if (role != null && role.isNotEmpty) {
      roleCounts[role] = (roleCounts[role] ?? 0) + 1;
    }
    final src = t.source?.trim();
    if (src != null && src.isNotEmpty) {
      sourceCounts[src] = (sourceCounts[src] ?? 0) + 1;
    }

    if (t.phase.needsPerson) attentionCount++;
    if (t.phase.isWorking) workingCount++;
    if (t.phase == TicketPhase.idle || t.phase == TicketPhase.unknown) {
      idleCount++;
    }
    if (t.phase.isEnded) endedCount++;
    if (t.phase.isArchived) archivedCount++;
    if (t.isSnoozedAt(effectiveNow)) snoozedCount++;
    if (t.follows.isNotEmpty) prCount++;
    if (t.planId != null) planCount++;
    if (t.dependsOn.isNotEmpty || t.blocks.isNotEmpty) depsCount++;
  }

  final result = StructuredSearchFacets(
    byKey: {
      'status': [
        if (attentionCount > 0)
          StructuredFacetValue(
            value: 'attention',
            label: '待你决定',
            count: attentionCount,
          ),
        if (workingCount > 0)
          StructuredFacetValue(
            value: 'working',
            label: '进行中',
            count: workingCount,
          ),
        if (idleCount > 0)
          StructuredFacetValue(
            value: 'idle',
            label: '空闲 / 监听',
            count: idleCount,
          ),
        if (endedCount > 0)
          StructuredFacetValue(value: 'ended', label: '已结束', count: endedCount),
        if (archivedCount > 0)
          StructuredFacetValue(
            value: 'archived',
            label: '已归档',
            count: archivedCount,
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
      'source': StructuredSearchFacets.sortFacets([
        for (final e in sourceCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'is': [
        if (attentionCount > 0)
          StructuredFacetValue(
            value: 'attention',
            label: '待你决定',
            count: attentionCount,
          ),
        if (workingCount > 0)
          StructuredFacetValue(
            value: 'working',
            label: '进行中',
            count: workingCount,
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
        if (prCount > 0)
          StructuredFacetValue(value: 'pr', label: '含 PR', count: prCount),
        if (planCount > 0)
          StructuredFacetValue(value: 'plan', label: '关联计划', count: planCount),
      ],
      'has': [
        if (prCount > 0)
          StructuredFacetValue(value: 'pr', label: '含 PR', count: prCount),
        if (depsCount > 0)
          StructuredFacetValue(value: 'deps', label: '存在依赖', count: depsCount),
        if (planCount > 0)
          StructuredFacetValue(value: 'plan', label: '关联计划', count: planCount),
      ],
    },
  );
  if (_ticketSearchFacetsCache.length >= _kTicketSearchFacetsCacheCapacity) {
    _ticketSearchFacetsCache.removeAt(0);
  }
  _ticketSearchFacetsCache.add(
    _TicketSearchFacetsCacheEntry(
      tickets: tickets,
      computedAtMs: effectiveNow,
      nextExpiryMs: nextExpiryMs,
      result: result,
    ),
  );
  return result;
}
