import 'package:equatable/equatable.dart';

/// Allowed loopback hostnames for embedded Preview navigation.
bool isLoopbackPreviewUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return false;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  return host == 'localhost' ||
      host == '127.0.0.1' ||
      host == '::1' ||
      host == '[::1]';
}

enum DevServerStatus {
  stopped('stopped'),
  starting('starting'),
  running('running'),
  unhealthy('unhealthy'),
  error('error');

  final String wire;
  const DevServerStatus(this.wire);

  static DevServerStatus fromWire(String? value) {
    return switch (value?.trim().toLowerCase()) {
      'starting' => DevServerStatus.starting,
      'running' => DevServerStatus.running,
      'unhealthy' => DevServerStatus.unhealthy,
      'error' => DevServerStatus.error,
      _ => DevServerStatus.stopped,
    };
  }

  String get displayLabel => switch (this) {
    DevServerStatus.running => 'Running',
    DevServerStatus.starting => 'Starting',
    DevServerStatus.unhealthy => 'Unhealthy',
    DevServerStatus.error => 'Error',
    DevServerStatus.stopped => 'Stopped',
  };

  bool get isActive =>
      this == DevServerStatus.running || this == DevServerStatus.starting;
}

class DevServerView extends Equatable {
  final String name;
  final String command;
  final String cwd;
  final int port;
  final String url;
  final String? framework;
  final DevServerStatus status;
  final int? pid;
  final int? startedAt;
  final int? lastHealthAt;
  final String? lastError;
  final int? exitCode;

  const DevServerView({
    required this.name,
    required this.command,
    required this.cwd,
    required this.port,
    required this.url,
    this.framework,
    this.status = DevServerStatus.stopped,
    this.pid,
    this.startedAt,
    this.lastHealthAt,
    this.lastError,
    this.exitCode,
  });

