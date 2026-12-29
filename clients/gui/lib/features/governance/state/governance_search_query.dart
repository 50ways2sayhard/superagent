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

// ---------------------------------------------------------------------------
// Projects
// ---------------------------------------------------------------------------

String _normalizeProjectKind(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '本地' || '本地目录' || '目录' => 'local',
    '远程' || '仓库' || 'git仓库' || 'git 仓库' => 'git',
    _ => v,
  };
}

String _projectKindLabel(String raw) => switch (_normalizeProjectKind(raw)) {
  'local' => '本地目录',
  'git' => 'Git 仓库',
  final other => other,
};

String _normalizeProjectFlag(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '有负责人' || '已指派' => 'owned',
    '无负责人' || '未指派' => 'unowned',
    _ => v,
  };
}

String _projectFlagLabel(String raw) => switch (_normalizeProjectFlag(raw)) {
  'owned' => '有负责人',
  'unowned' => '无负责人',
  final other => other,
};

final StructuredSearchSchema kProjectSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'kind',
      aliases: ['type'],
      label: '类型',
      description: '本地目录 (local) / Git 仓库 (git)',
      displayValueFormatter: _projectKindLabel,
    ),
    const StructuredQualifierSpec(
      key: 'owner',
      aliases: ['role'],
      label: '负责人',
      description: '按项目负责人角色筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'branch',
      label: '分支',
      description: '按 Git 分支筛选',
      hideWhenEmptyFacets: true,
      showInTopLevel: false,
    ),
    const StructuredQualifierSpec(
      key: 'is',
      label: '指派状态',
      description: '有负责人 (owned) / 无负责人 (unowned)',
      displayValueFormatter: _projectFlagLabel,
      showInTopLevel: false,
    ),
  ],
  quickFilters: const [
    StructuredQuickFilterSpec(
      id: 'kind.local',
      qualifierKey: 'kind',
      value: 'local',
      label: '本地目录',
    ),
    StructuredQuickFilterSpec(
      id: 'kind.git',
      qualifierKey: 'kind',
      value: 'git',
      label: 'Git 仓库',
    ),
  ],
  normalizeValue: (key, raw) => switch (key) {
    'kind' => _normalizeProjectKind(raw),
    'is' => _normalizeProjectFlag(raw),
    _ => raw.trim().toLowerCase(),
  },
);

StructuredSearchQuery parseProjectSearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kProjectSearchSchema);

bool matchesProjectSearchQuery(
  StructuredSearchQuery query,
  ProjectView project,
) {
  if (!query.hasActiveFilters) return true;
  final hasOwner =
      project.ownerRole != null && project.ownerRole!.trim().isNotEmpty;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'kind' => project.kind.trim().toLowerCase() == _normalizeProjectKind(v),
        'owner' => project.ownerRole?.trim().toLowerCase() == v,
        'branch' => project.branch?.trim().toLowerCase() == v,
        'is' => switch (_normalizeProjectFlag(v)) {
          'owned' => hasOwner,
          'unowned' => !hasOwner,
          _ => false,
        },
        _ => false,
      };
    },
    buildHaystack: () => [
      project.name,
      project.id ?? '',
      project.kind,
      _projectKindLabel(project.kind),
      project.path ?? '',
      project.gitUrl ?? '',
      project.branch ?? '',
      project.ownerRole ?? '',
      project.description ?? '',
    ].join(' '),
  );
}

