import '../../../core/models/hub_models.dart';
import '../../../core/search/structured_search_query.dart';

// ---------------------------------------------------------------------------
// Skills
// ---------------------------------------------------------------------------

String _normalizeSkillBind(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '始终注入' || '全局' => 'always',
    '按能力匹配' || '匹配' => 'match',
    _ => v,
  };
}

String _skillBindLabel(String raw) => switch (_normalizeSkillBind(raw)) {
  'always' => '始终注入',
  'match' => '按能力匹配',
  final other => other,
};

final StructuredSearchSchema kSkillSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'bind',
      aliases: ['mode', 'type'],
      label: '注入方式',
      description: '始终注入 (always) / 按能力匹配 (match)',
      displayValueFormatter: _skillBindLabel,
    ),
    const StructuredQualifierSpec(
      key: 'capability',
      aliases: ['cap', 'when'],
      label: '匹配能力',
      description: '按触发能力筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'version',
      label: '版本',
      description: '按技能版本号筛选',
      showInTopLevel: false,
    ),
  ],
  quickFilters: const [
    StructuredQuickFilterSpec(
      id: 'bind.always',
      qualifierKey: 'bind',
      value: 'always',
      label: '始终注入',
    ),
    StructuredQuickFilterSpec(
      id: 'bind.match',
      qualifierKey: 'bind',
      value: 'match',
      label: '按能力匹配',
    ),
  ],
  normalizeValue: (key, raw) =>
      key == 'bind' ? _normalizeSkillBind(raw) : raw.trim().toLowerCase(),
);

StructuredSearchQuery parseSkillSearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kSkillSearchSchema);

bool matchesSkillSearchQuery(
  StructuredSearchQuery query,
  LocalSkillSummaryView skill,
) {
  if (!query.hasActiveFilters) return true;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'bind' => skill.bind.trim().toLowerCase() == _normalizeSkillBind(v),
        'capability' => skill.whenCapability?.trim().toLowerCase() == v,
        'version' => skill.version.trim().toLowerCase() == v,
        _ => false,
      };
    },
    buildHaystack: () => [
      skill.name,
      skill.description ?? '',
      skill.bind,
      _skillBindLabel(skill.bind),
      skill.whenCapability ?? '',
      skill.version,
    ].join(' '),
  );
}

StructuredSearchFacets buildSkillSearchFacets(
  List<LocalSkillSummaryView> skills,
) {
  final bindCounts = <String, int>{};
  final capCounts = <String, int>{};
  final versionCounts = <String, int>{};

  for (final s in skills) {
    final b = s.bind.trim().toLowerCase();
    if (b.isNotEmpty) bindCounts[b] = (bindCounts[b] ?? 0) + 1;
    final cap = s.whenCapability?.trim();
    if (cap != null && cap.isNotEmpty) {
      capCounts[cap] = (capCounts[cap] ?? 0) + 1;
    }
    final ver = s.version.trim();
    if (ver.isNotEmpty) versionCounts[ver] = (versionCounts[ver] ?? 0) + 1;
  }

  return StructuredSearchFacets(
    byKey: {
      'bind': StructuredSearchFacets.sortFacets([
        for (final e in bindCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _skillBindLabel(e.key),
            count: e.value,
          ),
      ]),
      'capability': StructuredSearchFacets.sortFacets([
        for (final e in capCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'version': StructuredSearchFacets.sortFacets([
        for (final e in versionCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
    },
  );
}

// ---------------------------------------------------------------------------
// MCP
// ---------------------------------------------------------------------------

String _normalizeEnabledStatus(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '已启用' || '启用' || 'on' || 'active' => 'enabled',
    '已停用' || '停用' || '关闭' || 'off' || 'inactive' => 'disabled',
    _ => v,
  };
}

String _enabledStatusLabel(String raw) =>
    switch (_normalizeEnabledStatus(raw)) {
      'enabled' => '已启用',
      'disabled' => '已停用',
      final other => other,
    };

String _accessLabel(String raw) => switch (raw.trim().toLowerCase()) {
  'read_only' => '只读',
  'read_write' => '读写',
  final other => other,
};

final StructuredSearchSchema kMcpSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'status',
      aliases: ['is'],
      label: '状态',
      description: '已启用 (enabled) / 已停用 (disabled)',
      displayValueFormatter: _enabledStatusLabel,
    ),
    const StructuredQualifierSpec(
      key: 'transport',
      aliases: ['type'],
      label: '传输协议',
      description: 'stdio / http',
    ),
    const StructuredQualifierSpec(
      key: 'access',
      label: '访问权限',
      description: '只读 (read_only) / 读写 (read_write)',
      displayValueFormatter: _accessLabel,
    ),
  ],
  quickFilters: const [
    StructuredQuickFilterSpec(
      id: 'status.enabled',
      qualifierKey: 'status',
      value: 'enabled',
      label: '已启用',
    ),
    StructuredQuickFilterSpec(
      id: 'status.disabled',
      qualifierKey: 'status',
      value: 'disabled',
      label: '已停用',
    ),
    StructuredQuickFilterSpec(
      id: 'transport.http',
      qualifierKey: 'transport',
      value: 'http',
      label: 'HTTP',
    ),
    StructuredQuickFilterSpec(
      id: 'transport.stdio',
      qualifierKey: 'transport',
      value: 'stdio',
      label: 'stdio',
    ),
  ],
  normalizeValue: (key, raw) =>
      key == 'status' ? _normalizeEnabledStatus(raw) : raw.trim().toLowerCase(),
);

StructuredSearchQuery parseMcpSearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kMcpSearchSchema);

bool matchesMcpSearchQuery(
  StructuredSearchQuery query,
  IntegrationView item, {
  required String endpointText,
}) {
  if (!query.hasActiveFilters) return true;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'status' => switch (_normalizeEnabledStatus(v)) {
          'enabled' => item.enabled,
          'disabled' => !item.enabled,
          _ => false,
        },
        'transport' => item.transport.toLowerCase() == v,
        'access' => item.accessMode.toLowerCase() == v,
        _ => false,
      };
    },
    buildHaystack: () => [
      item.name,
      item.id,
      endpointText,
      item.transport,
      item.accessMode,
      item.enabled ? 'enabled 已启用' : 'disabled 已停用',
    ].join(' '),
  );
}

