import 'dart:convert';

import 'package:equatable/equatable.dart';

import '../config/app_defaults.dart';
import '../models/connection_models.dart';

enum LocalHubOwnership { none, managedByClient, external }

enum LocalHubBootstrapStage {
  idle,
  checking,
  needsInit,
  initializing,
  starting,
  connecting,
  failed,
}

enum LocalHubFailureKind {
  nodeMissing,
  nodeVersionTooOld,
  cliNotFound,
  portConflict,
  configError,
  startTimeout,
  unknown,
}

class LocalHubInspection extends Equatable {
  final bool supported;
  final bool initialized;
  final bool running;
  final bool portOccupiedByOther;
  final LocalHubOwnership ownership;
  final int? pid;
  final int port;
  final String hubUrl;
  final String dataDir;
  final String logFile;
  final String? cliSource;
  final String? nodeVersion;
  final LocalHubFailureKind? failureKind;
  final String? errorMessage;
  final String? mainSessionStatus;
  final List<String> degradedReasons;

  const LocalHubInspection({
    this.supported = true,
    this.initialized = false,
    this.running = false,
    this.portOccupiedByOther = false,
    this.ownership = LocalHubOwnership.none,
    this.pid,
    this.port = 8787,
    this.hubUrl = AppDefaults.defaultHubUrl,
    this.dataDir = '~/.superagent',
    this.logFile = '~/.superagent/hub.log',
    this.cliSource,
    this.nodeVersion,
    this.failureKind,
    this.errorMessage,
    this.mainSessionStatus,
    this.degradedReasons = const [],
  });

  bool get isMainSessionDegraded =>
      mainSessionStatus == 'degraded' || degradedReasons.isNotEmpty;

  @override
  List<Object?> get props => [
    supported,
    initialized,
    running,
    portOccupiedByOther,
    ownership,
    pid,
    port,
    hubUrl,
    dataDir,
    logFile,
    cliSource,
    nodeVersion,
    failureKind,
    errorMessage,
    mainSessionStatus,
    degradedReasons,
  ];
}

class LocalHubActionResult extends Equatable {
  final bool ok;
  final String hubUrl;
  final int port;
  final int? pid;
  final LocalHubOwnership ownership;
  final String dataDir;
  final String logFile;
  final LocalHubFailureKind? failureKind;
  final String? errorMessage;
  final String? logTail;
  final String? mainSessionStatus;
  final List<String> degradedReasons;

  const LocalHubActionResult({
    required this.ok,
    this.hubUrl = AppDefaults.defaultHubUrl,
    this.port = 8787,
    this.pid,
    this.ownership = LocalHubOwnership.none,
    this.dataDir = '~/.superagent',
    this.logFile = '~/.superagent/hub.log',
    this.failureKind,
    this.errorMessage,
    this.logTail,
    this.mainSessionStatus,
    this.degradedReasons = const [],
  });

  bool get isMainSessionDegraded =>
      mainSessionStatus == 'degraded' || degradedReasons.isNotEmpty;

  @override
  List<Object?> get props => [
    ok,
    hubUrl,
    port,
    pid,
    ownership,
    dataDir,
    logFile,
    failureKind,
    errorMessage,
    logTail,
    mainSessionStatus,
    degradedReasons,
  ];
}

/// Extracts top-level `port:` from a `hub.yaml` document (defaulting to 8787).
int parseHubYamlPort(String yamlContent, {int fallback = 8787}) {
  for (final rawLine in yamlContent.split(RegExp(r'\r?\n'))) {
    final trimmed = rawLine.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    // Ignore indented nested keys (e.g. under github: or timing:).
    if (rawLine.startsWith(' ') || rawLine.startsWith('\t')) continue;
    final match = RegExp(r'^port\s*:\s*([0-9]+)\b').firstMatch(rawLine);
    if (match != null) {
      final parsed = int.tryParse(match.group(1)!);
      if (parsed != null && parsed >= 1 && parsed <= 65535) {
        return parsed;
      }
    }
  }
  return fallback;
}

/// Extracts major version number from `node -v` output (e.g. `v24.3.0` -> `24`).
int? parseNodeMajorVersion(String versionOutput) {
  final match = RegExp(r'v?(\d+)\.').firstMatch(versionOutput.trim());
  if (match == null) return null;
  return int.tryParse(match.group(1)!);
}

/// Parses `~/.superagent/client.json` (`{ "hub": "...", "token": "..." }`).
ConnectionConfig? parseClientJsonCredentials(String rawJson) {
  try {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map<String, dynamic>) return null;
    final hub = (decoded['hub'] as String?)?.trim() ?? '';
    final token = (decoded['token'] as String?)?.trim() ?? '';
    if (hub.isEmpty || token.isEmpty) return null;
    return ConnectionConfig(hubUrl: hub, token: token);
  } catch (_) {
    return null;
  }
}

/// Returns the last [maxLines] non-empty lines of a log string.
String trimLogTail(String content, {int maxLines = 30}) {
  final lines = content
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trimRight())
      .where((l) => l.isNotEmpty)
      .toList();
  if (lines.isEmpty) return '';
  final start = lines.length > maxLines ? lines.length - maxLines : 0;
  return lines.sublist(start).join('\n');
}
