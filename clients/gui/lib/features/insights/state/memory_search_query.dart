import '../../../core/models/hub_models.dart';
import '../../../core/search/structured_search_query.dart';
import '../../../core/ui_labels.dart';

String _normalizeMemoryScope(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '全局' => 'global',
    '项目' => 'project',
    '角色' => 'role',
    '计划' => 'plan',
    'worker' || executorLabel => 'worker',
    '历史定论' || '定论' => 'legacy',
    _ => v,
  };
}

String _memoryScopeLabel(String raw) =>
    memoryScopeKindLabel(_normalizeMemoryScope(raw));

String _normalizeMemoryTrust(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '已确认' => 'confirmed',
    '笔记' => 'note',
    _ => v,
  };
}

String _normalizeMemoryHorizon(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '长期' => 'long',
    '短期' => 'short',
    _ => v,
  };
}

String _normalizeMemoryStatus(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '生效中' => 'active',
    '已归档' => 'archived',
    '已提炼' => 'promoted',
    '已替代' => 'superseded',
    '全部' => 'all',
    _ => v,
  };
}

String _memoryStatusLabel(String status) => switch (status) {
  'active' => '生效中',
  'archived' => '已归档',
  'promoted' => '已提炼',
  'superseded' => '已替代',
  'all' => '全部',
  _ => status,
};

final StructuredSearchSchema kMemorySearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'scope',
      aliases: ['kind', 'type'],
      label: '作用域',
      description: '全局 / 项目 / 角色 / 计划 / $executorLabel / 历史定论',
      displayValueFormatter: _memoryScopeLabel,
    ),
    const StructuredQualifierSpec(
      key: 'target',
      aliases: ['project', 'role', 'id'],
      label: '对象',
      description: '按具体项目 / 角色 / 计划名称筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'trust',
      label: '可信度',
      description: '已确认 (confirmed) / 笔记 (note)',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'horizon',
      label: '时效',
      description: '长期 (long) / 短期 (short)',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'status',
      label: '状态',
      description: '生效中 / 已归档 / 已提炼 / 已替代 / 全部',
      displayValueFormatter: _memoryStatusLabel,
    ),
    const StructuredQualifierSpec(
      key: 'is',
      label: '属性',
      description: '已归档/提炼 / 待提炼 / 长期 / 短期 / 已确认 / 历史定论',
    ),
  ],
  quickFilters: const [
    StructuredQuickFilterSpec(
      id: 'scope.project',
      qualifierKey: 'scope',
      value: 'project',
      label: '项目记忆',
    ),
    StructuredQuickFilterSpec(
      id: 'scope.global',
      qualifierKey: 'scope',
      value: 'global',
      label: '全局记忆',
    ),
    StructuredQuickFilterSpec(
      id: 'scope.legacy',
      qualifierKey: 'scope',
      value: 'legacy',
      label: '历史定论',
    ),
    StructuredQuickFilterSpec(
      id: 'is.archived',
      qualifierKey: 'is',
      value: 'archived',
      label: '含已归档/提炼',
    ),
    StructuredQuickFilterSpec(
      id: 'is.pending',
      qualifierKey: 'is',
      value: 'pending',
      label: '待提炼提案',
    ),
  ],
  normalizeValue: (key, raw) => switch (key) {
    'scope' => _normalizeMemoryScope(raw),
    'trust' => _normalizeMemoryTrust(raw),
    'horizon' => _normalizeMemoryHorizon(raw),
    'status' => _normalizeMemoryStatus(raw),
    _ => raw.trim().toLowerCase(),
  },
);

StructuredSearchQuery parseMemorySearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kMemorySearchSchema);

/// Positive free-text terms that should be matched against Hub memory bodies
/// via `memories(query: ..., includeContent: false)`.
List<String> extractMemoryFreeTextTerms(StructuredSearchQuery query) => [
  for (final t in query.textTokens)
    if (!t.negated && t.term.trim().isNotEmpty) t.term.trim(),
];