  factory DevServerView.fromJson(Map<String, dynamic> json) {
    return DevServerView(
      name: (json['name'] as String?) ?? '',
      command: (json['command'] as String?) ?? '',
      cwd: (json['cwd'] as String?) ?? '',
      port: (json['port'] as num?)?.toInt() ?? 0,
      url: (json['url'] as String?) ?? '',
      framework: (json['framework'] as String?)?.trim(),
      status: DevServerStatus.fromWire(json['status'] as String?),
      pid: (json['pid'] as num?)?.toInt(),
      startedAt: (json['startedAt'] as num?)?.toInt(),
      lastHealthAt: (json['lastHealthAt'] as num?)?.toInt(),
      lastError: json['lastError'] as String?,
      exitCode: (json['exitCode'] as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toLaunchEntryJson() => {
    'name': name,
    'command': command,
    if (cwd.isNotEmpty) 'cwd': cwd,
    'port': port,
    if (url.isNotEmpty) 'url': url,
    if (framework != null && framework!.isNotEmpty) 'framework': framework,
  };

  @override
  List<Object?> get props => [
    name,
    command,
    cwd,
    port,
    url,
    framework,
    status,
    pid,
    startedAt,
    lastHealthAt,
    lastError,
    exitCode,
  ];
}

class DevServerLogEntry extends Equatable {
  final int seq;
  final int at;
  final String stream;
  final String text;

  const DevServerLogEntry({
    required this.seq,
    required this.at,
    required this.stream,
    required this.text,
  });

  factory DevServerLogEntry.fromJson(Map<String, dynamic> json) {
    return DevServerLogEntry(
      seq: (json['seq'] as num?)?.toInt() ?? 0,
      at: (json['at'] as num?)?.toInt() ?? 0,
      stream: (json['stream'] as String?) ?? 'stdout',
      text: (json['text'] as String?) ?? '',
    );
  }

  @override
  List<Object?> get props => [seq, at, stream, text];
}

class DetectedDevServer extends Equatable {
  final String name;
  final String command;
  final String? cwd;
  final int port;
  final String? url;
  final String? framework;
  final String source;
  final String reason;

  const DetectedDevServer({
    required this.name,
    required this.command,
    this.cwd,
    required this.port,
    this.url,
    this.framework,
    this.source = '',
    this.reason = '',
  });

  factory DetectedDevServer.fromJson(Map<String, dynamic> json) {
    return DetectedDevServer(
      name: (json['name'] as String?) ?? '',
      command: (json['command'] as String?) ?? '',
      cwd: json['cwd'] as String?,
      port: (json['port'] as num?)?.toInt() ?? 3000,
      url: json['url'] as String?,
      framework: json['framework'] as String?,
      source: (json['source'] as String?) ?? '',
      reason: (json['reason'] as String?) ?? '',
    );
  }

  Map<String, dynamic> toLaunchEntryJson() => {
    'name': name,
    'command': command,
    if (cwd != null && cwd!.isNotEmpty) 'cwd': cwd,
    'port': port,
    if (url != null && url!.isNotEmpty) 'url': url,
    if (framework != null && framework!.isNotEmpty) 'framework': framework,
  };

  @override
  List<Object?> get props => [
    name,
    command,
    cwd,
    port,
    url,
    framework,
    source,
    reason,
  ];
}

class PreviewDetectResult extends Equatable {
  final String rootPath;
  final String configPath;
  final bool hasLaunchJson;
  final List<DetectedDevServer> candidates;
  final Map<String, dynamic> proposedConfig;

  const PreviewDetectResult({
    required this.rootPath,
    required this.configPath,
    required this.hasLaunchJson,
    this.candidates = const [],
    this.proposedConfig = const {'version': 1, 'servers': []},
  });

  factory PreviewDetectResult.fromJson(Map<String, dynamic> json) {
    final rawCandidates = json['candidates'] as List<dynamic>? ?? const [];
    final rawProposed = json['proposedConfig'];
    return PreviewDetectResult(
      rootPath: (json['rootPath'] as String?) ?? '',
      configPath: (json['configPath'] as String?) ?? '',
      hasLaunchJson: json['hasLaunchJson'] == true,
      candidates: rawCandidates
          .whereType<Map<String, dynamic>>()
          .map(DetectedDevServer.fromJson)
          .toList(),
      proposedConfig: rawProposed is Map<String, dynamic>
          ? rawProposed
          : const {'version': 1, 'servers': []},
    );
  }

  @override
  List<Object?> get props => [
    rootPath,
    configPath,
    hasLaunchJson,
    candidates,
    proposedConfig,
  ];
}

class PreviewVerificationStatus extends Equatable {
  final bool verified;
  final String url;
  final String? title;
  final int? statusCode;
  final int consoleErrors;
  final int consoleWarnings;
  final int verifiedAt;
  final String engine;
  final String summary;

  const PreviewVerificationStatus({
    required this.verified,
    required this.url,
    this.title,
    this.statusCode,
    this.consoleErrors = 0,
    this.consoleWarnings = 0,
    this.verifiedAt = 0,
    this.engine = 'cdp',
    this.summary = '',
  });

  factory PreviewVerificationStatus.fromJson(Map<String, dynamic> json) {
    return PreviewVerificationStatus(
      verified: json['verified'] == true,
      url: (json['url'] as String?) ?? '',
      title: json['title'] as String?,
      statusCode: (json['statusCode'] as num?)?.toInt(),
      consoleErrors: (json['consoleErrors'] as num?)?.toInt() ?? 0,
      consoleWarnings: (json['consoleWarnings'] as num?)?.toInt() ?? 0,
      verifiedAt: (json['verifiedAt'] as num?)?.toInt() ?? 0,
      engine: (json['engine'] as String?) ?? 'cdp',
      summary: (json['summary'] as String?) ?? '',
    );
  }

  @override
  List<Object?> get props => [
    verified,
    url,
    title,
    statusCode,
    consoleErrors,
    consoleWarnings,
    verifiedAt,
    engine,
    summary,
  ];
}

class PreviewWorkspaceSnapshot extends Equatable {
  final String rootPath;
  final String configPath;
  final bool hasLaunchJson;
  final List<DevServerView> servers;
  final bool autoVerify;
  final PreviewVerificationStatus? lastVerification;
  final String? configError;

  const PreviewWorkspaceSnapshot({
    required this.rootPath,
    required this.configPath,
    required this.hasLaunchJson,
    this.servers = const [],
    this.autoVerify = true,
    this.lastVerification,
    this.configError,
  });

  factory PreviewWorkspaceSnapshot.fromJson(Map<String, dynamic> json) {
    final rawServers = json['servers'] as List<dynamic>? ?? const [];
    final rawVerify = json['lastVerification'];
    return PreviewWorkspaceSnapshot(
      rootPath: (json['rootPath'] as String?) ?? '',
      configPath: (json['configPath'] as String?) ?? '',
      hasLaunchJson: json['hasLaunchJson'] == true,
      servers: rawServers
          .whereType<Map<String, dynamic>>()
          .map(DevServerView.fromJson)
          .toList(),
      autoVerify: json['autoVerify'] != false,
      lastVerification: rawVerify is Map<String, dynamic>
          ? PreviewVerificationStatus.fromJson(rawVerify)
          : null,
      configError: json['configError'] as String?,
    );
  }

  int get runningCount =>
      servers.where((s) => s.status == DevServerStatus.running).length;

  @override
  List<Object?> get props => [
    rootPath,
    configPath,
    hasLaunchJson,
    servers,
    autoVerify,
    lastVerification,
    configError,
  ];
}
