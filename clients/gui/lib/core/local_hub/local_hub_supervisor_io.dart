import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../models/connection_models.dart';
import 'local_hub_supervisor.dart';

const String _kCompiledRepoRoot = String.fromEnvironment(
  'SUPERAGENT_REPO_ROOT',
);

LocalHubSupervisor createPlatformLocalHubSupervisor() {
  if (Platform.isMacOS || Platform.isLinux || Platform.isWindows) {
    return DesktopLocalHubSupervisor();
  }
  return const UnsupportedLocalHubSupervisor();
}

class _ResolvedCommand {
  final String executable;
  final List<String> prefixArgs;
  final String label;
  final bool usesNode;
  final String? nodeVersion;

  const _ResolvedCommand({
    required this.executable,
    required this.prefixArgs,
    required this.label,
    required this.usesNode,
    this.nodeVersion,
  });
}

class _HealthProbeResult {
  final bool superagentOk;
  final bool occupiedByOther;
  final int? pid;
  final String? mainSessionStatus;
  final List<String> degradedReasons;

  const _HealthProbeResult({
    this.superagentOk = false,
    this.occupiedByOther = false,
    this.pid,
    this.mainSessionStatus,
    this.degradedReasons = const [],
  });
}

typedef LocalHubCliRunner = Future<LocalHubActionResult> Function(
  List<String> args, {
  required LocalHubPreferences prefs,
  required int port,
  required String dataDir,
  required String logFile,
  Duration timeout,
  bool updateManagedOwnership,
});

class DesktopLocalHubSupervisor implements LocalHubSupervisor {
  static const MethodChannel _lifecycleChannel = MethodChannel(
    'superagent/app_lifecycle',
  );

  @visibleForTesting
  final LocalHubCliRunner? cliRunnerOverride;

  DesktopLocalHubSupervisor({@visibleForTesting this.cliRunnerOverride});

  String? _cachedShellPath;
  int? _managedPid;
  String? _managedPidFile;

  @override
  bool get isSupported =>
      Platform.isMacOS || Platform.isLinux || Platform.isWindows;

  String _homeDir() {
    final envHome =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    if (envHome != null && envHome.trim().isNotEmpty) {
      return envHome.trim();
    }
    return Directory.current.path;
  }

  String _joinPath(String base, String child) {
    final sep = Platform.pathSeparator;
    if (base.endsWith(sep) || base.endsWith('/')) return '$base$child';
    return '$base$sep$child';
  }

  String _expandHome(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return _joinPath(_homeDir(), '.superagent');
    if (trimmed == '~' || trimmed == '~/') return _homeDir();
    if (trimmed.startsWith('~/')) {
      return _joinPath(_homeDir(), trimmed.substring(2));
    }
    return trimmed;
  }

  String _resolveDataDir(LocalHubPreferences prefs) {
    return _expandHome(prefs.dataDir);
  }

  int _resolvePort(String dataDir, int? portOverride) {
    if (portOverride != null && portOverride >= 1 && portOverride <= 65535) {
      return portOverride;
    }
    final hubYaml = File(_joinPath(dataDir, 'hub.yaml'));
    if (hubYaml.existsSync()) {
      try {
        return parseHubYamlPort(hubYaml.readAsStringSync());
      } catch (_) {}
    }
    return 8787;
  }

