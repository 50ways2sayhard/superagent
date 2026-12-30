import '../../../core/models/hub_models.dart';
import '../../../core/search/structured_search_query.dart';

/// Builds a `ticketId -> trimmed project` lookup map from [tickets].
Map<String, String> buildTicketProjectMap(Iterable<TicketSummary> tickets) => {
  for (final t in tickets)
    if ((t.project?.trim() ?? '').isNotEmpty) t.id: t.project!.trim(),
};

/// Resolves the effective project for [deliverable], falling back to the
/// originating ticket's project when [deliverable.project] is unset.
String? resolveDeliverableProject(
  DeliverableView deliverable, {
  Map<String, String>? ticketProjectById,
  Iterable<TicketSummary>? tickets,
}) {
  final direct = deliverable.project?.trim();
  if (direct != null && direct.isNotEmpty) return direct;
  if (ticketProjectById != null) {
    return ticketProjectById[deliverable.ticketId];
  }
  if (tickets != null) {
    for (final t in tickets) {
      if (t.id == deliverable.ticketId &&
          (t.project?.trim().isNotEmpty ?? false)) {
        return t.project!.trim();
      }
    }
  }
  return null;
}

String artifactPrimaryKindOf(DeliverableView d) {
  if (d.pr != null || d.kind == 'pr') return 'pr';
  if (d.kind == 'summary') return 'summary';
  if (d.kind == 'plan_doc') return 'plan_doc';
  if (d.kind == 'report') return 'report';
  if (d.kind == 'file') return 'file';
  if (d.kind == 'link') return 'link';
  if (d.kind == 'document') return 'document';
  if (d.allFilePaths.isNotEmpty) return 'file';
  return 'document';
}

String artifactKindDisplayLabel(String kind) => switch (kind) {
  'document' => '文档',
  'report' => '报告',
  'summary' => '结项总结',
  'plan_doc' => '计划文档',
  'file' => '文件',
  'pr' => 'PR',
  'link' => '链接',
  'curated' => '精选',
  _ => kind,
};

String normalizeArtifactKindValue(String raw) {
  final norm = raw.trim().toLowerCase();
  return switch (norm) {
    'document' || 'doc' || '文档' => 'document',
    'report' || '报告' => 'report',
    'summary' || '结项总结' || '总结' => 'summary',
    'plan_doc' || '计划文档' => 'plan_doc',
    'file' || '文件' => 'file',
    'pr' => 'pr',
    'link' || '链接' => 'link',
    'curated' || '精选' => 'curated',
    _ => norm,
  };
}

String _normalizeArtifactStatusValue(String raw) {
  final norm = raw.trim().toLowerCase();
  return switch (norm) {
    '等待确认' => 'waiting',
    '阻塞' => 'blocked',
    '失败' => 'failed',
    '已丢弃' => 'dropped',
    '完成' || '就绪' => 'ready',
    _ => norm,
  };
}

String _statusDisplayLabel(String status) => switch (status) {
  'ready' => '已完成',
  'waiting' => '等待确认',
  'blocked' => '阻塞',
  'failed' => '失败',
  'dropped' => '已丢弃',
  _ => status,
};

String _artifactDisplayTypeFormatter(String raw) =>
    artifactKindDisplayLabel(normalizeArtifactKindValue(raw));

final StructuredSearchSchema kArtifactSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'type',
      aliases: ['kind'],
      label: '类型',
      description: '按产物类型筛选（文档 / 报告 / 文件 / PR）',
      displayValueFormatter: _artifactDisplayTypeFormatter,
    ),
    const StructuredQualifierSpec(
      key: 'project',
      aliases: ['repo'],
      label: '项目',
      description: '按所属项目筛选',
    ),
    const StructuredQualifierSpec(
      key: 'role',
      label: '角色',
      description: '按产出角色筛选',
    ),
    const StructuredQualifierSpec(
      key: 'is',
      label: '属性',
      description: '精选 / 含 PR / 含文件 / 来源',
    ),
    const StructuredQualifierSpec(
      key: 'plan',
      label: '计划',
      description: '按所属计划筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'ticket',
      label: '工单',
      description: '按关联工单筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'has',
      label: '包含',
      description: '按包含内容筛选（pr / file / link）',
      showInTopLevel: false,
    ),
    const StructuredQualifierSpec(
      key: 'status',
      label: '状态',
      description: '按产物状态筛选',
      showInTopLevel: false,
    ),
  ],
  quickFilters: const [
    StructuredQuickFilterSpec(
      id: 'is.curated',
      qualifierKey: 'is',
      value: 'curated',
      label: '精选产物',
    ),
    StructuredQuickFilterSpec(
      id: 'is.pr',
      qualifierKey: 'is',
      value: 'pr',
      label: '含 PR',
    ),
    StructuredQuickFilterSpec(
      id: 'is.file',
      qualifierKey: 'is',
      value: 'file',
      label: '含关联文件',
    ),
    StructuredQuickFilterSpec(
      id: 'is.plan',
      qualifierKey: 'is',
      value: 'plan',
      label: '来自计划',
    ),
  ],
  normalizeValue: (key, raw) {
    if (key == 'type') return normalizeArtifactKindValue(raw);
    if (key == 'status') return _normalizeArtifactStatusValue(raw);
    return raw.trim().toLowerCase();
  },
);