StructuredSearchFacets buildProjectSearchFacets(List<ProjectView> projects) {
  final kindCounts = <String, int>{};
  final ownerCounts = <String, int>{};
  final branchCounts = <String, int>{};
  var ownedCount = 0;
  var unownedCount = 0;

  for (final p in projects) {
    final k = p.kind.trim().toLowerCase();
    if (k.isNotEmpty) kindCounts[k] = (kindCounts[k] ?? 0) + 1;
    final owner = p.ownerRole?.trim();
    if (owner != null && owner.isNotEmpty) {
      ownerCounts[owner] = (ownerCounts[owner] ?? 0) + 1;
      ownedCount++;
    } else {
      unownedCount++;
    }
    final branch = p.branch?.trim();
    if (branch != null && branch.isNotEmpty) {
      branchCounts[branch] = (branchCounts[branch] ?? 0) + 1;
    }
  }

  return StructuredSearchFacets(
    byKey: {
      'kind': StructuredSearchFacets.sortFacets([
        for (final e in kindCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _projectKindLabel(e.key),
            count: e.value,
          ),
      ]),
      'owner': StructuredSearchFacets.sortFacets([
        for (final e in ownerCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'branch': StructuredSearchFacets.sortFacets([
        for (final e in branchCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'is': [
        if (ownedCount > 0)
          StructuredFacetValue(
            value: 'owned',
            label: '有负责人',
            count: ownedCount,
          ),
        if (unownedCount > 0)
          StructuredFacetValue(
            value: 'unowned',
            label: '无负责人',
            count: unownedCount,
          ),
      ],
    },
  );
}

// ---------------------------------------------------------------------------
// Roles
// ---------------------------------------------------------------------------

String _normalizeRoleCollaboration(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '独立' || '独立完成' => 'solo',
    '委派' || '委派协同' => 'delegate',
    '送审' || '完成后送审' => 'review',
    _ => v,
  };
}

String _roleCollaborationLabel(String raw) =>
    switch (_normalizeRoleCollaboration(raw)) {
      'solo' => '独立完成',
      'delegate' => '委派协同',
      'review' => '完成后送审',
      final other => other,
    };

final StructuredSearchSchema kRoleSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'collaboration',
      aliases: ['collab', 'mode'],
      label: '协作模式',
      description: '独立完成 / 委派协同 / 完成后送审',
      displayValueFormatter: _roleCollaborationLabel,
    ),
    const StructuredQualifierSpec(
      key: 'provider',
      label: '模型提供商',
      description: '按模型提供商筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'executor',
      aliases: ['worker'],
      label: '执行器',
      description: '按绑定的本机执行器筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'skill',
      label: '技能',
      description: '按绑定的技能筛选',
      hideWhenEmptyFacets: true,
      showInTopLevel: false,
    ),
    const StructuredQualifierSpec(
      key: 'mcp',
      label: 'MCP 服务',
      description: '按绑定的 MCP 服务筛选',
      hideWhenEmptyFacets: true,
      showInTopLevel: false,
    ),
  ],
  quickFilters: const [
    StructuredQuickFilterSpec(
      id: 'collaboration.solo',
      qualifierKey: 'collaboration',
      value: 'solo',
      label: '独立完成',
    ),
    StructuredQuickFilterSpec(
      id: 'collaboration.delegate',
      qualifierKey: 'collaboration',
      value: 'delegate',
      label: '委派协同',
    ),
    StructuredQuickFilterSpec(
      id: 'collaboration.review',
      qualifierKey: 'collaboration',
      value: 'review',
      label: '完成后送审',
    ),
  ],
  normalizeValue: (key, raw) => key == 'collaboration'
      ? _normalizeRoleCollaboration(raw)
      : raw.trim().toLowerCase(),
);

StructuredSearchQuery parseRoleSearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kRoleSearchSchema);

bool matchesRoleSearchQuery(StructuredSearchQuery query, RoleView role) {
  if (!query.hasActiveFilters) return true;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'collaboration' =>
          role.collaboration.trim().toLowerCase() ==
              _normalizeRoleCollaboration(v),
        'provider' => role.providerName.trim().toLowerCase() == v,
        'executor' => role.workers.any((w) => w.trim().toLowerCase() == v),
        'skill' => role.skills.any((s) => s.trim().toLowerCase() == v),
        'mcp' => role.mcpServers.any((m) => m.trim().toLowerCase() == v),
        _ => false,
      };
    },
    buildHaystack: () => [
      role.name,
      role.id ?? '',
      role.prompt,
      role.providerName,
      role.providerKind,
      role.modelId,
      role.collaboration,
      _roleCollaborationLabel(role.collaboration),
      ...role.workers,
      ...role.skills,
      ...role.mcpServers,
    ].join(' '),
  );
}