bool _matchesMemoryQualifierKey(MemoryEntryView m, String key, String val) {
  final v = val.trim().toLowerCase();
  if (v.isEmpty) return true;
  return switch (key) {
    'scope' => m.scopeKind.toLowerCase() == _normalizeMemoryScope(v),
    'target' => m.scopeId.trim().toLowerCase() == v,
    'trust' => m.trust.toLowerCase() == _normalizeMemoryTrust(v),
    'horizon' => m.horizon.toLowerCase() == _normalizeMemoryHorizon(v),
    'status' => switch (_normalizeMemoryStatus(v)) {
      'all' => true,
      final norm => m.status.toLowerCase() == norm,
    },
    'is' => switch (v) {
      'archived' || '已归档' => m.status != 'active',
      'active' || '生效中' => m.status == 'active',
      'confirmed' || '已确认' => m.isConfirmed,
      'note' || '笔记' => m.trust == 'note',
      'short' || '短期' => m.isShort,
      'long' || '长期' => !m.isShort,
      'pending' || '待提炼' => m.hasPendingPromotion,
      'legacy' || '历史定论' => false,
      _ => false,
    },
    _ => false,
  };
}

String _memoryHaystack(MemoryEntryView m, {String? hydratedContent}) => [
  m.key,
  m.abstractText,
  hydratedContent ?? m.content ?? '',
  m.scopeTag,
  m.scopeKind,
  m.scopeId,
  m.trust,
  m.horizon,
  m.status,
  m.createdBy,
].join(' ');

bool matchesMemoryEntry(
  StructuredSearchQuery query,
  MemoryEntryView m, {
  String? hydratedContent,
}) {
  if (m.status == 'deleted') return false;

  final hasExplicitStatus =
      query.hasQualifier('status') ||
      query.hasQualifier('is', value: 'archived');
  if (!hasExplicitStatus && m.status != 'active') {
    return false;
  }

  if (!query.hasActiveFilters) return true;

  return query.matches(
    matchQualifier: (key, val) => _matchesMemoryQualifierKey(m, key, val),
    buildHaystack: () => _memoryHaystack(m, hydratedContent: hydratedContent),
  );
}

/// Applies local status defaults, structured qualifiers, and negated text
/// terms to a slim [MemoryEntryView] that already matched positive free-text
/// search terms on the Hub.
bool matchesMemoryQualifiers(
  StructuredSearchQuery query,
  MemoryEntryView m, {
  String? hydratedContent,
}) {
  if (m.status == 'deleted') return false;

  final hasExplicitStatus =
      query.hasQualifier('status') ||
      query.hasQualifier('is', value: 'archived');
  if (!hasExplicitStatus && m.status != 'active') {
    return false;
  }

  final qualifiersOnly = StructuredSearchQuery(
    raw: query.raw,
    schema: query.schema,
    tokens: [
      for (final t in query.tokens)
        if (t.kind == StructuredTokenKind.qualifier || t.negated) t,
    ],
  );
  if (!qualifiersOnly.hasActiveFilters) return true;

  return qualifiersOnly.matches(
    matchQualifier: (key, val) => _matchesMemoryQualifierKey(m, key, val),
    buildHaystack: () => _memoryHaystack(m, hydratedContent: hydratedContent),
  );
}

bool matchesLegacyDecision(
  StructuredSearchQuery query,
  DecisionLogEntryView d,
) {
  if (!query.hasActiveFilters) return true;

  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'scope' => _normalizeMemoryScope(v) == 'legacy',
        'target' => (d.scope?.trim().toLowerCase() == v),
        'status' => switch (_normalizeMemoryStatus(v)) {
          'all' || 'active' => true,
          _ => false,
        },
        'is' => switch (v) {
          'legacy' || '历史定论' || 'active' || '生效中' => true,
          _ => false,
        },
        'trust' || 'horizon' => false,
        _ => false,
      };
    },
    buildHaystack: () =>
        [d.topic, d.quote, d.scope ?? '', d.kind, 'legacy 历史定论'].join(' '),
  );
}

