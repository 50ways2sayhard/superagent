import 'package:equatable/equatable.dart';

class HubUser extends Equatable {
  final String login;
  final bool admin;
  final String scope;

  const HubUser({
    required this.login,
    required this.admin,
    this.scope = 'full',
  });

  factory HubUser.fromJson(Map<String, dynamic> json) {
    return HubUser(
      login: json['login'] as String? ?? 'unknown',
      admin: json['admin'] as bool? ?? false,
      scope: json['scope'] as String? ?? 'full',
    );
  }

  @override
  List<Object?> get props => [login, admin, scope];
}

class HubStatusItem extends Equatable {
  final int? id;
  final String kind;
  final String? title;
  final String? by;
  final String? reason;
  final String? ticketId;
  final String? nodeId;
  final String? profileId;
  final String? error;

  const HubStatusItem({
    this.id,
    required this.kind,
    this.title,
    this.by,
    this.reason,
    this.ticketId,
    this.nodeId,
    this.profileId,
    this.error,
  });

  // Matches the Hub status contract (src/hub/inspect/status.ts): gave-up effects and
  // outbox messages are retried/dismissed via the health API with kind 'effect'|'outbox'.
  String? get healthActionKind => switch (kind) {
    'effect_gave_up' => 'effect',
    'outbox_gave_up' => 'outbox',
    _ => null,
  };

  bool get canRetryOrDismiss => id != null && healthActionKind != null;

  factory HubStatusItem.fromJson(Map<String, dynamic> json) {
    return HubStatusItem(
      id: (json['id'] as num?)?.toInt(),
      kind: json['kind'] as String? ?? 'unknown',
      title: json['title'] as String?,
      by: json['by'] as String?,
      reason: json['reason'] as String?,
      ticketId: json['ticketId'] as String?,
      nodeId: json['nodeId'] as String?,
      profileId: json['profileId'] as String?,
      error: json['error'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    id,
    kind,
    title,
    by,
    reason,
    ticketId,
    nodeId,
    profileId,
    error,
  ];
}

class HubStatus extends Equatable {
  final int code;
  final List<HubStatusItem> items;

  const HubStatus({required this.code, required this.items});

  bool get isPaused => items.any((i) => i.kind == 'hub_paused');
  HubStatusItem? get pauseItem {
    for (final item in items) {
      if (item.kind == 'hub_paused') return item;
    }
    return null;
  }

  factory HubStatus.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>? ?? const [];
    return HubStatus(
      code: (json['code'] as num?)?.toInt() ?? 0,
      items: rawItems
          .whereType<Map<String, dynamic>>()
          .map(HubStatusItem.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [code, items];
}
