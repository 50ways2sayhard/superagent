import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Persisted Auto-fix dispatch state for a single `(repoPath, prNumber)` pair.
class AutoFixDispatchRecord {
  /// Maps `threadId -> latestCommentWatermark` (`commentId:updatedAt|createdAt`).
  final Map<String, String> threadWatermarks;

  /// Total number of Auto-fix dispatches emitted for this PR.
  final int dispatchCount;

  /// UTC timestamp of the most recent Auto-fix dispatch for this PR.
  final DateTime? lastDispatchAt;

  const AutoFixDispatchRecord({
    this.threadWatermarks = const {},
    this.dispatchCount = 0,
    this.lastDispatchAt,
  });

  AutoFixDispatchRecord copyWith({
    Map<String, String>? threadWatermarks,
    int? dispatchCount,
    DateTime? lastDispatchAt,
  }) {
    return AutoFixDispatchRecord(
      threadWatermarks: threadWatermarks != null
          ? Map<String, String>.unmodifiable(threadWatermarks)
          : this.threadWatermarks,
      dispatchCount: dispatchCount ?? this.dispatchCount,
      lastDispatchAt: lastDispatchAt ?? this.lastDispatchAt,
    );
  }

  Map<String, dynamic> toJson() => {
    'threadWatermarks': threadWatermarks,
    'dispatchCount': dispatchCount,
    if (lastDispatchAt != null)
      'lastDispatchAtMs': lastDispatchAt!.toUtc().millisecondsSinceEpoch,
  };

  factory AutoFixDispatchRecord.fromJson(Map<String, dynamic> json) {
    final rawWatermarks = json['threadWatermarks'];
    final watermarks = <String, String>{};
    if (rawWatermarks is Map) {
      for (final entry in rawWatermarks.entries) {
        final k = entry.key?.toString().trim() ?? '';
        final v = entry.value?.toString().trim() ?? '';
        if (k.isNotEmpty && v.isNotEmpty) {
          watermarks[k] = v;
        }
      }
    }
    final count = (json['dispatchCount'] as num?)?.toInt() ?? 0;
    final ms = (json['lastDispatchAtMs'] as num?)?.toInt();
    return AutoFixDispatchRecord(
      threadWatermarks: Map<String, String>.unmodifiable(watermarks),
      dispatchCount: count < 0 ? 0 : count,
      lastDispatchAt: ms != null
          ? DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true)
          : null,
    );
  }
}

/// Persistence port for PR Auto-fix deduplication, dispatch counts, and
/// cooldown timestamps across tab reopens and app restarts.
abstract class AutoFixDispatchStore {
  Future<AutoFixDispatchRecord> load(String prKey);
  Future<void> save(String prKey, AutoFixDispatchRecord record);
}

/// In-memory [AutoFixDispatchStore] for isolated unit and widget tests.
class MemoryAutoFixDispatchStore implements AutoFixDispatchStore {
  final Map<String, AutoFixDispatchRecord> _records = {};

  @override
  Future<AutoFixDispatchRecord> load(String prKey) async {
    return _records[prKey] ?? const AutoFixDispatchRecord();
  }

  @override
  Future<void> save(String prKey, AutoFixDispatchRecord record) async {
    _records[prKey] = record;
  }
}

/// Persistent [SharedPreferences]-backed [AutoFixDispatchStore] with a
/// bounded LRU cap so reopening a Git Diff tab or restarting the app never
/// re-dispatches already-handled review threads or resets the per-PR cap.
class SharedPreferencesAutoFixDispatchStore implements AutoFixDispatchStore {
  static const String _storageKey =
      'superagent.git_diff.auto_fix_dispatches.v1';
  static const int _maxStoredPrKeys = 64;

  final Map<String, AutoFixDispatchRecord> _cache = {};
  bool _loadedFromPrefs = false;

  Future<void> _ensureLoaded() async {
    if (_loadedFromPrefs) return;
    _loadedFromPrefs = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw == null || raw.trim().isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return;
      for (final entry in decoded.entries) {
        final key = entry.key?.toString().trim() ?? '';
        final val = entry.value;
        if (key.isEmpty || val is! Map<String, dynamic>) continue;
        _cache[key] = AutoFixDispatchRecord.fromJson(val);
      }
    } catch (_) {
      // SharedPreferences may be unavailable in isolated test environments;
      // fall back safely to the in-memory cache.
    }
  }

  Future<void> _persist() async {
    try {
      while (_cache.length > _maxStoredPrKeys) {
        _cache.remove(_cache.keys.first);
      }
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode({
        for (final entry in _cache.entries) entry.key: entry.value.toJson(),
      });
      await prefs.setString(_storageKey, encoded);
    } catch (_) {
      // Ignore persistence failures in restricted/test environments.
    }
  }

  @override
  Future<AutoFixDispatchRecord> load(String prKey) async {
    await _ensureLoaded();
    return _cache[prKey] ?? const AutoFixDispatchRecord();
  }

  @override
  Future<void> save(String prKey, AutoFixDispatchRecord record) async {
    await _ensureLoaded();
    _cache.remove(prKey);
    _cache[prKey] = record;
    await _persist();
  }
}