StructuredSearchFacets buildRoleSearchFacets(List<RoleView> roles) {
  final collabCounts = <String, int>{};
  final providerCounts = <String, int>{};
  final workerCounts = <String, int>{};
  final skillCounts = <String, int>{};
  final mcpCounts = <String, int>{};

  for (final r in roles) {
    final c = r.collaboration.trim().toLowerCase();
    if (c.isNotEmpty) collabCounts[c] = (collabCounts[c] ?? 0) + 1;
    final p = r.providerName.trim();
    if (p.isNotEmpty) providerCounts[p] = (providerCounts[p] ?? 0) + 1;
    for (final w in r.workers) {
      final trimmed = w.trim();
      if (trimmed.isNotEmpty) {
        workerCounts[trimmed] = (workerCounts[trimmed] ?? 0) + 1;
      }
    }
    for (final s in r.skills) {
      final trimmed = s.trim();
      if (trimmed.isNotEmpty) {
        skillCounts[trimmed] = (skillCounts[trimmed] ?? 0) + 1;
      }
    }
    for (final m in r.mcpServers) {
      final trimmed = m.trim();
      if (trimmed.isNotEmpty) {
        mcpCounts[trimmed] = (mcpCounts[trimmed] ?? 0) + 1;
      }
    }
  }

  return StructuredSearchFacets(
    byKey: {
      'collaboration': StructuredSearchFacets.sortFacets([
        for (final e in collabCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _roleCollaborationLabel(e.key),
            count: e.value,
          ),
      ]),
      'provider': StructuredSearchFacets.sortFacets([
        for (final e in providerCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'executor': StructuredSearchFacets.sortFacets([
        for (final e in workerCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'skill': StructuredSearchFacets.sortFacets([
        for (final e in skillCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'mcp': StructuredSearchFacets.sortFacets([
        for (final e in mcpCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
    },
  );
}

// ---------------------------------------------------------------------------
// Executors (FleetProfileView)
// ---------------------------------------------------------------------------

String _executorAgentLabel(String raw) => switch (raw.trim().toLowerCase()) {
  'claude_code' => 'Claude Code',
  'codex' => 'Codex',
  'pi' => 'Pi',
  final other => other,
};

final StructuredSearchSchema kExecutorSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'agent',
      aliases: ['type'],
      label: 'Agent 类型',
      description: 'claude_code / codex / pi',
      displayValueFormatter: _executorAgentLabel,
    ),
    const StructuredQualifierSpec(
      key: 'provider',
      label: '模型提供商',
      description: '按模型提供商筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'capability',
      aliases: ['cap'],
      label: '能力标签',
      description: '按执行器能力标签筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'satisfies',
      aliases: ['tier'],
      label: '满足等级',
      description: '按满足的能力等级筛选',
      hideWhenEmptyFacets: true,
      showInTopLevel: false,
    ),
  ],
  quickFilters: const [
    StructuredQuickFilterSpec(
      id: 'agent.claude_code',
      qualifierKey: 'agent',
      value: 'claude_code',
      label: 'Claude Code',
    ),
    StructuredQuickFilterSpec(
      id: 'agent.codex',
      qualifierKey: 'agent',
      value: 'codex',
      label: 'Codex',
    ),
    StructuredQuickFilterSpec(
      id: 'agent.pi',
      qualifierKey: 'agent',
      value: 'pi',
      label: 'Pi',
    ),
  ],
);

StructuredSearchQuery parseExecutorSearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kExecutorSearchSchema);

bool matchesExecutorSearchQuery(
  StructuredSearchQuery query,
  FleetProfileView profile,
) {
  if (!query.hasActiveFilters) return true;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'agent' => profile.agent.trim().toLowerCase() == v,
        'provider' => profile.providerName.trim().toLowerCase() == v,
        'capability' => profile.capabilities.any(
          (c) => c.trim().toLowerCase() == v,
        ),
        'satisfies' => profile.satisfies.any(
          (s) => s.trim().toLowerCase() == v,
        ),
        _ => false,
      };
    },
    buildHaystack: () => [
      profile.id,
      profile.agent,
      _executorAgentLabel(profile.agent),
      profile.providerName,
      profile.providerKind,
      profile.model ?? '',
      profile.permissionMode ?? '',
      profile.sandboxPolicy ?? '',
      profile.bin ?? '',
      ...profile.satisfies,
      ...profile.capabilities,
    ].join(' '),
  );
}

StructuredSearchFacets buildExecutorSearchFacets(
  List<FleetProfileView> profiles,
) {
  final agentCounts = <String, int>{};
  final providerCounts = <String, int>{};
  final capCounts = <String, int>{};
  final satisfiesCounts = <String, int>{};

  for (final p in profiles) {
    final a = p.agent.trim().toLowerCase();
    if (a.isNotEmpty) agentCounts[a] = (agentCounts[a] ?? 0) + 1;
    final pr = p.providerName.trim();
    if (pr.isNotEmpty) providerCounts[pr] = (providerCounts[pr] ?? 0) + 1;
    for (final c in p.capabilities) {
      final trimmed = c.trim();
      if (trimmed.isNotEmpty) {
        capCounts[trimmed] = (capCounts[trimmed] ?? 0) + 1;
      }
    }
    for (final s in p.satisfies) {
      final trimmed = s.trim();
      if (trimmed.isNotEmpty) {
        satisfiesCounts[trimmed] = (satisfiesCounts[trimmed] ?? 0) + 1;
      }
    }
  }

  return StructuredSearchFacets(
    byKey: {
      'agent': StructuredSearchFacets.sortFacets([
        for (final e in agentCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _executorAgentLabel(e.key),
            count: e.value,
          ),
      ]),
      'provider': StructuredSearchFacets.sortFacets([
        for (final e in providerCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'capability': StructuredSearchFacets.sortFacets([
        for (final e in capCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'satisfies': StructuredSearchFacets.sortFacets([
        for (final e in satisfiesCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
    },
  );
}

// ---------------------------------------------------------------------------
// Cron jobs
// ---------------------------------------------------------------------------

String _normalizeCronTarget(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '工单' => 'ticket',
    '主会话' => 'main',
    '计划' => 'plan',
    _ => v,
  };
}

String _cronTargetLabel(String raw) => switch (_normalizeCronTarget(raw)) {
  'ticket' => '工单',
  'main' => '主会话',
  'plan' => '计划',
  final other => other,
};

final StructuredSearchSchema kCronSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'status',
      aliases: ['is'],
      label: '状态',
      description: '已启用 (enabled) / 已停用 (disabled)',
      displayValueFormatter: _enabledStatusLabel,
    ),
    const StructuredQualifierSpec(
      key: 'target',
      aliases: ['kind'],
      label: '目标类型',
      description: '工单 (ticket) / 主会话 (main) / 计划 (plan)',
      displayValueFormatter: _cronTargetLabel,
    ),
    const StructuredQualifierSpec(
      key: 'role',
      label: '角色',
      description: '按执行角色筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'project',
      aliases: ['repo'],
      label: '项目',
      description: '按绑定项目筛选',
      hideWhenEmptyFacets: true,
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
      id: 'target.ticket',
      qualifierKey: 'target',
      value: 'ticket',
      label: '工单',
    ),
    StructuredQuickFilterSpec(
      id: 'target.main',
      qualifierKey: 'target',
      value: 'main',
      label: '主会话',
    ),
  ],
  normalizeValue: (key, raw) => switch (key) {
    'status' => _normalizeEnabledStatus(raw),
    'target' => _normalizeCronTarget(raw),
    _ => raw.trim().toLowerCase(),
  },
);

StructuredSearchQuery parseCronSearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kCronSearchSchema);

bool matchesCronSearchQuery(StructuredSearchQuery query, CronJobView job) {
  if (!query.hasActiveFilters) return true;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'status' => switch (_normalizeEnabledStatus(v)) {
          'enabled' => job.enabled,
          'disabled' => !job.enabled,
          _ => false,
        },
        'target' =>
          job.targetKind.trim().toLowerCase() == _normalizeCronTarget(v),
        'role' => job.role?.trim().toLowerCase() == v,
        'project' =>
          job.project?.trim().toLowerCase() == v ||
              job.projectId?.trim().toLowerCase() == v,
        _ => false,
      };
    },
    buildHaystack: () => [
      job.job,
      job.prompt ?? '',
      job.role ?? '',
      job.project ?? '',
      job.projectId ?? '',
      job.targetKind,
      _cronTargetLabel(job.targetKind),
      job.cron ?? '',
      job.scheduleSummary,
      job.timezone ?? '',
      job.enabled ? 'enabled 已启用' : 'disabled 已停用',
    ].join(' '),
  );
}

StructuredSearchFacets buildCronSearchFacets(List<CronJobView> jobs) {
  var enabledCount = 0;
  var disabledCount = 0;
  final targetCounts = <String, int>{};
  final roleCounts = <String, int>{};
  final projectCounts = <String, int>{};

  for (final j in jobs) {
    if (j.enabled) {
      enabledCount++;
    } else {
      disabledCount++;
    }
    final t = j.targetKind.trim().toLowerCase();
    if (t.isNotEmpty) targetCounts[t] = (targetCounts[t] ?? 0) + 1;
    final r = j.role?.trim();
    if (r != null && r.isNotEmpty) roleCounts[r] = (roleCounts[r] ?? 0) + 1;
    final p = j.project?.trim();
    if (p != null && p.isNotEmpty) {
      projectCounts[p] = (projectCounts[p] ?? 0) + 1;
    }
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
      'target': StructuredSearchFacets.sortFacets([
        for (final e in targetCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _cronTargetLabel(e.key),
            count: e.value,
          ),
      ]),
      'role': StructuredSearchFacets.sortFacets([
        for (final e in roleCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'project': StructuredSearchFacets.sortFacets([
        for (final e in projectCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
    },
  );
}

// ---------------------------------------------------------------------------
// Hooks & Hook Runs
// ---------------------------------------------------------------------------

String _normalizeHookScope(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '项目' || '项目级' => 'project',
    '全局' => 'global',
    '计划' => 'plan',
    _ => v,
  };
}

String _hookScopeLabel(String raw) => switch (_normalizeHookScope(raw)) {
  'project' => '项目级',
  'global' => '全局',
  'plan' => '计划',
  final other => other,
};

String _normalizeHookStatus(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '已启用' || '启用' || 'on' || 'active' => 'enabled',
    '已停用' || '停用' || '关闭' || 'off' || 'inactive' => 'disabled',
    '成功' => 'succeeded',
    '失败' => 'failed',
    '超时' => 'timed_out',
    '执行中' => 'running',
    '排队中' => 'pending',
    '已跳过' => 'skipped',
    _ => v,
  };
}

String _hookStatusLabel(String raw) => switch (_normalizeHookStatus(raw)) {
  'enabled' => '已启用',
  'disabled' => '已停用',
  'succeeded' => '成功',
  'failed' => '失败',
  'timed_out' => '超时',
  'running' => '执行中',
  'pending' => '排队中',
  'skipped' => '已跳过',
  final other => other,
};

String _hookEventDisplayLabel(String raw) => switch (raw.trim().toLowerCase()) {
  'plan.completed' => '计划验收通过',
  'plan.cancelled' => '计划取消',
  final other => other,
};

final StructuredSearchSchema kHookSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'scope',
      label: '作用域',
      description: '项目级 (project) / 全局 (global)',
      displayValueFormatter: _hookScopeLabel,
    ),
    const StructuredQualifierSpec(
      key: 'status',
      aliases: ['is'],
      label: '状态',
      description: '已启用 / 已停用，或运行状态 (succeeded / failed / timed_out)',
      displayValueFormatter: _hookStatusLabel,
    ),
    const StructuredQualifierSpec(
      key: 'event',
      aliases: ['on'],
      label: '触发事件',
      description: '计划验收通过 (plan.completed) / 计划取消 (plan.cancelled)',
      displayValueFormatter: _hookEventDisplayLabel,
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'project',
      aliases: ['repo'],
      label: '项目',
      description: '按绑定项目筛选',
      hideWhenEmptyFacets: true,
    ),
    const StructuredQualifierSpec(
      key: 'plan',
      label: '计划',
      description: '按执行记录的计划 slug 筛选',
      hideWhenEmptyFacets: true,
    ),
  ],
  quickFilters: const [
    StructuredQuickFilterSpec(
      id: 'scope.project',
      qualifierKey: 'scope',
      value: 'project',
      label: '项目级',
    ),
    StructuredQuickFilterSpec(
      id: 'scope.global',
      qualifierKey: 'scope',
      value: 'global',
      label: '全局',
    ),
    StructuredQuickFilterSpec(
      id: 'status.failed',
      qualifierKey: 'status',
      value: 'failed',
      label: '执行失败',
    ),
    StructuredQuickFilterSpec(
      id: 'status.enabled',
      qualifierKey: 'status',
      value: 'enabled',
      label: '已启用',
    ),
  ],
  normalizeValue: (key, raw) => switch (key) {
    'scope' => _normalizeHookScope(raw),
    'status' => _normalizeHookStatus(raw),
    _ => raw.trim().toLowerCase(),
  },
);

StructuredSearchQuery parseHookSearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kHookSearchSchema);

bool matchesHookSearchQuery(StructuredSearchQuery query, HookConfigView hook) {
  if (!query.hasActiveFilters) return true;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'scope' => hook.scope.trim().toLowerCase() == _normalizeHookScope(v),
        'status' => switch (_normalizeHookStatus(v)) {
          'enabled' => hook.enabled,
          'disabled' => !hook.enabled,
          _ => false,
        },
        'event' => hook.on.any((e) => e.trim().toLowerCase() == v),
        'project' =>
          hook.project?.trim().toLowerCase() == v ||
              hook.projectId?.trim().toLowerCase() == v,
        'plan' => false,
        _ => false,
      };
    },
    buildHaystack: () => [
      hook.name,
      hook.id,
      hook.scope,
      _hookScopeLabel(hook.scope),
      hook.project ?? '',
      hook.projectId ?? '',
      hook.action.command,
      ...hook.on,
      for (final e in hook.on) _hookEventDisplayLabel(e),
      hook.enabled ? 'enabled 已启用' : 'disabled 已停用',
    ].join(' '),
  );
}

bool matchesHookRunSearchQuery(StructuredSearchQuery query, HookRunView run) {
  if (!query.hasActiveFilters) return true;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'scope' =>
          run.sourceScope.trim().toLowerCase() == _normalizeHookScope(v),
        'status' => run.status.trim().toLowerCase() == _normalizeHookStatus(v),
        'event' => run.event.trim().toLowerCase() == v,
        'project' =>
          run.project?.trim().toLowerCase() == v ||
              run.projectId?.trim().toLowerCase() == v,
        'plan' => run.planSlug?.trim().toLowerCase() == v,
        _ => false,
      };
    },
    buildHaystack: () => [
      run.hookName,
      run.hookId,
      run.id,
      run.sourceScope,
      _hookScopeLabel(run.sourceScope),
      run.event,
      _hookEventDisplayLabel(run.event),
      run.planSlug ?? '',
      run.project ?? '',
      run.projectId ?? '',
      run.status,
      run.statusLabel,
      run.command,
      run.error ?? '',
      run.summary ?? '',
    ].join(' '),
  );
}