StructuredSearchQuery parseArtifactSearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kArtifactSearchSchema);

/// Extracts positive (non-negated) free-text terms from [query] joined by a
/// single space for forwarding to the Hub `deliverables` full-text search
/// endpoint, or `null` when no positive free-text terms are present.
String? extractDeliverableRemoteSearchQuery(StructuredSearchQuery query) {
  final terms = <String>[
    for (final t in query.tokens)
      if (t.kind == StructuredTokenKind.text &&
          !t.negated &&
          t.term.trim().isNotEmpty)
        t.term.trim(),
  ];
  if (terms.isEmpty) return null;
  return terms.join(' ');
}

/// A deliverable matched by local metadata and/or Hub full-text body search.
class ArtifactSearchMatch {
  final DeliverableView deliverable;
  final bool matchedByBody;

  const ArtifactSearchMatch({
    required this.deliverable,
    this.matchedByBody = false,
  });
}

/// Merges local summary matches with Hub full-text search results by
/// `reportId`, applying structured qualifiers and negated tokens locally
/// without discarding Hub body-only hits.
List<ArtifactSearchMatch> mergeArtifactSearchMatches({
  required StructuredSearchQuery query,
  required List<DeliverableView> localArtifacts,
  required List<DeliverableView> remoteArtifacts,
  required String? Function(DeliverableView) resolveProject,
  String? projectScope,
}) {
  final normalizedScope = projectScope?.trim().toLowerCase() ?? '';
  final matches = <ArtifactSearchMatch>[];
  final seenReportIds = <int>{};

  bool inScope(DeliverableView d, String? resolvedProject) {
    if (normalizedScope.isEmpty) return true;
    return (resolvedProject?.trim().toLowerCase() ?? '') == normalizedScope;
  }

  for (final d in localArtifacts) {
    if (d.kind == 'handoff') continue;
    final proj = resolveProject(d);
    if (!inScope(d, proj)) continue;
    if (matchesArtifactSearchQuery(query, d, resolvedProject: proj)) {
      if (seenReportIds.add(d.reportId)) {
        matches.add(ArtifactSearchMatch(deliverable: d, matchedByBody: false));
      }
    }
  }

  if (remoteArtifacts.isNotEmpty &&
      extractDeliverableRemoteSearchQuery(query) != null) {
    for (final d in remoteArtifacts) {
      if (d.kind == 'handoff') continue;
      if (seenReportIds.contains(d.reportId)) continue;
      final proj = resolveProject(d);
      if (!inScope(d, proj)) continue;
      if (!matchesArtifactSearchQuery(
        query,
        d,
        resolvedProject: proj,
        matchPositiveTextTerms: false,
      )) {
        continue;
      }
      final matchedLocalMetadata = matchesArtifactSearchQuery(
        query,
        d,
        resolvedProject: proj,
        matchPositiveTextTerms: true,
      );
      if (seenReportIds.add(d.reportId)) {
        matches.add(
          ArtifactSearchMatch(
            deliverable: d,
            matchedByBody: !matchedLocalMetadata,
          ),
        );
      }
    }
  }

  return matches;
}

bool matchesArtifactSearchQuery(
  StructuredSearchQuery query,
  DeliverableView d, {
  String? resolvedProject,
  bool matchPositiveTextTerms = true,
}) {
  if (d.kind == 'handoff') return false;
  return query.matches(
    matchPositiveTextTerms: matchPositiveTextTerms,
    matchQualifier: (key, val) =>
        _matchesArtifactQualifier(d, key, val, resolvedProject),
    buildHaystack: () {
      final primaryKind = artifactPrimaryKindOf(d);
      final rawKind = d.kind;
      return [
        d.title ?? '',
        d.body ?? '',
        d.ticketTitle ?? '',
        d.ticketId,
        resolvedProject ?? '',
        d.role ?? '',
        primaryKind,
        artifactKindDisplayLabel(primaryKind),
        rawKind ?? '',
        rawKind != null ? artifactKindDisplayLabel(rawKind) : '',
        d.curated ? '精选 curated' : '',
        d.planTitle ?? '',
        d.planSlug ?? '',
        d.pr ?? '',
        ...d.allFilePaths,
        ...d.links,
      ].join(' ');
    },
  );
}