StructuredSearchFacets buildMcpSearchFacets(List<IntegrationView> mcps) {
  var enabledCount = 0;
  var disabledCount = 0;
  final transportCounts = <String, int>{};
  final accessCounts = <String, int>{};

  for (final item in mcps) {
    if (item.enabled) {
      enabledCount++;
    } else {
      disabledCount++;
    }
    final tr = item.transport.toLowerCase();
    transportCounts[tr] = (transportCounts[tr] ?? 0) + 1;
    final acc = item.accessMode.toLowerCase();
    accessCounts[acc] = (accessCounts[acc] ?? 0) + 1;
  }

  return StructuredSearchFacets(
    byKey: {
      'status': [
        if (enabledCount > 0)
          StructuredFacetValue(
            value: 'enabled',
            label: '已启用',
            count: enabledCount,
          ),
        if (disabledCount > 0)
          StructuredFacetValue(
            value: 'disabled',
            label: '已停用',
            count: disabledCount,
          ),
      ],
      'transport': StructuredSearchFacets.sortFacets([
        for (final e in transportCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: e.key.toUpperCase(),
            count: e.value,
          ),
      ]),
      'access': StructuredSearchFacets.sortFacets([
        for (final e in accessCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _accessLabel(e.key),
            count: e.value,
          ),
      ]),
    },
  );
}

// ---------------------------------------------------------------------------
// Plugins (pure-Dart model to avoid importing UI's plugin_entry_model.dart)
// ---------------------------------------------------------------------------

class PluginSearchItem {
  final String id;
  final String displayName;
  final String? description;
  final String sourceHint;
  final String? version;
  final bool isEnabled;
  final bool isLink;
  final bool supportsAuth;
  final bool supportsChannel;
  final bool supportsNotices;
  final bool hasMissingDeps;

  const PluginSearchItem({
    required this.id,
    required this.displayName,
    this.description,
    required this.sourceHint,
    this.version,
    required this.isEnabled,
    required this.isLink,
    required this.supportsAuth,
    required this.supportsChannel,
    required this.supportsNotices,
    required this.hasMissingDeps,
  });
}