StructuredSearchFacets buildHookSearchFacets(
  List<HookConfigView> hooks,
  List<HookRunView> runs,
) {
  final scopeCounts = <String, int>{};
  final statusCounts = <String, int>{};
  final eventCounts = <String, int>{};
  final projectCounts = <String, int>{};
  final planCounts = <String, int>{};

  for (final h in hooks) {
    final s = h.scope.trim().toLowerCase();
    if (s.isNotEmpty) scopeCounts[s] = (scopeCounts[s] ?? 0) + 1;
    final st = h.enabled ? 'enabled' : 'disabled';
    statusCounts[st] = (statusCounts[st] ?? 0) + 1;
    for (final ev in h.on) {
      final trimmed = ev.trim().toLowerCase();
      if (trimmed.isNotEmpty) {
        eventCounts[trimmed] = (eventCounts[trimmed] ?? 0) + 1;
      }
    }
    final proj = h.project?.trim();
    if (proj != null && proj.isNotEmpty) {
      projectCounts[proj] = (projectCounts[proj] ?? 0) + 1;
    }
  }

  for (final r in runs) {
    final s = r.sourceScope.trim().toLowerCase();
    if (s.isNotEmpty) scopeCounts[s] = (scopeCounts[s] ?? 0) + 1;
    final st = r.status.trim().toLowerCase();
    if (st.isNotEmpty) statusCounts[st] = (statusCounts[st] ?? 0) + 1;
    final ev = r.event.trim().toLowerCase();
    if (ev.isNotEmpty) eventCounts[ev] = (eventCounts[ev] ?? 0) + 1;
    final proj = r.project?.trim();
    if (proj != null && proj.isNotEmpty) {
      projectCounts[proj] = (projectCounts[proj] ?? 0) + 1;
    }
    final plan = r.planSlug?.trim();
    if (plan != null && plan.isNotEmpty) {
      planCounts[plan] = (planCounts[plan] ?? 0) + 1;
    }
  }

  return StructuredSearchFacets(
    byKey: {
      'scope': StructuredSearchFacets.sortFacets([
        for (final e in scopeCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _hookScopeLabel(e.key),
            count: e.value,
          ),
      ]),
      'status': StructuredSearchFacets.sortFacets([
        for (final e in statusCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _hookStatusLabel(e.key),
            count: e.value,
          ),
      ]),
      'event': StructuredSearchFacets.sortFacets([
        for (final e in eventCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _hookEventDisplayLabel(e.key),
            count: e.value,
          ),
      ]),
      'project': StructuredSearchFacets.sortFacets([
        for (final e in projectCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
      'plan': StructuredSearchFacets.sortFacets([
        for (final e in planCounts.entries)
          StructuredFacetValue(value: e.key, label: e.key, count: e.value),
      ]),
    },
  );
}

// ---------------------------------------------------------------------------
// Runtime Wakeups & External Watches
// ---------------------------------------------------------------------------

String _normalizeWatchType(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '复查' || '一次性复查' || '延迟复查' || 'scheduled_wakeup' => 'wakeup',
    '实时推送' || '推送' || 'hook' => 'webhook',
    '定时轮询' || '轮询' || 'mcp' || 'poll' => 'mcp_poll',
    _ => v,
  };
}

String _watchTypeLabel(String raw) => switch (_normalizeWatchType(raw)) {
  'wakeup' => '一次性复查',
  'webhook' => '实时推送',
  'mcp_poll' => '定时轮询',
  final other => other,
};

String _normalizeWatchOwner(String raw) {
  final v = raw.trim().toLowerCase();
  return switch (v) {
    '计划' => 'plan',
    '工单' => 'ticket',
    '用户' => 'user',
    _ => v,
  };
}

String _watchOwnerDisplayLabel(String raw) =>
    switch (_normalizeWatchOwner(raw)) {
      'plan' => '计划',
      'ticket' => '工单',
      'user' => '用户',
      final other => other,
    };

final StructuredSearchSchema kWatchWakeupSearchSchema = StructuredSearchSchema(
  qualifiers: [
    const StructuredQualifierSpec(
      key: 'type',
      aliases: ['kind', 'mode'],
      label: '类型',
      description: '一次性复查 (wakeup) / 实时推送 (webhook) / 定时轮询 (mcp_poll)',
      displayValueFormatter: _watchTypeLabel,
    ),
    const StructuredQualifierSpec(
      key: 'owner',
      label: '归属',
      description: '计划 (plan) / 工单 (ticket) / 用户 (user)',
      displayValueFormatter: _watchOwnerDisplayLabel,
    ),
  ],
  quickFilters: const [
    StructuredQuickFilterSpec(
      id: 'type.wakeup',
      qualifierKey: 'type',
      value: 'wakeup',
      label: '复查',
    ),
    StructuredQuickFilterSpec(
      id: 'type.webhook',
      qualifierKey: 'type',
      value: 'webhook',
      label: '实时推送',
    ),
    StructuredQuickFilterSpec(
      id: 'type.mcp_poll',
      qualifierKey: 'type',
      value: 'mcp_poll',
      label: '定时轮询',
    ),
    StructuredQuickFilterSpec(
      id: 'owner.plan',
      qualifierKey: 'owner',
      value: 'plan',
      label: '计划',
    ),
    StructuredQuickFilterSpec(
      id: 'owner.ticket',
      qualifierKey: 'owner',
      value: 'ticket',
      label: '工单',
    ),
  ],
  normalizeValue: (key, raw) => switch (key) {
    'type' => _normalizeWatchType(raw),
    'owner' => _normalizeWatchOwner(raw),
    _ => raw.trim().toLowerCase(),
  },
);

StructuredSearchQuery parseWatchWakeupSearchQuery(String input) =>
    StructuredSearchQuery.parse(input, kWatchWakeupSearchSchema);

bool matchesWakeupSearchQuery(
  StructuredSearchQuery query,
  ScheduledWakeupView wakeup, {
  String? ownerTitle,
}) {
  if (!query.hasActiveFilters) return true;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'type' => _normalizeWatchType(v) == 'wakeup',
        'owner' =>
          wakeup.ownerKind.trim().toLowerCase() == _normalizeWatchOwner(v),
        _ => false,
      };
    },
    buildHaystack: () => [
      wakeup.wakeKey,
      wakeup.about,
      wakeup.ownerKind,
      _watchOwnerDisplayLabel(wakeup.ownerKind),
      wakeup.ownerId,
      ownerTitle ?? '',
      'wakeup 复查 一次性复查',
    ].join(' '),
  );
}