  Future<String> _resolveEffectivePath() async {
    if (_cachedShellPath != null) return _cachedShellPath!;
    final sep = Platform.isWindows ? ';' : ':';
    final parts = <String>[];

    if (!Platform.isWindows) {
      final shell = (Platform.environment['SHELL']?.trim().isNotEmpty == true)
          ? Platform.environment['SHELL']!.trim()
          : '/bin/zsh';
      try {
        final res = await Process.run(shell, [
          '-lc',
          r'printf %s "$PATH"',
        ]).timeout(const Duration(seconds: 2));
        if (res.exitCode == 0) {
          final out = (res.stdout as String).trim();
          if (out.isNotEmpty) {
            parts.addAll(out.split(sep));
          }
        }
      } catch (_) {
        // Fallback to process PATH + standard locations.
      }
    }

    final envPath = Platform.environment['PATH'] ?? '';
    if (envPath.isNotEmpty) {
      parts.addAll(envPath.split(sep));
    }

    final home = _homeDir();
    if (!Platform.isWindows) {
      parts.addAll([
        '/opt/homebrew/bin',
        '/usr/local/bin',
        _joinPath(home, '.local/bin'),
        _joinPath(home, '.volta/bin'),
        _joinPath(home, '.fnm/current/bin'),
      ]);
      final nvmDir = Directory(_joinPath(home, '.nvm/versions/node'));
      if (nvmDir.existsSync()) {
        try {
          final versions = nvmDir.listSync().whereType<Directory>().toList()
            ..sort((a, b) => b.path.compareTo(a.path));
          for (final dir in versions.take(3)) {
            parts.add(_joinPath(dir.path, 'bin'));
          }
        } catch (_) {}
      }
    }

    final seen = <String>{};
    final deduped = <String>[];
    for (final p in parts) {
      final cleaned = p.trim();
      if (cleaned.isNotEmpty && seen.add(cleaned)) {
        deduped.add(cleaned);
      }
    }
    _cachedShellPath = deduped.join(sep);
    return _cachedShellPath!;
  }

  Future<Map<String, String>> _buildProcessEnv() async {
    final env = Map<String, String>.from(Platform.environment);
    final path = await _resolveEffectivePath();
    if (path.isNotEmpty) {
      env['PATH'] = path;
    }
    env['HOME'] = _homeDir();
    return env;
  }

  String? _findOnPath(String binary, String effectivePath) {
    final sep = Platform.isWindows ? ';' : ':';
    final candidates = Platform.isWindows
        ? ['$binary.exe', '$binary.cmd', binary]
        : [binary];
    for (final dir in effectivePath.split(sep)) {
      if (dir.isEmpty) continue;
      for (final name in candidates) {
        final f = File(_joinPath(dir, name));
        if (f.existsSync()) {
          return f.path;
        }
      }
    }
    return null;
  }

  bool _isSuperAgentRepoRoot(Directory dir) {
    final pkg = File(_joinPath(dir.path, 'package.json'));
    final cliMain = File(_joinPath(dir.path, 'clients/cli/main.ts'));
    if (!pkg.existsSync() || !cliMain.existsSync()) return false;
    try {
      final decoded = jsonDecode(pkg.readAsStringSync());
      return decoded is Map<String, dynamic> && decoded['name'] == 'superagent';
    } catch (_) {
      return false;
    }
  }

  String? _discoverRepoRoot() {
    final explicitCandidates = <String>[
      if (_kCompiledRepoRoot.trim().isNotEmpty) _kCompiledRepoRoot.trim(),
      if ((Platform.environment['SUPERAGENT_REPO_ROOT'] ?? '')
          .trim()
          .isNotEmpty)
        Platform.environment['SUPERAGENT_REPO_ROOT']!.trim(),
    ];
    for (final raw in explicitCandidates) {
      final d = Directory(_expandHome(raw));
      if (d.existsSync() && _isSuperAgentRepoRoot(d)) {
        return d.path;
      }
    }

    final startDirs = <Directory>[
      File(Platform.resolvedExecutable).parent,
      Directory.current,
    ];
    for (final start in startDirs) {
      Directory cur = start;
      for (var depth = 0; depth < 12; depth++) {
        if (_isSuperAgentRepoRoot(cur)) return cur.path;
        final parent = cur.parent;
        if (parent.path == cur.path) break;
        cur = parent;
      }
    }
    return null;
  }

  Future<({String? path, String? version, int? major})> _probeNode(
    String effectivePath,
    Map<String, String> env,
  ) async {
    final nodePath = _findOnPath('node', effectivePath);
    if (nodePath == null) return (path: null, version: null, major: null);
    try {
      final res = await Process.run(nodePath, [
        '-v',
      ], environment: env).timeout(const Duration(seconds: 3));
      if (res.exitCode != 0) {
        return (path: nodePath, version: null, major: null);
      }
      final ver = (res.stdout as String).trim();
      return (path: nodePath, version: ver, major: parseNodeMajorVersion(ver));
    } catch (_) {
      return (path: nodePath, version: null, major: null);
    }
  }