StructuredSearchFacets buildMemorySearchFacets(
  List<MemoryEntryView> memories,
  List<DecisionLogEntryView> legacy,
) {
  final scopeCounts = <String, int>{};
  final targetCounts = <String, int>{};
  final trustCounts = <String, int>{};
  final horizonCounts = <String, int>{};
  final statusCounts = <String, int>{};

  var archivedCount = 0;
  var pendingCount = 0;
  var confirmedCount = 0;
  var shortCount = 0;
  var longCount = 0;

  for (final m in memories) {
    if (m.status == 'deleted') continue;
    final sk = m.scopeKind.trim().toLowerCase();
    if (sk.isNotEmpty) {
      scopeCounts[sk] = (scopeCounts[sk] ?? 0) + 1;
    }
    final sid = m.scopeId.trim();
    if (sid.isNotEmpty) {
      targetCounts[sid] = (targetCounts[sid] ?? 0) + 1;
    }
    final tr = m.trust.trim().toLowerCase();
    if (tr.isNotEmpty) {
      trustCounts[tr] = (trustCounts[tr] ?? 0) + 1;
    }
    final hz = m.horizon.trim().toLowerCase();
    if (hz.isNotEmpty) {
      horizonCounts[hz] = (horizonCounts[hz] ?? 0) + 1;
    }
    final st = m.status.trim().toLowerCase();
    if (st.isNotEmpty) {
      statusCounts[st] = (statusCounts[st] ?? 0) + 1;
    }

    if (m.status != 'active') archivedCount++;
    if (m.hasPendingPromotion) pendingCount++;
    if (m.isConfirmed) confirmedCount++;
    if (m.isShort) {
      shortCount++;
    } else {
      longCount++;
    }
  }

  for (final d in legacy) {
    final s = d.scope?.trim();
    if (s != null && s.isNotEmpty) {
      targetCounts[s] = (targetCounts[s] ?? 0) + 1;
    }
  }
  if (legacy.isNotEmpty) {
    scopeCounts['legacy'] = legacy.length;
  }

  return StructuredSearchFacets(
    byKey: {
      'scope': StructuredSearchFacets.sortFacets([
        for (final e in scopeCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _memoryScopeLabel(e.key),
            count: e.value,
          ),
      ]),
      'target': StructuredSearchFacets.sortFacets([
        for (final e in targetCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'trust': [
        if ((trustCounts['confirmed'] ?? 0) > 0)
          StructuredFacetValue(
            value: 'confirmed',
            label: '已确认',
            count: trustCounts['confirmed']!,
          ),
        if ((trustCounts['note'] ?? 0) > 0)
          StructuredFacetValue(
            value: 'note',
            label: '笔记',
            count: trustCounts['note']!,
          ),
      ],
      'horizon': [
        if ((horizonCounts['long'] ?? 0) > 0)
          StructuredFacetValue(
            value: 'long',
            label: '长期',
            count: horizonCounts['long']!,
          ),
        if ((horizonCounts['short'] ?? 0) > 0)
          StructuredFacetValue(
            value: 'short',
            label: '短期',
            count: horizonCounts['short']!,
          ),
      ],
      'status': [
        for (final e in statusCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _memoryStatusLabel(e.key),
            count: e.value,
          ),
        if (memories.isNotEmpty)
          StructuredFacetValue(
            value: 'all',
            label: '全部状态',
            count: memories.where((m) => m.status != 'deleted').length,
          ),
      ],
      'is': [
        if (archivedCount > 0)
          StructuredFacetValue(
            value: 'archived',
            label: '已归档/提炼',
            count: archivedCount,
          ),
        if (pendingCount > 0)
          StructuredFacetValue(
            value: 'pending',
            label: '待提炼提案',
            count: pendingCount,
          ),
        if (confirmedCount > 0)
          StructuredFacetValue(
            value: 'confirmed',
            label: '已确认',
            count: confirmedCount,
          ),
        if (longCount > 0)
          StructuredFacetValue(value: 'long', label: '长期', count: longCount),
        if (shortCount > 0)
          StructuredFacetValue(value: 'short', label: '短期', count: shortCount),
        if (legacy.isNotEmpty)
          StructuredFacetValue(
            value: 'legacy',
            label: '历史定论',
            count: legacy.length,
          ),
      ],
    },
  );
}
