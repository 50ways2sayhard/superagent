import 'package:equatable/equatable.dart';

/// Explicit mount mode determining whether the embedded Preview viewport
/// mounts a live WebView/iframe or renders the fallback canvas.
enum PreviewMountMode { managedServer, manualLoopback, fallback }

/// Returns true only for http/https URLs pointing at loopback hosts
/// (`localhost`, `127.0.0.1`, `::1`).
bool isLoopbackPreviewUrl(String? raw) {
  if (raw == null) return false;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return false;
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return false;
  if (uri.scheme != 'http' && uri.scheme != 'https') return false;
  final host = uri.host.toLowerCase();
  return host == 'localhost' || host == '127.0.0.1' || host == '::1';
}

class LaunchServerConfigView extends Equatable {
  final String name;
  final String? framework;
  final String command;
  final String cwd;
  final int port;
  final String url;
  final Map<String, String>? env;
  final String? readyPath;
  final int? readyTimeoutMs;
  final bool? autoVerify;

  const LaunchServerConfigView({
    required this.name,
    this.framework,
    required this.command,
    required this.cwd,
    required this.port,
    required this.url,
    this.env,
    this.readyPath,
    this.readyTimeoutMs,
    this.autoVerify,
  });

  factory LaunchServerConfigView.fromJson(Map<String, dynamic> json) {
    final rawEnv = json['env'];
    Map<String, String>? envMap;
    if (rawEnv is Map) {
      envMap = {
        for (final e in rawEnv.entries)
          if (e.key is String && e.value is String)
            e.key as String: e.value as String,
      };
    }
    return LaunchServerConfigView(
      name: (json['name'] as String? ?? '').trim(),
      framework: (json['framework'] as String?)?.trim(),
      command: (json['command'] as String? ?? '').trim(),
      cwd: (json['cwd'] as String? ?? '.').trim(),
      port: (json['port'] as num?)?.toInt() ?? 3000,
      url: (json['url'] as String? ?? '').trim(),
      env: envMap,
      readyPath: (json['readyPath'] as String?)?.trim(),
      readyTimeoutMs: (json['readyTimeoutMs'] as num?)?.toInt(),
      autoVerify: json['autoVerify'] as bool?,
    );
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    if (framework != null && framework!.isNotEmpty) 'framework': framework,
    'command': command,
    'cwd': cwd,
    'port': port,
    'url': url,
    if (env != null && env!.isNotEmpty) 'env': env,
    if (readyPath != null && readyPath!.isNotEmpty) 'readyPath': readyPath,
    'readyTimeoutMs': ?readyTimeoutMs,
    'autoVerify': ?autoVerify,
  };

  @override
  List<Object?> get props => [
    name,
    framework,
    command,
    cwd,
    port,
    url,
    env,
    readyPath,
    readyTimeoutMs,
    autoVerify,
  ];
}

class LaunchConfigView extends Equatable {
  final int version;
  final bool autoVerify;
  final List<LaunchServerConfigView> servers;

  const LaunchConfigView({
    this.version = 1,
    this.autoVerify = true,
    this.servers = const [],
  });

  factory LaunchConfigView.fromJson(Map<String, dynamic> json) {
    final rawServers = json['servers'] as List<dynamic>? ?? const [];
    return LaunchConfigView(
      version: (json['version'] as num?)?.toInt() ?? 1,
      autoVerify: json['autoVerify'] as bool? ?? true,
      servers: rawServers
          .whereType<Map<String, dynamic>>()
          .map(LaunchServerConfigView.fromJson)
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
    'version': version,
    'autoVerify': autoVerify,
    'servers': servers.map((s) => s.toJson()).toList(),
  };

  @override
  List<Object?> get props => [version, autoVerify, servers];
}

class PreviewServerStateView extends Equatable {
  final String name;
  final String? framework;
  final String command;
  final String cwd;
  final int port;
  final String url;
  final Map<String, String> env;
  final String status; // stopped | starting | running | error
  final int? pid;
  final int? startedAt;
  final int? readyAt;
  final int? exitCode;
  final String? lastError;
  final bool approved;
  final bool requiresConfirmation;

  const PreviewServerStateView({
    required this.name,
    this.framework,
    required this.command,
    required this.cwd,
    required this.port,
    required this.url,
    this.env = const {},
    required this.status,
    this.pid,
    this.startedAt,
    this.readyAt,
    this.exitCode,
    this.lastError,
    this.approved = false,
    this.requiresConfirmation = false,
  });

  bool get isRunning => status == 'running';
  bool get isStarting => status == 'starting';
  bool get isError => status == 'error';