final StructuredSearchSchema kPluginSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'status',
      label: '状态',
      description: '已启用 (enabled) / 已停用 (disabled)',
      displayValueFormatter: _enabledStatusLabel,
    ),
    const StructuredQualifierSpec(
      key: 'is',
      label: '能力与状态',
      description: '认证 / 渠道 / 通知 / 本地链接 / 缺依赖',
    ),
    const StructuredQualifierSpec(
      key: 'install',
      label: '安装方式',
      description: 'link / managed',
      showInTopLevel: false,
    ),
  ],
  quickFilters: const [
    StructuredQuickFilterSpec(
      id: 'status.enabled',
      qualifierKey: 'status',
      value: 'enabled',
      label: '已启用',
    ),
    StructuredQuickFilterSpec(
      id: 'status.disabled',
      qualifierKey: 'status',
      value: 'disabled',
      label: '已停用',
    ),
    StructuredQuickFilterSpec(
      id: 'is.auth',
      qualifierKey: 'is',
      value: 'auth',
      label: '支持认证',
    ),
    StructuredQuickFilterSpec(
      id: 'is.missing_deps',
      qualifierKey: 'is',
      value: 'missing_deps',
      label: '缺依赖',
    ),
  ],
  normalizeValue: (key, raw) =>
      key == 'status' ? _normalizeEnabledStatus(raw) : raw.trim().toLowerCase(),
);

StructuredSearchQuery parsePluginSearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kPluginSearchSchema);

bool matchesPluginSearchQuery(
  StructuredSearchQuery query,
  PluginSearchItem item,
) {
  if (!query.hasActiveFilters) return true;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'status' => switch (_normalizeEnabledStatus(v)) {
          'enabled' => item.isEnabled,
          'disabled' => !item.isEnabled,
          _ => false,
        },
        'is' => switch (v) {
          'enabled' || '已启用' => item.isEnabled,
          'disabled' || '已停用' => !item.isEnabled,
          'auth' || '认证' => item.supportsAuth,
          'channel' || '渠道' => item.supportsChannel,
          'notices' || 'notice' || '通知' => item.supportsNotices,
          'link' || '本地链接' => item.isLink,
          'missing_deps' || '缺依赖' => item.hasMissingDeps,
          _ => false,
        },
        'install' => switch (v) {
          'link' => item.isLink,
          'managed' => !item.isLink,
          _ => false,
        },
        _ => false,
      };
    },
    buildHaystack: () => [
      item.displayName,
      item.description ?? '',
      item.id,
      item.sourceHint,
      item.version ?? '',
      item.isEnabled ? 'enabled 已启用' : 'disabled 已停用',
      item.isLink ? 'link' : 'managed',
      if (item.hasMissingDeps) 'missing_deps 缺依赖',
    ].join(' '),
  );
}

StructuredSearchFacets buildPluginSearchFacets(List<PluginSearchItem> items) {
  var enabledCount = 0;
  var disabledCount = 0;
  var authCount = 0;
  var channelCount = 0;
  var noticesCount = 0;
  var linkCount = 0;
  var managedCount = 0;
  var missingDepsCount = 0;

  for (final item in items) {
    if (item.isEnabled) {
      enabledCount++;
    } else {
      disabledCount++;
    }
    if (item.supportsAuth) authCount++;
    if (item.supportsChannel) channelCount++;
    if (item.supportsNotices) noticesCount++;
    if (item.isLink) {
      linkCount++;
    } else {
      managedCount++;
    }
    if (item.hasMissingDeps) missingDepsCount++;
  }

  return StructuredSearchFacets(
    byKey: {
      'status': [
        if (enabledCount > 0)
          StructuredFacetValue(
            value: 'enabled',
            label: '已启用',
            count: enabledCount,
          ),
        if (disabledCount > 0)
          StructuredFacetValue(
            value: 'disabled',
            label: '已停用',
            count: disabledCount,
          ),
      ],
      'is': [
        if (enabledCount > 0)
          StructuredFacetValue(
            value: 'enabled',
            label: '已启用',
            count: enabledCount,
          ),
        if (disabledCount > 0)
          StructuredFacetValue(
            value: 'disabled',
            label: '已停用',
            count: disabledCount,
          ),
        if (authCount > 0)
          StructuredFacetValue(value: 'auth', label: '支持认证', count: authCount),
        if (channelCount > 0)
          StructuredFacetValue(
            value: 'channel',
            label: '支持渠道',
            count: channelCount,
          ),
        if (noticesCount > 0)
          StructuredFacetValue(
            value: 'notices',
            label: '支持通知',
            count: noticesCount,
          ),
        if (linkCount > 0)
          StructuredFacetValue(value: 'link', label: '本地链接', count: linkCount),
        if (missingDepsCount > 0)
          StructuredFacetValue(
            value: 'missing_deps',
            label: '缺依赖',
            count: missingDepsCount,
          ),
      ],
      'install': [
        if (linkCount > 0)
          StructuredFacetValue(value: 'link', label: '本地链接', count: linkCount),
        if (managedCount > 0)
          StructuredFacetValue(
            value: 'managed',
            label: '托管安装',
            count: managedCount,
          ),
      ],
    },
  );
}