bool _matchesArtifactQualifier(
  DeliverableView d,
  String key,
  String rawValue,
  String? resolvedProject,
) {
  final v = rawValue.trim().toLowerCase();
  if (v.isEmpty) return true;
  return switch (key) {
    'type' => _matchesType(d, v),
    'project' =>
      (resolvedProject?.trim().toLowerCase() == v) ||
          (d.projectId?.trim().toLowerCase() == v),
    'role' => d.role?.trim().toLowerCase() == v,
    'is' => _matchesIs(d, v),
    'has' => _matchesHas(d, v),
    'plan' => _matchesPlan(d, v),
    'ticket' =>
      d.ticketId.trim().toLowerCase() == v ||
          (d.ticketTitle?.toLowerCase().contains(v) ?? false),
    'status' =>
      d.status.trim().toLowerCase() == _normalizeArtifactStatusValue(v),
    _ => false,
  };
}

bool _matchesType(DeliverableView d, String v) {
  final norm = normalizeArtifactKindValue(v);
  if (norm == 'curated') return d.curated;
  if (norm == 'pr') return d.pr != null || d.kind == 'pr';
  if (norm == 'file') {
    return artifactPrimaryKindOf(d) == 'file' || d.allFilePaths.isNotEmpty;
  }
  return artifactPrimaryKindOf(d) == norm || (d.kind?.toLowerCase() == norm);
}

bool _matchesIs(DeliverableView d, String v) => switch (v) {
  'curated' || '精选' => d.curated,
  'pr' => d.pr != null || d.kind == 'pr',
  'file' || '文件' => d.allFilePaths.isNotEmpty || d.kind == 'file',
  'link' || '链接' => d.links.isNotEmpty || d.kind == 'link',
  'plan' || '计划' => d.hasSourcePlan,
  'ticket' || '工单' => d.hasSourceTicket,
  'ready' ||
  'waiting' ||
  'blocked' ||
  'failed' ||
  'dropped' => d.status.trim().toLowerCase() == v,
  _ => false,
};

bool _matchesHas(DeliverableView d, String v) => switch (v) {
  'pr' => d.pr != null,
  'file' || 'files' || '文件' => d.allFilePaths.isNotEmpty,
  'link' || 'links' || '链接' => d.links.isNotEmpty,
  _ => false,
};

bool _matchesPlan(DeliverableView d, String v) {
  final cleaned = v.startsWith('#') ? v.substring(1) : v;
  if (cleaned.isEmpty) return false;
  return (d.resolvedPlanSlug?.toLowerCase() == cleaned) ||
      (d.planId?.toString() == cleaned) ||
      (d.planTitle?.toLowerCase().contains(cleaned) ?? false);
}

