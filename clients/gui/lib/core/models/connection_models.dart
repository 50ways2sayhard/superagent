import 'package:equatable/equatable.dart';

enum HubConnectionMode { local, remote }

/// Explicit lifecycle state for the Hub WebSocket RPC/push channel.
enum WebSocketConnectionState { disconnected, connecting, connected, degraded }

class ConnectionConfig extends Equatable {
  final String hubUrl;
  final String token;

  const ConnectionConfig({required this.hubUrl, required this.token});

  bool get isConfigured => hubUrl.trim().isNotEmpty && token.trim().isNotEmpty;

  @override
  List<Object?> get props => [hubUrl, token];
}

class HubProfile extends Equatable {
  static const localDefaultId = 'local-default';

  final String id;
  final String name;
  final HubConnectionMode mode;
  final String hubUrl;
  final String token;
  final String? dataDir;
  final int lastConnectedAtMs;

  const HubProfile({
    required this.id,
    required this.name,
    required this.mode,
    required this.hubUrl,
    required this.token,
    this.dataDir,
    this.lastConnectedAtMs = 0,
  });

  HubProfile copyWith({
    String? id,
    String? name,
    HubConnectionMode? mode,
    String? hubUrl,
    String? token,
    String? dataDir,
    int? lastConnectedAtMs,
  }) {
    return HubProfile(
      id: id ?? this.id,
      name: name ?? this.name,
      mode: mode ?? this.mode,
      hubUrl: hubUrl ?? this.hubUrl,
      token: token ?? this.token,
      dataDir: dataDir ?? this.dataDir,
      lastConnectedAtMs: lastConnectedAtMs ?? this.lastConnectedAtMs,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'mode': mode.name,
    'hubUrl': hubUrl,
    'token': token,
    if (dataDir != null && dataDir!.isNotEmpty) 'dataDir': dataDir,
    'lastConnectedAtMs': lastConnectedAtMs,
  };

  factory HubProfile.fromJson(Map<String, dynamic> json) {
    final rawMode = json['mode'] as String?;
    final mode = rawMode == HubConnectionMode.local.name
        ? HubConnectionMode.local
        : HubConnectionMode.remote;
    return HubProfile(
      id: (json['id'] as String?)?.trim() ?? '',
      name: (json['name'] as String?)?.trim() ?? '',
      mode: mode,
      hubUrl: (json['hubUrl'] as String?)?.trim() ?? '',
      token: (json['token'] as String?)?.trim() ?? '',
      dataDir: (json['dataDir'] as String?)?.trim(),
      lastConnectedAtMs: (json['lastConnectedAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [
    id,
    name,
    mode,
    hubUrl,
    token,
    dataDir,
    lastConnectedAtMs,
  ];
}

class LocalHubPreferences extends Equatable {
  final bool autoStartOnLaunch;
  final bool stopManagedHubOnQuit;
  final String customExecutablePath;
  final String dataDir;

  const LocalHubPreferences({
    this.autoStartOnLaunch = true,
    this.stopManagedHubOnQuit = false,
    this.customExecutablePath = '',
    this.dataDir = '',
  });

  LocalHubPreferences copyWith({
    bool? autoStartOnLaunch,
    bool? stopManagedHubOnQuit,
    String? customExecutablePath,
    String? dataDir,
  }) {
    return LocalHubPreferences(
      autoStartOnLaunch: autoStartOnLaunch ?? this.autoStartOnLaunch,
      stopManagedHubOnQuit: stopManagedHubOnQuit ?? this.stopManagedHubOnQuit,
      customExecutablePath: customExecutablePath ?? this.customExecutablePath,
      dataDir: dataDir ?? this.dataDir,
    );
  }

  Map<String, dynamic> toJson() => {
    'autoStartOnLaunch': autoStartOnLaunch,
    'stopManagedHubOnQuit': stopManagedHubOnQuit,
    'customExecutablePath': customExecutablePath,
    'dataDir': dataDir,
  };

  factory LocalHubPreferences.fromJson(Map<String, dynamic> json) {
    return LocalHubPreferences(
      autoStartOnLaunch: (json['autoStartOnLaunch'] as bool?) ?? true,
      stopManagedHubOnQuit: (json['stopManagedHubOnQuit'] as bool?) ?? false,
      customExecutablePath:
          (json['customExecutablePath'] as String?)?.trim() ?? '',
      dataDir: (json['dataDir'] as String?)?.trim() ?? '',
    );
  }

  @override
  List<Object?> get props => [
    autoStartOnLaunch,
    stopManagedHubOnQuit,
    customExecutablePath,
    dataDir,
  ];
}