  Future<
    ({
      _ResolvedCommand? command,
      LocalHubFailureKind? failureKind,
      String? errorMessage,
      String? nodeVersion,
    })
  >
  _resolveCommand(LocalHubPreferences prefs) async {
    final env = await _buildProcessEnv();
    final effectivePath = env['PATH'] ?? '';
    final node = await _probeNode(effectivePath, env);

    // 1. User-configured custom executable or repo directory.
    final custom = prefs.customExecutablePath.trim();
    if (custom.isNotEmpty) {
      final expanded = _expandHome(custom);
      final asDir = Directory(expanded);
      if (asDir.existsSync()) {
        final cliMain = File(_joinPath(asDir.path, 'clients/cli/main.ts'));
        if (cliMain.existsSync()) {
          final check = _validateNode(node);
          if (check != null) return check;
          return (
            command: _ResolvedCommand(
              executable: node.path!,
              prefixArgs: ['--no-warnings', cliMain.path],
              label: '自定义源码 (${asDir.path})',
              usesNode: true,
              nodeVersion: node.version,
            ),
            failureKind: null,
            errorMessage: null,
            nodeVersion: node.version,
          );
        }
      }
      final asFile = File(expanded);
      if (asFile.existsSync()) {
        return (
          command: _ResolvedCommand(
            executable: asFile.path,
            prefixArgs: const [],
            label: '自定义命令 (${asFile.path})',
            usesNode: false,
            nodeVersion: node.version,
          ),
          failureKind: null,
          errorMessage: null,
          nodeVersion: node.version,
        );
      }
      return (
        command: null,
        failureKind: LocalHubFailureKind.cliNotFound,
        errorMessage: '自定义路径不存在：$expanded',
        nodeVersion: node.version,
      );
    }

    // 2. Monorepo source discovery (prioritized for `flutter run -d macos` dev workflow).
    final repoRoot = _discoverRepoRoot();
    if (repoRoot != null) {
      final check = _validateNode(node);
      if (check != null) return check;
      final cliMain = _joinPath(repoRoot, 'clients/cli/main.ts');
      return (
        command: _ResolvedCommand(
          executable: node.path!,
          prefixArgs: ['--no-warnings', cliMain],
          label: '仓库源码 ($repoRoot)',
          usesNode: true,
          nodeVersion: node.version,
        ),
        failureKind: null,
        errorMessage: null,
        nodeVersion: node.version,
      );
    }

    // 3. Installed global `superagent` CLI on PATH.
    final superagentBin = _findOnPath('superagent', effectivePath);
    if (superagentBin != null) {
      final check = _validateNode(node);
      if (check != null) return check;
      return (
        command: _ResolvedCommand(
          executable: superagentBin,
          prefixArgs: const [],
          label: '本机 CLI ($superagentBin)',
          usesNode: false,
          nodeVersion: node.version,
        ),
        failureKind: null,
        errorMessage: null,
        nodeVersion: node.version,
      );
    }

    return (
      command: null,
      failureKind: LocalHubFailureKind.cliNotFound,
      errorMessage: '未找到本机 superagent CLI 或源码目录。请先运行 npm link，或在「设置 → 本机服务」中指定路径，也可直接连接其他服务。',
      nodeVersion: node.version,
    );
  }

  ({
    _ResolvedCommand? command,
    LocalHubFailureKind? failureKind,
    String? errorMessage,
    String? nodeVersion,
  })?
  _validateNode(({String? path, String? version, int? major}) node) {
    if (node.path == null) {
      return (
        command: null,
        failureKind: LocalHubFailureKind.nodeMissing,
        errorMessage: '未检测到 Node.js，SuperAgent 本机服务需要 Node.js ≥ 24。',
        nodeVersion: null,
      );
    }
    if (node.major != null && node.major! < 24) {
      return (
        command: null,
        failureKind: LocalHubFailureKind.nodeVersionTooOld,
        errorMessage:
            '当前 Node.js 版本为 ${node.version}（${node.path}），SuperAgent 本机服务需要 Node.js ≥ 24。',
        nodeVersion: node.version,
      );
    }
    return null;
  }