StructuredSearchFacets buildArtifactSearchFacets(
  List<DeliverableView> items, {
  required String? Function(DeliverableView) resolveProject,
}) {
  final typeCounts = <String, int>{};
  final projectCounts = <String, int>{};
  final roleCounts = <String, int>{};
  final planCounts = <String, int>{};
  final planLabels = <String, String>{};
  final planSubtitles = <String, String?>{};
  final ticketCounts = <String, int>{};
  final ticketSubtitles = <String, String?>{};
  final statusCounts = <String, int>{};

  var curatedCount = 0;
  var prCount = 0;
  var fileCount = 0;
  var linkCount = 0;
  var hasPrCount = 0;
  var hasFileCount = 0;
  var hasLinkCount = 0;
  var planSourceCount = 0;
  var ticketSourceCount = 0;

  for (final d in items) {
    if (d.kind == 'handoff') continue;

    final pk = artifactPrimaryKindOf(d);
    typeCounts[pk] = (typeCounts[pk] ?? 0) + 1;

    final proj = resolveProject(d)?.trim();
    if (proj != null && proj.isNotEmpty) {
      projectCounts[proj] = (projectCounts[proj] ?? 0) + 1;
    }

    final role = d.role?.trim();
    if (role != null && role.isNotEmpty) {
      roleCounts[role] = (roleCounts[role] ?? 0) + 1;
    }

    if (d.hasSourcePlan) {
      planSourceCount++;
      final planSlug = d.resolvedPlanSlug;
      final planId = d.planId;
      final planVal = (planSlug != null && planSlug.isNotEmpty)
          ? planSlug
          : (planId != null ? '$planId' : '');
      if (planVal.isNotEmpty) {
        planCounts[planVal] = (planCounts[planVal] ?? 0) + 1;
        planLabels[planVal] = (planSlug != null && planSlug.isNotEmpty)
            ? planSlug
            : '#$planId';
        final existingSub = planSubtitles[planVal];
        if (existingSub == null || existingSub.isEmpty) {
          planSubtitles[planVal] = d.planTitle;
        }
      }
    }

    if (d.hasSourceTicket) {
      ticketSourceCount++;
      final tid = d.ticketId.trim();
      if (tid.isNotEmpty) {
        ticketCounts[tid] = (ticketCounts[tid] ?? 0) + 1;
        final existingSub = ticketSubtitles[tid];
        if (existingSub == null || existingSub.isEmpty) {
          ticketSubtitles[tid] = d.ticketTitle;
        }
      }
    }

    if (d.curated) curatedCount++;
    if (d.pr != null || d.kind == 'pr') prCount++;
    if (d.allFilePaths.isNotEmpty || d.kind == 'file') fileCount++;
    if (d.links.isNotEmpty || d.kind == 'link') linkCount++;
    if (d.pr != null) hasPrCount++;
    if (d.allFilePaths.isNotEmpty) hasFileCount++;
    if (d.links.isNotEmpty) hasLinkCount++;

    final st = d.status.trim().toLowerCase();
    if (st.isNotEmpty) {
      statusCounts[st] = (statusCounts[st] ?? 0) + 1;
    }
  }

  final isFlags = <StructuredFacetValue>[
    if (curatedCount > 0)
      StructuredFacetValue(
        value: 'curated',
        label: '精选产物',
        count: curatedCount,
      ),
    if (prCount > 0)
      StructuredFacetValue(value: 'pr', label: '含 PR', count: prCount),
    if (fileCount > 0)
      StructuredFacetValue(value: 'file', label: '含关联文件', count: fileCount),
    if (linkCount > 0)
      StructuredFacetValue(value: 'link', label: '含链接', count: linkCount),
    if (planSourceCount > 0)
      StructuredFacetValue(
        value: 'plan',
        label: '来自计划',
        count: planSourceCount,
      ),
    if (ticketSourceCount > 0)
      StructuredFacetValue(
        value: 'ticket',
        label: '来自工单',
        count: ticketSourceCount,
      ),
  ];
  for (final entry in statusCounts.entries) {
    if (entry.key != 'ready' && entry.value > 0) {
      isFlags.add(
        StructuredFacetValue(
          value: entry.key,
          label: _statusDisplayLabel(entry.key),
          count: entry.value,
        ),
      );
    }
  }

  final hasFlags = <StructuredFacetValue>[
    if (hasPrCount > 0)
      StructuredFacetValue(value: 'pr', label: '含 PR', count: hasPrCount),
    if (hasFileCount > 0)
      StructuredFacetValue(value: 'file', label: '含关联文件', count: hasFileCount),
    if (hasLinkCount > 0)
      StructuredFacetValue(value: 'link', label: '含链接', count: hasLinkCount),
  ];

  return StructuredSearchFacets(
    byKey: {
      'type': StructuredSearchFacets.sortFacets([
        for (final e in typeCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: artifactKindDisplayLabel(e.key),
            count: e.value,
          ),
      ]),
      'project': StructuredSearchFacets.sortFacets([
        for (final e in projectCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'role': StructuredSearchFacets.sortFacets([
        for (final e in roleCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'plan': StructuredSearchFacets.sortFacets([
        for (final e in planCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: planLabels[e.key] ?? e.key,
            subtitle: planSubtitles[e.key],
            count: e.value,
          ),
      ]),
      'ticket': StructuredSearchFacets.sortFacets([
        for (final e in ticketCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: e.key,
            subtitle: ticketSubtitles[e.key],
            count: e.value,
          ),
      ]),
      'is': isFlags,
      'has': hasFlags,
      'status': StructuredSearchFacets.sortFacets([
        for (final e in statusCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _statusDisplayLabel(e.key),
            count: e.value,
          ),
      ]),
    },
  );
}