  factory PreviewServerStateView.fromJson(Map<String, dynamic> json) {
    final rawEnv = json['env'];
    final env = <String, String>{};
    if (rawEnv is Map) {
      for (final entry in rawEnv.entries) {
        if (entry.key is String && entry.value is String) {
          env[entry.key as String] = entry.value as String;
        }
      }
    }
    return PreviewServerStateView(
      name: (json['name'] as String? ?? '').trim(),
      framework: (json['framework'] as String?)?.trim(),
      command: (json['command'] as String? ?? '').trim(),
      cwd: (json['cwd'] as String? ?? '.').trim(),
      port: (json['port'] as num?)?.toInt() ?? 3000,
      url: (json['url'] as String? ?? '').trim(),
      env: env,
      status: (json['status'] as String? ?? 'stopped').trim(),
      pid: (json['pid'] as num?)?.toInt(),
      startedAt: (json['startedAt'] as num?)?.toInt(),
      readyAt: (json['readyAt'] as num?)?.toInt(),
      exitCode: (json['exitCode'] as num?)?.toInt(),
      lastError: (json['lastError'] as String?)?.trim(),
      approved: json['approved'] as bool? ?? false,
      requiresConfirmation: json['requiresConfirmation'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    name,
    framework,
    command,
    cwd,
    port,
    url,
    env,
    status,
    pid,
    startedAt,
    readyAt,
    exitCode,
    lastError,
    approved,
    requiresConfirmation,
  ];
}

class PreviewLogEntryView extends Equatable {
  final int seq;
  final String server;
  final String stream; // stdout | stderr | system
  final String line;
  final int at;

  const PreviewLogEntryView({
    required this.seq,
    required this.server,
    required this.stream,
    required this.line,
    required this.at,
  });

  factory PreviewLogEntryView.fromJson(Map<String, dynamic> json) {
    return PreviewLogEntryView(
      seq: (json['seq'] as num?)?.toInt() ?? 0,
      server: (json['server'] as String? ?? '').trim(),
      stream: (json['stream'] as String? ?? 'stdout').trim(),
      line: json['line'] as String? ?? '',
      at: (json['at'] as num?)?.toInt() ?? (json['ts'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [seq, server, stream, line, at];
}

class PreviewLogStreamEvent extends Equatable {
  final String workspaceRoot;
  final PreviewLogEntryView entry;

  const PreviewLogStreamEvent({
    required this.workspaceRoot,
    required this.entry,
  });

  factory PreviewLogStreamEvent.fromJson(Map<String, dynamic> json) {
    final rawEntry = json['entry'];
    return PreviewLogStreamEvent(
      workspaceRoot: (json['workspaceRoot'] as String? ?? '').trim(),
      entry: rawEntry is Map<String, dynamic>
          ? PreviewLogEntryView.fromJson(rawEntry)
          : const PreviewLogEntryView(
              seq: 0,
              server: '',
              stream: 'stdout',
              line: '',
              at: 0,
            ),
    );
  }

  @override
  List<Object?> get props => [workspaceRoot, entry];
}

class PreviewVerificationStateView extends Equatable {
  final String status; // idle | verifying | verified | failed
  final String? url;
  final int? verifiedAt;
  final int consoleErrorCount;
  final int consoleWarningCount;
  final int? httpStatus;
  final String? summary;
  final String? screenshotDataUrl;

  const PreviewVerificationStateView({
    this.status = 'idle',
    this.url,
    this.verifiedAt,
    this.consoleErrorCount = 0,
    this.consoleWarningCount = 0,
    this.httpStatus,
    this.summary,
    this.screenshotDataUrl,
  });

  bool get isVerified => status == 'verified';
  bool get isFailed => status == 'failed';
  bool get isVerifying => status == 'verifying';

  factory PreviewVerificationStateView.fromJson(Map<String, dynamic> json) {
    return PreviewVerificationStateView(
      status: (json['status'] as String? ?? 'idle').trim(),
      url: (json['url'] as String?)?.trim(),
      verifiedAt: (json['verifiedAt'] as num?)?.toInt(),
      consoleErrorCount: (json['consoleErrorCount'] as num?)?.toInt() ?? 0,
      consoleWarningCount: (json['consoleWarningCount'] as num?)?.toInt() ?? 0,
      httpStatus: (json['httpStatus'] as num?)?.toInt(),
      summary: (json['summary'] as String?)?.trim(),
      screenshotDataUrl: json['screenshotDataUrl'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    status,
    url,
    verifiedAt,
    consoleErrorCount,
    consoleWarningCount,
    httpStatus,
    summary,
    screenshotDataUrl,
  ];
}

class WorkspacePreviewStateView extends Equatable {
  final String workspaceRoot;
  final String configPath;
  final bool hasConfig;
  final String? configError;
  final bool autoVerify;
  final List<PreviewServerStateView> servers;
  final PreviewVerificationStateView verification;

  const WorkspacePreviewStateView({
    required this.workspaceRoot,
    required this.configPath,
    required this.hasConfig,
    this.configError,
    this.autoVerify = true,
    this.servers = const [],
    this.verification = const PreviewVerificationStateView(),
  });

  int get runningCount => servers.where((s) => s.isRunning).length;

  factory WorkspacePreviewStateView.fromJson(Map<String, dynamic> json) {
    final rawServers = json['servers'] as List<dynamic>? ?? const [];
    final rawVer = json['verification'];
    final rawConfigError = (json['configError'] as String?)?.trim();
    return WorkspacePreviewStateView(
      workspaceRoot: (json['workspaceRoot'] as String? ?? '').trim(),
      configPath: (json['configPath'] as String? ?? '').trim(),
      hasConfig:
          (json['hasConfig'] ?? json['hasLaunchConfig']) as bool? ?? false,
      configError: (rawConfigError != null && rawConfigError.isNotEmpty)
          ? rawConfigError
          : null,
      autoVerify: json['autoVerify'] as bool? ?? true,
      servers: rawServers
          .whereType<Map<String, dynamic>>()
          .map(PreviewServerStateView.fromJson)
          .toList(),
      verification: rawVer is Map<String, dynamic>
          ? PreviewVerificationStateView.fromJson(rawVer)
          : const PreviewVerificationStateView(),
    );
  }

  @override
  List<Object?> get props => [
    workspaceRoot,
    configPath,
    hasConfig,
    configError,
    autoVerify,
    servers,
    verification,
  ];
}

class PreviewDetectResultView extends Equatable {
  final String workspaceRoot;
  final bool hasConfig;
  final List<LaunchServerConfigView> detected;
  final LaunchConfigView suggestedConfig;

  const PreviewDetectResultView({
    required this.workspaceRoot,
    required this.hasConfig,
    required this.detected,
    required this.suggestedConfig,
  });

  factory PreviewDetectResultView.fromJson(Map<String, dynamic> json) {
    final rawDetected = json['detected'] as List<dynamic>? ?? const [];
    final detectedList = rawDetected
        .whereType<Map<String, dynamic>>()
        .map(LaunchServerConfigView.fromJson)
        .toList();
    final rawSuggested = json['suggestedConfig'];
    return PreviewDetectResultView(
      workspaceRoot: (json['workspaceRoot'] as String? ?? '').trim(),
      hasConfig:
          (json['hasConfig'] ?? json['hasLaunchConfig']) as bool? ?? false,
      detected: detectedList,
      suggestedConfig: rawSuggested is Map<String, dynamic>
          ? LaunchConfigView.fromJson(rawSuggested)
          : LaunchConfigView(servers: detectedList),
    );
  }

  @override
  List<Object?> get props => [
    workspaceRoot,
    hasConfig,
    detected,
    suggestedConfig,
  ];
}

class PreviewLogsResultView extends Equatable {
  final String workspaceRoot;
  final List<PreviewLogEntryView> entries;
  final int nextSeq;

  const PreviewLogsResultView({
    required this.workspaceRoot,
    required this.entries,
    required this.nextSeq,
  });

  factory PreviewLogsResultView.fromJson(Map<String, dynamic> json) {
    final rawEntries = json['entries'] as List<dynamic>? ?? const [];
    return PreviewLogsResultView(
      workspaceRoot: (json['workspaceRoot'] as String? ?? '').trim(),
      entries: rawEntries
          .whereType<Map<String, dynamic>>()
          .map(PreviewLogEntryView.fromJson)
          .toList(),
      nextSeq: (json['nextSeq'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [workspaceRoot, entries, nextSeq];
}

class PreviewVerifyResultView extends Equatable {
  final bool ok;
  final String url;
  final String? summary;
  final String? error;
  final int consoleErrorCount;
  final int consoleWarningCount;
  final int? httpStatus;
  final String? title;
  final String? screenshotDataUrl;

  const PreviewVerifyResultView({
    required this.ok,
    required this.url,
    this.summary,
    this.error,
    this.consoleErrorCount = 0,
    this.consoleWarningCount = 0,
    this.httpStatus,
    this.title,
    this.screenshotDataUrl,
  });

  factory PreviewVerifyResultView.fromJson(Map<String, dynamic> json) {
    return PreviewVerifyResultView(
      ok: json['ok'] as bool? ?? false,
      url: (json['url'] as String? ?? '').trim(),
      summary: (json['summary'] as String?)?.trim(),
      error: (json['error'] as String?)?.trim(),
      consoleErrorCount: (json['consoleErrorCount'] as num?)?.toInt() ?? 0,
      consoleWarningCount: (json['consoleWarningCount'] as num?)?.toInt() ?? 0,
      httpStatus: (json['httpStatus'] as num?)?.toInt(),
      title: (json['title'] as String?)?.trim(),
      screenshotDataUrl: json['screenshotDataUrl'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    ok,
    url,
    summary,
    error,
    consoleErrorCount,
    consoleWarningCount,
    httpStatus,
    title,
    screenshotDataUrl,
  ];
}
