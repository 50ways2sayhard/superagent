import 'package:equatable/equatable.dart';

/// Which code the Hub process loaded, as reported by the unauthenticated
/// `/api/v1/health` probe (`src/hub/clients/http.ts`).
class HubBuildInfo extends Equatable {
  /// Full commit SHA of the checkout the Hub loaded, or null when it could not
  /// be determined (no checkout, or a Hub older than this field).
  final String? commit;

  /// Whether tracked files in that checkout had uncommitted changes at startup.
  final bool dirty;

  /// Epoch ms when the Hub process started.
  final int? startedAt;

  /// Whether `main_session` is `'active'` or `'degraded'` (null on older Hubs).
  final String? mainSessionStatus;

  /// Structured reasons when `main_session` is degraded.
  final List<String> degradedReasons;

  const HubBuildInfo({
    this.commit,
    this.dirty = false,
    this.startedAt,
    this.mainSessionStatus,
    this.degradedReasons = const [],
  });

  bool get isMainSessionDegraded =>
      mainSessionStatus == 'degraded' || degradedReasons.isNotEmpty;

  factory HubBuildInfo.fromJson(Map<String, dynamic> json) {
    final rawReasons = json['degradedReasons'];
    final reasons = rawReasons is List
        ? rawReasons.whereType<String>().toList()
        : const <String>[];
    return HubBuildInfo(
      commit: json['commit'] as String?,
      dirty: json['dirty'] as bool? ?? false,
      startedAt: (json['startedAt'] as num?)?.toInt(),
      mainSessionStatus: json['mainSessionStatus'] as String?,
      degradedReasons: reasons,
    );
  }

  @override
  List<Object?> get props => [
    commit,
    dirty,
    startedAt,
    mainSessionStatus,
    degradedReasons,
  ];
}
