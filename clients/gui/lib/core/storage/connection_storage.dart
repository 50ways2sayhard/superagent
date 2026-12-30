import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../config/app_defaults.dart';
import '../models/hub_models.dart';
import 'connection_profile_storage.dart';
import 'local_hub_prefs_storage.dart';
import 'router_history_storage.dart';
import 'ui_preferences_storage.dart';

export '../models/connection_models.dart';
export 'connection_profile_storage.dart';
export 'local_hub_prefs_storage.dart';
export 'router_history_storage.dart';
export 'ui_preferences_storage.dart';

class ConnectionStorage
    implements
        ConnectionProfileStorage,
        LocalHubPrefsStorage,
        RouterHistoryStorage,
        UiPreferencesStorage {
  static const _hubUrlKey = 'superagent.hub_url';
  static const _tokenKey = 'superagent.user_token';
  static const _activeModeKey = 'superagent.active_mode';
  static const _profilesKey = 'superagent.hub_profiles';
  static const _localPrefsKey = 'superagent.local_hub_prefs';
  static const _routerHistoryKey = 'superagent.router_history';
  static const _routerHistoryPrefix = 'superagent.router_history.';
  static const _themeModeKey = 'superagent.ui.theme_mode';
  static const _leftSidebarOpenKey = 'superagent.ui.left_sidebar_open';
  static const _leftSidebarOpenUserPrefix =
      'superagent.ui.left_sidebar_open.u.';
  static const _lastUserIdKey = 'superagent.ui.last_user_id';
  static const _leftSidebarWidthKey = 'superagent.ui.left_sidebar_width';
  static const _rightInspectorWidthKey = 'superagent.ui.right_inspector_width';
  static const _rightInspectorOpenKey = 'superagent_right_inspector_open_v1';
  static const _minimapEnabledKey = 'superagent.ui.conversation_minimap';
  static const _boardViewModeKey = 'superagent.ui.board_view_mode';
  static const _boardShowTokensKey = 'superagent.ui.board_show_tokens';
  static const _mainSessionQuietModeKey =
      'superagent.ui.main_session_quiet_mode';
  static const _monoFontFamilyKey = 'superagent.ui.mono_font_family';
  static const _monoFontSizeKey = 'superagent.ui.mono_font_size';
  static const _osNotificationsEnabledKey =
      'superagent.ui.os_notifications_enabled';
  static const _dockBadgeEnabledKey = 'superagent.ui.dock_badge_enabled';
  static const _routerHistoryLimit = AppDefaults.defaultRouterHistoryLimit;
  static const defaultHubUrl = AppDefaults.defaultHubUrl;

  final SharedPreferences _prefs;

  const ConnectionStorage(this._prefs);

  String _routerHistoryKeyFor(String hubUrl) =>
      '$_routerHistoryPrefix${Uri.encodeComponent(hubUrl.trim())}';

  @override
  ConnectionConfig load() {
    return ConnectionConfig(
      hubUrl: _prefs.getString(_hubUrlKey) ?? defaultHubUrl,
      token: _prefs.getString(_tokenKey) ?? '',
    );
  }

  @override
  Future<void> save(ConnectionConfig config) async {
    await _prefs.setString(_hubUrlKey, config.hubUrl.trim());
    await _prefs.setString(_tokenKey, config.token.trim());
  }

  @override
  Future<void> clearToken() async {
    await _prefs.remove(_tokenKey);
  }

  @override
  HubConnectionMode? loadActiveMode() {
    final raw = _prefs.getString(_activeModeKey);
    if (raw == HubConnectionMode.local.name) return HubConnectionMode.local;
    if (raw == HubConnectionMode.remote.name) return HubConnectionMode.remote;
    return null;
  }

  @override
  Future<void> saveActiveMode(HubConnectionMode mode) =>
      _prefs.setString(_activeModeKey, mode.name);

  @override
  List<HubProfile> loadProfiles() {
    final raw = _prefs.getString(_profilesKey);
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      final profiles = [
        for (final item in decoded.whereType<Map<String, dynamic>>())
          HubProfile.fromJson(item),
      ].where((p) => p.id.isNotEmpty && p.hubUrl.isNotEmpty).toList();
      profiles.sort(
        (a, b) => b.lastConnectedAtMs.compareTo(a.lastConnectedAtMs),
      );
      return profiles;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<HubProfile>> upsertProfile(HubProfile profile) async {
    final list = loadProfiles().where((p) => p.id != profile.id).toList();
    list.add(profile);
    list.sort((a, b) => b.lastConnectedAtMs.compareTo(a.lastConnectedAtMs));
    await _prefs.setString(
      _profilesKey,
      jsonEncode([for (final p in list) p.toJson()]),
    );
    return list;
  }

  @override
  Future<List<HubProfile>> deleteProfile(String id) async {
    final list = loadProfiles().where((p) => p.id != id).toList();
    await _prefs.setString(
      _profilesKey,
      jsonEncode([for (final p in list) p.toJson()]),
    );
    return list;
  }

  @override
  LocalHubPreferences loadLocalHubPreferences() {
    final raw = _prefs.getString(_localPrefsKey);
    if (raw == null || raw.trim().isEmpty) return const LocalHubPreferences();
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return LocalHubPreferences.fromJson(decoded);
    } catch (_) {
      return const LocalHubPreferences();
    }
  }

  @override
  Future<void> saveLocalHubPreferences(LocalHubPreferences prefs) =>
      _prefs.setString(_localPrefsKey, jsonEncode(prefs.toJson()));

  @override
  String? loadThemePreference() => _prefs.getString(_themeModeKey);

  @override
  Future<void> saveThemePreference(String mode) =>
      _prefs.setString(_themeModeKey, mode);

  String _leftSidebarOpenKeyFor(String userId) =>
      '$_leftSidebarOpenUserPrefix${Uri.encodeComponent(userId.trim())}';

  @override
  bool? loadLeftSidebarOpen({String? userId}) {
    final trimmed = userId?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      return _prefs.getBool(_leftSidebarOpenKeyFor(trimmed));
    }
    final lastUser = loadLastUserId();
    if (lastUser != null) {
      final scoped = _prefs.getBool(_leftSidebarOpenKeyFor(lastUser));
      if (scoped != null) return scoped;
    }
    return _prefs.getBool(_leftSidebarOpenKey);
  }

  @override
  Future<void> saveLeftSidebarOpen(bool open, {String? userId}) {
    final trimmed = userId?.trim();
    if (trimmed != null && trimmed.isNotEmpty) {
      return _prefs.setBool(_leftSidebarOpenKeyFor(trimmed), open);
    }
    return _prefs.setBool(_leftSidebarOpenKey, open);
  }

  @override
  String? loadLastUserId() {
    final raw = _prefs.getString(_lastUserIdKey)?.trim();
    return raw == null || raw.isEmpty ? null : raw;
  }

  @override
  Future<void> saveLastUserId(String? userId) {
    final trimmed = userId?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return _prefs.remove(_lastUserIdKey);
    }
    return _prefs.setString(_lastUserIdKey, trimmed);
  }

  @override
  double? loadLeftSidebarWidth() => _prefs.getDouble(_leftSidebarWidthKey);

  @override
  Future<void> saveLeftSidebarWidth(double width) =>
      _prefs.setDouble(_leftSidebarWidthKey, width);

  @override
  bool? loadRightInspectorOpen() => _prefs.getBool(_rightInspectorOpenKey);

  @override
  Future<void> saveRightInspectorOpen(bool open) =>
      _prefs.setBool(_rightInspectorOpenKey, open);

  @override
  double? loadRightInspectorWidth() =>
      _prefs.getDouble(_rightInspectorWidthKey);

  @override
  Future<void> saveRightInspectorWidth(double width) =>
      _prefs.setDouble(_rightInspectorWidthKey, width);

  @override
  bool? loadConversationMinimapEnabled() => _prefs.getBool(_minimapEnabledKey);

  @override
  Future<void> saveConversationMinimapEnabled(bool enabled) =>
      _prefs.setBool(_minimapEnabledKey, enabled);

  @override
  String? loadBoardViewMode() => _prefs.getString(_boardViewModeKey);

  @override
  Future<void> saveBoardViewMode(String mode) =>
      _prefs.setString(_boardViewModeKey, mode);

  @override
  bool? loadBoardShowTokens() => _prefs.getBool(_boardShowTokensKey);

  @override
  Future<void> saveBoardShowTokens(bool show) =>
      _prefs.setBool(_boardShowTokensKey, show);

  @override
  bool? loadMainSessionQuietMode() => _prefs.getBool(_mainSessionQuietModeKey);

  @override
  Future<void> saveMainSessionQuietMode(bool enabled) =>
      _prefs.setBool(_mainSessionQuietModeKey, enabled);

  @override
  String? loadMonoFontFamily() {
    final raw = _prefs.getString(_monoFontFamilyKey)?.trim();
    return raw == null || raw.isEmpty ? null : raw;
  }

  @override
  Future<void> saveMonoFontFamily(String? family) {
    final trimmed = family?.trim();
    if (trimmed == null || trimmed.isEmpty) {
      return _prefs.remove(_monoFontFamilyKey);
    }
    return _prefs.setString(_monoFontFamilyKey, trimmed);
  }

  @override
  double? loadMonoFontSize() => _prefs.getDouble(_monoFontSizeKey);

  @override
  Future<void> saveMonoFontSize(double size) =>
      _prefs.setDouble(_monoFontSizeKey, size);

  @override
  bool? loadOsNotificationsEnabled() =>
      _prefs.getBool(_osNotificationsEnabledKey);

  @override
  Future<void> saveOsNotificationsEnabled(bool enabled) =>
      _prefs.setBool(_osNotificationsEnabledKey, enabled);

  @override
  bool? loadDockBadgeEnabled() => _prefs.getBool(_dockBadgeEnabledKey);

  @override
  Future<void> saveDockBadgeEnabled(bool enabled) =>
      _prefs.setBool(_dockBadgeEnabledKey, enabled);

  @override
  List<RouterChatEntry> loadRouterHistory(String hubUrl) {
    final normalizedUrl = hubUrl.trim();
    if (normalizedUrl.isEmpty) return const [];
    final scopedRaw = _prefs.getString(_routerHistoryKeyFor(normalizedUrl));
    final raw = scopedRaw ?? _prefs.getString(_routerHistoryKey);
    if (raw == null) return const [];
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      if (decoded['hubUrl'] != normalizedUrl) return const [];
      final list = decoded['entries'] as List<dynamic>? ?? const [];
      return [
        for (final e in list.whereType<Map<String, dynamic>>())
          RouterChatEntry.fromJson(e),
      ];
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> saveRouterHistory(String hubUrl, List<RouterChatEntry> entries) {
    final normalizedUrl = hubUrl.trim();
    final tail = entries.length > _routerHistoryLimit
        ? entries.sublist(entries.length - _routerHistoryLimit)
        : entries;
    return _prefs.setString(
      _routerHistoryKeyFor(normalizedUrl),
      jsonEncode({
        'hubUrl': normalizedUrl,
        'entries': [for (final e in tail) e.toJson()],
      }),
    );
  }
}