  Future<_HealthProbeResult> _probeHealth(int port) async {
    final client = http.Client();
    try {
      final res = await client
          .get(Uri.parse('http://127.0.0.1:$port/api/v1/health'))
          .timeout(const Duration(milliseconds: 1500));
      if (res.statusCode == 200) {
        try {
          final decoded = jsonDecode(res.body);
          if (decoded is Map<String, dynamic> &&
              decoded['service'] == 'superagent-hub' &&
              decoded['ok'] == true) {
            final pid = (decoded['pid'] as num?)?.toInt();
            final mainSessionStatus = decoded['mainSessionStatus'] as String?;
            final rawReasons = decoded['degradedReasons'];
            final degradedReasons = rawReasons is List
                ? rawReasons.whereType<String>().toList()
                : const <String>[];
            return _HealthProbeResult(
              superagentOk: true,
              pid: pid,
              mainSessionStatus: mainSessionStatus,
              degradedReasons: degradedReasons,
            );
          }
        } catch (_) {}
      }
      return const _HealthProbeResult(occupiedByOther: true);
    } catch (_) {
      return const _HealthProbeResult();
    } finally {
      client.close();
    }
  }

  int? _readPidFile(String dataDir) {
    final pidFile = File(_joinPath(dataDir, 'hub.pid'));
    if (!pidFile.existsSync()) return null;
    try {
      final parsed = int.tryParse(pidFile.readAsStringSync().trim());
      return (parsed != null && parsed > 0) ? parsed : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<LocalHubInspection> inspect({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    final dataDir = _resolveDataDir(prefs);
    final logFile = _joinPath(dataDir, 'hub.log');
    final port = _resolvePort(dataDir, portOverride);
    final hubUrl = 'http://127.0.0.1:$port';
    final initialized = File(_joinPath(dataDir, 'hub.yaml')).existsSync();

    final health = await _probeHealth(port);
    final resolved = await _resolveCommand(prefs);

    if (health.superagentOk) {
      final ownership = (_managedPid != null && health.pid == _managedPid)
          ? LocalHubOwnership.managedByClient
          : LocalHubOwnership.external;
      return LocalHubInspection(
        supported: true,
        initialized: initialized,
        running: true,
        ownership: ownership,
        pid: health.pid ?? _readPidFile(dataDir),
        port: port,
        hubUrl: hubUrl,
        dataDir: dataDir,
        logFile: logFile,
        cliSource: resolved.command?.label,
        nodeVersion: resolved.nodeVersion,
        mainSessionStatus: health.mainSessionStatus,
        degradedReasons: health.degradedReasons,
      );
    }

    if (health.occupiedByOther) {
      return LocalHubInspection(
        supported: true,
        initialized: initialized,
        running: false,
        portOccupiedByOther: true,
        port: port,
        hubUrl: hubUrl,
        dataDir: dataDir,
        logFile: logFile,
        cliSource: resolved.command?.label,
        nodeVersion: resolved.nodeVersion,
        failureKind: LocalHubFailureKind.portConflict,
        errorMessage: '本机端口 $port 已被其他非 SuperAgent 程序占用。',
      );
    }

    return LocalHubInspection(
      supported: true,
      initialized: initialized,
      running: false,
      port: port,
      hubUrl: hubUrl,
      dataDir: dataDir,
      logFile: logFile,
      cliSource: resolved.command?.label,
      nodeVersion: resolved.nodeVersion,
      failureKind: resolved.failureKind,
      errorMessage: resolved.errorMessage,
    );
  }

  Future<LocalHubActionResult> _runCli(
    List<String> args, {
    required LocalHubPreferences prefs,
    required int port,
    required String dataDir,
    required String logFile,
    Duration timeout = const Duration(seconds: 25),
    bool updateManagedOwnership = false,
  }) async {
    if (cliRunnerOverride != null) {
      return cliRunnerOverride!(
        args,
        prefs: prefs,
        port: port,
        dataDir: dataDir,
        logFile: logFile,
        timeout: timeout,
        updateManagedOwnership: updateManagedOwnership,
      );
    }
    final resolved = await _resolveCommand(prefs);
    if (resolved.command == null) {
      return LocalHubActionResult(
        ok: false,
        hubUrl: 'http://127.0.0.1:$port',
        port: port,
        dataDir: dataDir,
        logFile: logFile,
        failureKind: resolved.failureKind ?? LocalHubFailureKind.cliNotFound,
        errorMessage: resolved.errorMessage ?? '未找到本机 superagent 命令',
      );
    }
    final env = await _buildProcessEnv();
    final cmd = resolved.command!;
    try {
      final result = await Process.run(cmd.executable, [
        ...cmd.prefixArgs,
        ...args,
      ], environment: env).timeout(timeout);
      final stdoutStr = (result.stdout as String).trim();
      final stderrStr = (result.stderr as String).trim();
      final logTail = result.exitCode != 0
          ? await readLogTail(prefs: prefs)
          : null;
      return interpretCliOutput(
        args,
        exitCode: result.exitCode,
        stdoutStr: stdoutStr,
        stderrStr: stderrStr,
        port: port,
        dataDir: dataDir,
        logFile: logFile,
        logTailFromDisk: logTail,
        updateManagedOwnership: updateManagedOwnership,
      );
    } on TimeoutException {
      final tail = await readLogTail(prefs: prefs);
      return LocalHubActionResult(
        ok: false,
        hubUrl: 'http://127.0.0.1:$port',
        port: port,
        dataDir: dataDir,
        logFile: logFile,
        failureKind: LocalHubFailureKind.startTimeout,
        errorMessage: '启动本机 SuperAgent 服务超时，请检查日志。',
        logTail: tail,
      );
    } catch (e) {
      return LocalHubActionResult(
        ok: false,
        hubUrl: 'http://127.0.0.1:$port',
        port: port,
        dataDir: dataDir,
        logFile: logFile,
        failureKind: LocalHubFailureKind.unknown,
        errorMessage: '执行本机服务命令失败：$e',
      );
    }
  }

  static String _externalHubRestartMessage(int port) =>
      '端口 $port 上正在运行外部启动的 SuperAgent 服务，无法自动重启，请先在启动它的终端中手动重启。';

  static String _externalHubStopMessage(int port) =>
      '端口 $port 上正在运行外部启动的 SuperAgent 服务，无法由客户端停止，请在启动它的终端中手动停止。';

  @visibleForTesting
  LocalHubActionResult interpretCliOutput(
    List<String> args, {
    required int exitCode,
    required String stdoutStr,
    required String stderrStr,
    required int port,
    required String dataDir,
    required String logFile,
    String? logTailFromDisk,
    bool updateManagedOwnership = false,
  }) {
    Map<String, dynamic> body = const {};
    var parsedJsonOk = false;
    if (stdoutStr.isNotEmpty) {
      try {
        final parsed = jsonDecode(stdoutStr);
        if (parsed is Map<String, dynamic>) {
          body = parsed;
          parsedJsonOk = true;
        }
      } catch (_) {}
    }

    final isRestartCommand =
        args.length >= 2 && args[0] == 'daemon' && args[1] == 'restart';
    final isStopCommand =
        args.length >= 2 && args[0] == 'daemon' && args[1] == 'stop';
    final expectsJson = args.contains('--json');

    final outPort = (body['port'] as num?)?.toInt() ?? port;
    final outUrl = (body['hubUrl'] as String?)?.trim().isNotEmpty == true
        ? (body['hubUrl'] as String).trim()
        : 'http://127.0.0.1:$outPort';
    final outLogFile = (body['logFile'] as String?) ?? logFile;
    final pid = (body['pid'] as num?)?.toInt();
    final alreadyRunning = body['alreadyRunning'] == true;
    final external = body['external'] == true;
    final hasRestartedField = body.containsKey('restarted');
    final restarted = body['restarted'] == true;
    final stoppedFalse = body['stopped'] == false;

    if (exitCode != 0) {
      final combined = [
        stderrStr,
        stdoutStr,
      ].where((s) => s.isNotEmpty).join('\n');
      final logTail = logTailFromDisk ?? combined;
      if (external && (isRestartCommand || (hasRestartedField && !restarted))) {
        return LocalHubActionResult(
          ok: false,
          hubUrl: outUrl,
          port: outPort,
          pid: pid,
          ownership: LocalHubOwnership.external,
          dataDir: dataDir,
          logFile: outLogFile,
          failureKind: LocalHubFailureKind.unknown,
          errorMessage: _externalHubRestartMessage(outPort),
          logTail: trimLogTail(logTail),
        );
      }
      final kind = _classifyError(combined);
      return LocalHubActionResult(
        ok: false,
        hubUrl: outUrl,
        port: outPort,
        pid: pid,
        ownership: external
            ? LocalHubOwnership.external
            : LocalHubOwnership.none,
        dataDir: dataDir,
        logFile: outLogFile,
        failureKind: kind,
        errorMessage: _summarizeError(combined, kind, outPort),
        logTail: trimLogTail(logTail),
      );
    }

    if (expectsJson && !parsedJsonOk) {
      return LocalHubActionResult(
        ok: false,
        hubUrl: outUrl,
        port: outPort,
        dataDir: dataDir,
        logFile: outLogFile,
        failureKind: LocalHubFailureKind.unknown,
        errorMessage: '本机 SuperAgent 命令返回了无效输出，请检查日志后重试。',
        logTail: stdoutStr.isNotEmpty ? trimLogTail(stdoutStr) : null,
      );
    }

    if ((hasRestartedField && !restarted) || (isRestartCommand && external)) {
      return LocalHubActionResult(
        ok: false,
        hubUrl: outUrl,
        port: outPort,
        pid: pid,
        ownership: external
            ? LocalHubOwnership.external
            : LocalHubOwnership.none,
        dataDir: dataDir,
        logFile: outLogFile,
        failureKind: LocalHubFailureKind.unknown,
        errorMessage: external
            ? _externalHubRestartMessage(outPort)
            : '本机 SuperAgent 服务未能重启，请检查日志后重试。',
      );
    }

    if (isStopCommand && (external || stoppedFalse)) {
      return LocalHubActionResult(
        ok: false,
        hubUrl: outUrl,
        port: outPort,
        pid: pid,
        ownership: external
            ? LocalHubOwnership.external
            : LocalHubOwnership.none,
        dataDir: dataDir,
        logFile: outLogFile,
        failureKind: LocalHubFailureKind.unknown,
        errorMessage: external
            ? _externalHubStopMessage(outPort)
            : '未能停止本机 SuperAgent 服务，请检查进程状态后重试。',
      );
    }

    final running = body['running'] == true;
    if (updateManagedOwnership && !running) {
      return LocalHubActionResult(
        ok: false,
        hubUrl: outUrl,
        port: outPort,
        pid: pid,
        ownership: external
            ? LocalHubOwnership.external
            : LocalHubOwnership.none,
        dataDir: dataDir,
        logFile: outLogFile,
        failureKind: LocalHubFailureKind.unknown,
        errorMessage: '本机 SuperAgent 命令返回了无效输出，请检查日志后重试。',
        logTail: stdoutStr.isNotEmpty ? trimLogTail(stdoutStr) : null,
      );
    }

    LocalHubOwnership ownership = LocalHubOwnership.none;
    if (updateManagedOwnership) {
      if (external) {
        ownership = LocalHubOwnership.external;
      } else if (!alreadyRunning || restarted) {
        _managedPid = pid;
        _managedPidFile = _joinPath(dataDir, 'hub.pid');
        ownership = LocalHubOwnership.managedByClient;
      } else if (pid != null && pid == _managedPid) {
        ownership = LocalHubOwnership.managedByClient;
      } else {
        ownership = LocalHubOwnership.external;
      }
    }

    final mainSessionStatus = body['mainSessionStatus'] as String?;
    final rawReasons = body['degradedReasons'];
    final degradedReasons = rawReasons is List
        ? rawReasons.whereType<String>().toList()
        : const <String>[];

    return LocalHubActionResult(
      ok: true,
      hubUrl: outUrl,
      port: outPort,
      pid: pid,
      ownership: ownership,
      dataDir: dataDir,
      logFile: outLogFile,
      mainSessionStatus: mainSessionStatus,
      degradedReasons: degradedReasons,
    );
  }

  LocalHubFailureKind _classifyError(String raw) {
    final lower = raw.toLowerCase();
    if (lower.contains('eaddrinuse') ||
        lower.contains('already in use by another service')) {
      return LocalHubFailureKind.portConflict;
    }
    if (lower.contains('hub.yaml') ||
        lower.contains('unknown key') ||
        lower.contains('was removed in v0.6')) {
      return LocalHubFailureKind.configError;
    }
    if (lower.contains('did not become healthy')) {
      return LocalHubFailureKind.startTimeout;
    }
    return LocalHubFailureKind.unknown;
  }

  String _summarizeError(String raw, LocalHubFailureKind kind, int port) {
    if (kind == LocalHubFailureKind.portConflict) {
      return '本机端口 $port 已被其他程序占用，可尝试换一个端口启动或连接其他服务。';
    }
    if (kind == LocalHubFailureKind.configError) {
      return '本机 hub.yaml 配置有误，请查看下方错误日志修正后重试。';
    }
    if (kind == LocalHubFailureKind.startTimeout) {
      return '本机服务启动超时，未能通过健康检查。';
    }
    final firstLine = raw
        .split(RegExp(r'\r?\n'))
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty, orElse: () => '');
    return firstLine.isEmpty ? '本机 SuperAgent 服务启动失败' : firstLine;
  }

  @override
  Future<LocalHubActionResult> initialize({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    final dataDir = _resolveDataDir(prefs);
    final logFile = _joinPath(dataDir, 'hub.log');
    final port = _resolvePort(dataDir, portOverride);
    return _runCli(
      [
        'init',
        '--dir',
        dataDir,
        if (portOverride != null) ...['--port', '$portOverride'],
        '--no-start',
        '--no-project',
        '--json',
      ],
      prefs: prefs,
      port: port,
      dataDir: dataDir,
      logFile: logFile,
    );
  }

  @override
  Future<LocalHubActionResult> ensureRunning({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    final dataDir = _resolveDataDir(prefs);
    final logFile = _joinPath(dataDir, 'hub.log');
    final port = _resolvePort(dataDir, portOverride);
    final hubUrl = 'http://127.0.0.1:$port';

    // Fast path: reuse an already-healthy local Hub without spawning anything.
    final health = await _probeHealth(port);
    if (health.superagentOk) {
      final ownership = (_managedPid != null && health.pid == _managedPid)
          ? LocalHubOwnership.managedByClient
          : LocalHubOwnership.external;
      return LocalHubActionResult(
        ok: true,
        hubUrl: hubUrl,
        port: port,
        pid: health.pid ?? _readPidFile(dataDir),
        ownership: ownership,
        dataDir: dataDir,
        logFile: logFile,
        mainSessionStatus: health.mainSessionStatus,
        degradedReasons: health.degradedReasons,
      );
    }
    if (health.occupiedByOther) {
      return LocalHubActionResult(
        ok: false,
        hubUrl: hubUrl,
        port: port,
        dataDir: dataDir,
        logFile: logFile,
        failureKind: LocalHubFailureKind.portConflict,
        errorMessage: '本机端口 $port 已被其他非 SuperAgent 程序占用。',
      );
    }

    return _runCli(
      [
        'daemon',
        'start',
        '--dir',
        dataDir,
        if (portOverride != null) ...['--port', '$portOverride'],
        '--json',
      ],
      prefs: prefs,
      port: port,
      dataDir: dataDir,
      logFile: logFile,
      updateManagedOwnership: true,
    );
  }

  @override
  Future<LocalHubActionResult> restart({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    final dataDir = _resolveDataDir(prefs);
    final logFile = _joinPath(dataDir, 'hub.log');
    final port = _resolvePort(dataDir, portOverride);
    final res = await _runCli(
      [
        'daemon',
        'restart',
        '--dir',
        dataDir,
        if (portOverride != null) ...['--port', '$portOverride'],
        '--json',
      ],
      prefs: prefs,
      port: port,
      dataDir: dataDir,
      logFile: logFile,
      updateManagedOwnership: true,
    );
    if (res.ok && res.ownership == LocalHubOwnership.external) {
      return LocalHubActionResult(
        ok: false,
        hubUrl: res.hubUrl,
        port: res.port,
        pid: res.pid,
        ownership: LocalHubOwnership.external,
        dataDir: res.dataDir,
        logFile: res.logFile,
        failureKind: LocalHubFailureKind.unknown,
        errorMessage: _externalHubRestartMessage(res.port),
      );
    }
    return res;
  }

  @override
  Future<LocalHubActionResult> stop({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async {
    final dataDir = _resolveDataDir(prefs);
    final logFile = _joinPath(dataDir, 'hub.log');
    final port = _resolvePort(dataDir, null);
    final res = await _runCli(
      ['daemon', 'stop', '--dir', dataDir, '--json'],
      prefs: prefs,
      port: port,
      dataDir: dataDir,
      logFile: logFile,
    );
    if (res.ok && res.ownership == LocalHubOwnership.external) {
      return LocalHubActionResult(
        ok: false,
        hubUrl: res.hubUrl,
        port: res.port,
        pid: res.pid,
        ownership: LocalHubOwnership.external,
        dataDir: res.dataDir,
        logFile: res.logFile,
        failureKind: LocalHubFailureKind.unknown,
        errorMessage: _externalHubStopMessage(res.port),
      );
    }
    if (res.ok) {
      _managedPid = null;
      _managedPidFile = null;
      await syncQuitPolicy(stopOnQuit: false);
    }
    return res;
  }

  @override
  Future<ConnectionConfig?> readLocalCredentials({
    LocalHubPreferences prefs = const LocalHubPreferences(),
  }) async {
    final dataDir = _resolveDataDir(prefs);
    final candidates = <File>[
      File(_joinPath(dataDir, 'client.json')),
      File(_joinPath(_joinPath(_homeDir(), '.superagent'), 'client.json')),
    ];
    for (final f in candidates) {
      if (!f.existsSync()) continue;
      try {
        final creds = parseClientJsonCredentials(f.readAsStringSync());
        if (creds != null) return creds;
      } catch (_) {}
    }
    return null;
  }

  @override
  Future<String?> readLogTail({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int maxLines = 30,
  }) async {
    final dataDir = _resolveDataDir(prefs);
    final logFile = File(_joinPath(dataDir, 'hub.log'));
    if (!logFile.existsSync()) return null;
    try {
      final tail = trimLogTail(logFile.readAsStringSync(), maxLines: maxLines);
      return tail.isEmpty ? null : tail;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> syncQuitPolicy({required bool stopOnQuit}) async {
    if (!Platform.isMacOS) return;
    try {
      await _lifecycleChannel.invokeMethod<void>('setManagedHubQuitPolicy', {
        'stopOnQuit': stopOnQuit && _managedPid != null,
        'pid': _managedPid ?? 0,
        'pidFile': _managedPidFile,
      });
    } on MissingPluginException {
      // Ignored in tests or non-native runners.
    } catch (_) {}
  }

  @override
  Future<bool> revealPath(String path) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) return false;
    final expanded = _expandHome(trimmed);
    if (Platform.isMacOS) {
      try {
        final ok = await _lifecycleChannel.invokeMethod<bool>(
          'revealInFinder',
          {'path': expanded},
        );
        return ok == true;
      } catch (_) {
        return false;
      }
    }
    try {
      if (Platform.isLinux) {
        await Process.start('xdg-open', [File(expanded).parent.path]);
        return true;
      }
      if (Platform.isWindows) {
        await Process.start('explorer', ['/select,$expanded']);
        return true;
      }
    } catch (_) {}
    return false;
  }
}