bool matchesWatchSearchQuery(
  StructuredSearchQuery query,
  ExternalWatchView watch, {
  String? ownerTitle,
}) {
  if (!query.hasActiveFilters) return true;
  return query.matches(
    matchQualifier: (key, val) {
      final v = val.trim().toLowerCase();
      if (v.isEmpty) return true;
      return switch (key) {
        'type' => watch.mode.trim().toLowerCase() == _normalizeWatchType(v),
        'owner' =>
          watch.ownerKind.trim().toLowerCase() == _normalizeWatchOwner(v),
        _ => false,
      };
    },
    buildHaystack: () => [
      watch.label,
      watch.integrationId,
      watch.mode,
      _watchTypeLabel(watch.mode),
      watch.triggerMode,
      watch.ownerKind,
      _watchOwnerDisplayLabel(watch.ownerKind),
      watch.ownerId,
      ownerTitle ?? '',
      watch.lastError ?? '',
    ].join(' '),
  );
}

StructuredSearchFacets buildWatchWakeupSearchFacets(
  List<ScheduledWakeupView> wakeups,
  List<ExternalWatchView> watches,
) {
  final typeCounts = <String, int>{};
  final ownerCounts = <String, int>{};

  if (wakeups.isNotEmpty) {
    typeCounts['wakeup'] = wakeups.length;
  }
  for (final wu in wakeups) {
    final o = wu.ownerKind.trim().toLowerCase();
    if (o.isNotEmpty) ownerCounts[o] = (ownerCounts[o] ?? 0) + 1;
  }
  for (final w in watches) {
    final m = w.mode.trim().toLowerCase();
    if (m.isNotEmpty) typeCounts[m] = (typeCounts[m] ?? 0) + 1;
    final o = w.ownerKind.trim().toLowerCase();
    if (o.isNotEmpty) ownerCounts[o] = (ownerCounts[o] ?? 0) + 1;
  }

  return StructuredSearchFacets(
    byKey: {
      'type': StructuredSearchFacets.sortFacets([
        for (final e in typeCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _watchTypeLabel(e.key),
            count: e.value,
          ),
      ]),
      'owner': StructuredSearchFacets.sortFacets([
        for (final e in ownerCounts.entries)
          StructuredFacetValue(
            value: e.key,
            label: _watchOwnerDisplayLabel(e.key),
            count: e.value,
          ),
      ]),
    },
  );
}
