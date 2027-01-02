import '../../../../core/models/hub_models.dart';

/// Unified view model pairing an installed plugin package with its single
/// configuration entry (or representing an orphan config without a manifest).
class PluginListEntry {
  final String id;
  final InstalledPluginView? manifest;
  final IntegrationView? config;

  const PluginListEntry({required this.id, this.manifest, this.config});

  String get displayName {
    final mName = manifest?.name.trim();
    if (mName != null && mName.isNotEmpty) return mName;
    final cName = config?.name.trim();
    if (cName != null && cName.isNotEmpty) return cName;
    return id;
  }

  String? get description {
    final raw = manifest?.description?.trim();
    return raw == null || raw.isEmpty ? null : raw;
  }

  String? get version {
    final mv = manifest?.version?.trim();
    if (mv != null && mv.isNotEmpty) return mv;
    final cv = config?.status.pluginMeta?.version?.trim();
    return cv == null || cv.isEmpty ? null : cv;
  }

  bool get isEnabled => config?.enabled == true;

  bool get isLink => manifest?.installMode == 'link';

  String get sourceHint =>
      manifest?.sourceName ?? config?.pluginSourceName ?? id;

  PluginDisplayMetaView? get displayMeta =>
      config?.effectiveDisplay ?? manifest?.display;

  bool get supportsAuth {
    if (manifest?.authMode != null && manifest!.authMode != 'none') return true;
    if (manifest?.capabilities['auth'] == true) return true;
    final modes = config?.status.pluginMeta?.authModes ?? const [];
    if (modes.isNotEmpty) return true;
    return config?.status.vault?.configured == true;
  }

  bool get supportsNotices {
    if (manifest?.capabilities['notices'] == true) return true;
    return config?.status.pluginMeta?.supportsNotices == true;
  }

  bool get supportsChannel {
    if (manifest?.capabilities['channel'] == true) return true;
    return config?.status.pluginMeta?.supportsChannel == true;
  }

  String? get configId => config?.id;
}

bool _matchesPluginDir(String value, String rawDir) {
  if (rawDir.isEmpty || value.isEmpty) return false;
  if (value == rawDir) return true;
  if (rawDir.endsWith('/') || rawDir.endsWith('\\')) {
    return value.startsWith(rawDir);
  }
  return value.startsWith('$rawDir/') || value.startsWith('$rawDir\\');
}

bool _matchesPlugin(IntegrationView item, InstalledPluginView p) {
  if (item.id == p.id) return true;
  final idLower = p.id.trim().toLowerCase();
  final metaName = item.status.pluginMeta?.name.trim().toLowerCase();
  if (idLower.isNotEmpty && metaName != null && metaName == idLower) {
    return true;
  }
  if (p.dir.isEmpty) return false;
  final rawCmd = item.settings['command'];
  final cmd = rawCmd is String ? rawCmd : '';
  if (_matchesPluginDir(cmd, p.dir)) return true;
  final rawArgs = item.settings['args'];
  final args = rawArgs is List<dynamic>
      ? rawArgs.map((e) => e.toString()).toList()
      : const <String>[];
  return args.any((a) => _matchesPluginDir(a, p.dir));
}

/// Returns display labels for active (enabled) plugin integrations referencing [plugin].
List<String> findActiveIntegrationsForPlugin(
  List<IntegrationView> integrations,
  InstalledPluginView plugin,
) {
  final active = <String>[];
  for (final item in integrations) {
    if (!item.isPlugin || !item.enabled) continue;
    if (!_matchesPlugin(item, plugin)) continue;
    final name = item.name.trim();
    active.add(
      name.isNotEmpty && name != item.id ? '$name (${item.id})' : item.id,
    );
  }
  return active;
}

/// Pairs each installed plugin manifest with at most one `kind: 'plugin'` config
/// entry and appends any unmatched legacy/custom plugin configs so nothing is hidden.
List<PluginListEntry> buildUnifiedPluginEntries(
  List<InstalledPluginView> installed,
  List<IntegrationView> integrations,
) {
  final pluginConfigs = integrations.where((i) => i.isPlugin).toList();
  final matchedConfigIds = <String>{};
  final entries = <PluginListEntry>[];

  for (final p in installed) {
    IntegrationView? match;
    for (final cfg in pluginConfigs) {
      if (matchedConfigIds.contains(cfg.id)) continue;
      if (_matchesPlugin(cfg, p)) {
        match = cfg;
        matchedConfigIds.add(cfg.id);
        break;
      }
    }
    entries.add(PluginListEntry(id: p.id, manifest: p, config: match));
  }

  for (final cfg in pluginConfigs) {
    if (matchedConfigIds.contains(cfg.id)) continue;
    entries.add(PluginListEntry(id: cfg.id, config: cfg));
  }

  return entries;
}

bool hasMissingRequiredSchemaFields(InstalledPluginView plugin) {
  final defaults = <String, Object?>{
    for (final field in plugin.configSchema)
      if (field.defaultValue != null) field.key: field.defaultValue,
  };
  for (final field in plugin.configSchema) {
    if (!field.isVisibleFor(defaults)) continue;
    if (field.isRequiredFor(defaults) && field.defaultValue == null) {
      return true;
    }
  }
  return false;
}

IntegrationView buildDefaultPluginConfig(
  InstalledPluginView plugin, {
  bool enabled = true,
}) {
  final defaultConfig = <String, dynamic>{};
  for (final field in plugin.configSchema) {
    if (field.type == 'secret') continue;
    if (field.defaultValue != null) {
      defaultConfig[field.key] = field.defaultValue;
    }
  }
  final settings = <String, dynamic>{
    'command': plugin.command,
    if (plugin.args.isNotEmpty) 'args': plugin.args,
    if (plugin.env.isNotEmpty) 'env': plugin.env,
    if (defaultConfig.isNotEmpty) 'config': defaultConfig,
    if (plugin.display != null)
      'display': {
        if (plugin.display!.label != null) 'label': plugin.display!.label,
        if (plugin.display!.avatar != null) 'avatar': plugin.display!.avatar,
        if (plugin.display!.accentColor != null)
          'accentColor': plugin.display!.accentColor,
      },
  };
  return IntegrationView(
    id: plugin.id,
    kind: 'plugin',
    name: plugin.name,
    enabled: enabled,
    settings: settings,
  );
}
