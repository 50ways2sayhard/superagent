import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../../core/config/app_defaults.dart';
import '../../../core/models/hub_error.dart';
import '../../../core/models/terminal_models.dart';
import '../../../data/repositories/terminal_repository.dart';
import '../../../data/sync/connection_session_port.dart';
import '../adapter/terminal_adapter.dart';

enum TerminalSessionStatus {
  connecting,
  running,
  reconnecting,
  exited,
  error,
  unsupported,
}

typedef TerminalReconnectTimerFactory = Timer Function(
  Duration duration,
  void Function() callback,
);

/// One dock terminal tab's live session: owns the emulator adapter, the hub
/// PTY session id, and the binary WebSocket. Survives pane collapse and tab
/// switches — only tab close or disconnect tears it down.
class TerminalTabSession extends ChangeNotifier {
  static final math.Random _defaultRandom = math.Random();

  final String tabId;
  final void Function(String title)? onTitleChanged;
  String cwd;
  String? projectName;
  TerminalSessionStatus status = TerminalSessionStatus.connecting;
  String? sessionId;
  String? shell;
  int? exitCode;
  String? errorMessage;
  int cols = 80;
  int rows = 24;
  final TerminalEmulatorAdapter adapter;

  final TerminalRepository Function() _repository;
  final Duration? reconnectDelay;
  final Duration reconnectMaxDelay;
  final int reconnectMaxAttempts;
  final double Function()? reconnectRandom;
  final TerminalReconnectTimerFactory? reconnectTimerFactory;
  WebSocketChannel? _channel;
  TerminalRepository? _connectedRepo;
  StreamSubscription<dynamic>? _wsSub;
  Timer? _resizeDebounce;
  Timer? _reconnectTimer;
  bool _started = false;
  bool _disposed = false;
  bool _isRestarting = false;
  int _wsEpoch = 0;
  int _reconnectAttempts = 0;
  int _lastSentCols = 0;
  int _lastSentRows = 0;
  String? _pendingCommand;
  int _lastQueuedCommandSeq = 0;

  bool get isRestarting => _isRestarting;

  @visibleForTesting
  int get reconnectAttempts => _reconnectAttempts;

  TerminalTabSession({
    required this.tabId,
    required this.cwd,
    this.projectName,
    required TerminalRepository Function() repository,
    required this.adapter,
    this.reconnectDelay,
    this.reconnectMaxDelay = AppDefaults.defaultTerminalReconnectMaxDelay,
    this.reconnectMaxAttempts = AppDefaults.defaultTerminalReconnectMaxAttempts,
    this.reconnectRandom,
    this.reconnectTimerFactory,
    this.onTitleChanged,
  })
    // ignore: prefer_initializing_formals
    : _repository = repository {
    // Wire resize capture immediately — the emulator view lays out long
    // before the hub session/WS exist, and the initial dimensions must not
    // be lost or the PTY stays stuck at the default 80x24.
    adapter.onResize = (newCols, newRows) {
      cols = newCols;
      rows = newRows;
      if (_disposed) return;
      final channel = _channel;
      if (channel == null) return;
      _resizeDebounce?.cancel();
      _resizeDebounce = Timer(const Duration(milliseconds: 50), () {
        if (_disposed || _channel == null) return;
        _sendResize(newCols, newRows);
      });
    };
  }

  void _sendResize(int cols, int rows) {
    if (cols == _lastSentCols && rows == _lastSentRows) return;
    _lastSentCols = cols;
    _lastSentRows = rows;
    try {
      _channel?.sink.add(
        jsonEncode({'type': 'resize', 'cols': cols, 'rows': rows}),
      );
    } catch (_) {}
  }

  void _syncSizeFromAdapter() {
    final size = adapter.currentSize;
    if (size != null) {
      cols = size.cols;
      rows = size.rows;
    }
  }

  void enqueueCommand(String command, int seq) {
    final trimmed = command.trim();
    if (_disposed || trimmed.isEmpty || seq <= _lastQueuedCommandSeq) return;
    _lastQueuedCommandSeq = seq;
    _pendingCommand = trimmed;
    _flushPendingCommand();
  }

  void _flushPendingCommand() {
    if (_disposed) return;
    final cmd = _pendingCommand;
    final channel = _channel;
    if (cmd == null ||
        channel == null ||
        status != TerminalSessionStatus.running) {
      return;
    }
    _pendingCommand = null;
    try {
      channel.sink.add(Uint8List.fromList(utf8.encode('$cmd\r')));
    } catch (_) {}
  }

  Future<void> ensureStarted() async {
    if (_started || _disposed) return;
    _started = true;
    await _connect();
  }

  Future<void> restart() async {
    if (_disposed || _isRestarting) return;
    _isRestarting = true;
    notifyListeners();
    try {
      await _teardown(deleteRemote: true);
      if (_disposed) return;
      _started = true;
      _reconnectAttempts = 0;
      status = TerminalSessionStatus.connecting;
      exitCode = null;
      errorMessage = null;
      adapter.clear();
      notifyListeners();
      await _connect();
    } finally {
      _isRestarting = false;
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  Future<void> _connect() async {
    TerminalRepository repo;
    try {
      repo = _repository();
    } catch (_) {
      _fail('尚未连接到 Hub');
      return;
    }
    status = status == TerminalSessionStatus.reconnecting
        ? TerminalSessionStatus.reconnecting
        : TerminalSessionStatus.connecting;
    notifyListeners();
    try {
      _connectedRepo = repo;
      _syncSizeFromAdapter();
      final createCols = cols;
      final createRows = rows;
      final session = await repo.createTerminalSession(
        cwd: cwd,
        cols: createCols,
        rows: createRows,
      );
      _lastSentCols = createCols;
      _lastSentRows = createRows;
      if (_disposed) return;
      sessionId = session.sessionId;
      shell = session.shell;
      _openWs(repo, session.sessionId);
    } catch (e) {
      _fail(formatHubError(e, fallbackPrefix: '创建终端会话失败'));
    }
  }

  void _markRunning() {
    if (status == TerminalSessionStatus.connecting ||
        status == TerminalSessionStatus.reconnecting) {
      status = TerminalSessionStatus.running;
      _reconnectAttempts = 0;
      notifyListeners();
    }
  }

  void _openWs(TerminalRepository repo, String sid) {
    final epoch = ++_wsEpoch;
    final channel = repo.connectTerminalWs(sid);
    _channel = channel;
    adapter.onOutput = (bytes) {
      if (_disposed) return;
      try {
        channel.sink.add(bytes);
      } catch (_) {}
    };
    adapter.onTitleChanged = (title) {
      onTitleChanged?.call(title);
    };
    void syncInitialSize() {
      if (_disposed || epoch != _wsEpoch) return;
      _syncSizeFromAdapter();
      _sendResize(cols, rows);
    }

    unawaited(
      channel.ready.then((_) {
        if (_disposed || epoch != _wsEpoch) return;
        syncInitialSize();
        _markRunning();
        _flushPendingCommand();
      }, onError: (_) {}),
    );
    syncInitialSize();
    _wsSub = channel.stream.listen(
      (raw) {
        if (_disposed || epoch != _wsEpoch) return;
        if (raw is String) {
          try {
            final msg = jsonDecode(raw);
            if (msg is Map && msg['type'] == 'exit') {
              status = TerminalSessionStatus.exited;
              exitCode = (msg['code'] as num?)?.toInt();
              _reconnectTimer?.cancel();
              _reconnectTimer = null;
              notifyListeners();
              return;
            } else if (msg is Map && msg['type'] == 'error') {
              final serverMsg = (msg['message'] ?? msg['error'])
                  ?.toString()
                  .trim();
              final message = (serverMsg != null && serverMsg.isNotEmpty)
                  ? serverMsg
                  : '终端会话发生错误';
              _reconnectTimer?.cancel();
              _reconnectTimer = null;
              _wsEpoch++;
              _closeActiveWs();
              _fail(message);
              return;
            }
          } catch (_) {}
        } else if (raw is Uint8List) {
          adapter.writeBytes(raw);
        } else if (raw is List<int>) {
          adapter.writeBytes(Uint8List.fromList(raw));
        }
        _markRunning();
        _flushPendingCommand();
      },
      onError: (_) => _onWsDropped(epoch),
      onDone: () => _onWsDropped(epoch),
    );
  }

  Duration _computeReconnectDelay(int attempt) {
    final baseMs = reconnectDelay!.inMilliseconds;
    final maxMs = reconnectMaxDelay.inMilliseconds < baseMs
        ? baseMs
        : reconnectMaxDelay.inMilliseconds;
    var expMs = baseMs;
    for (var i = 0; i < attempt && expMs < maxMs; i++) {
      expMs *= 2;
    }
    final cappedMs = expMs > maxMs ? maxMs : expMs;
    final r = (reconnectRandom?.call() ?? _defaultRandom.nextDouble()).clamp(
      0.0,
      1.0,
    );
    // Bounded jitter in [0.8, 1.0] of the capped exponential delay ensures
    // delays stay within [initial..maxDelay] while avoiding synchronized spikes.
    final jitteredMs = (cappedMs * (0.8 + 0.2 * r)).round();
    return Duration(milliseconds: jitteredMs < 1 ? 1 : jitteredMs);
  }

  void _closeActiveWs() {
    if (_wsSub != null) {
      unawaited(_wsSub!.cancel().then((_) {}, onError: (_) {}));
      _wsSub = null;
    }
    final channel = _channel;
    _channel = null;
    if (channel != null) {
      unawaited(channel.sink.close().then((_) {}, onError: (_) {}));
    }
  }

  void _failAndClearSession(String message) {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _wsEpoch++;
    sessionId = null;
    _closeActiveWs();
    _fail(message);
  }

  void _onWsDropped(int epoch) {
    if (_disposed || epoch != _wsEpoch) return;
    if (status == TerminalSessionStatus.exited ||
        status == TerminalSessionStatus.error) {
      return;
    }
    if (reconnectDelay == null) return;
    // Invalidate the dropped socket's epoch immediately so a paired
    // onError + onDone callback never schedules two attempts for one drop.
    final reconnectEpoch = ++_wsEpoch;
    _closeActiveWs();
    _scheduleNextReconnect(reconnectEpoch);
  }

  void _scheduleNextReconnect(int expectedEpoch) {
    if (_disposed || expectedEpoch != _wsEpoch) return;
    if (status == TerminalSessionStatus.exited ||
        status == TerminalSessionStatus.error) {
      return;
    }
    if (reconnectDelay == null) return;
    if (_reconnectAttempts >= reconnectMaxAttempts) {
      _failAndClearSession('终端连接已断开，重连次数已达上限，请点击重试重新启动会话');
      return;
    }
    final delay = _computeReconnectDelay(_reconnectAttempts);
    _reconnectAttempts++;
    status = TerminalSessionStatus.reconnecting;
    notifyListeners();
    _reconnectTimer?.cancel();
    final timerFactory = reconnectTimerFactory ?? Timer.new;
    _reconnectTimer = timerFactory(delay, () {
      unawaited(_attemptReconnect(expectedEpoch));
    });
  }

  Future<void> _attemptReconnect(int expectedEpoch) async {
    if (_disposed || expectedEpoch != _wsEpoch) return;
    if (status == TerminalSessionStatus.exited ||
        status == TerminalSessionStatus.error) {
      return;
    }
    final sid = sessionId;
    if (sid == null) {
      _failAndClearSession('终端会话已失效，请点击重试重新启动会话');
      return;
    }
    TerminalRepository repo;
    try {
      repo = _repository();
    } catch (_) {
      _failAndClearSession('尚未连接到 Hub，请点击重试重新启动会话');
      return;
    }
    List<TerminalSessionView> sessions;
    try {
      sessions = await repo.listTerminalSessions();
    } on SuperAgentApiException catch (e) {
      if (_disposed || expectedEpoch != _wsEpoch) return;
      if (e.status == 404) {
        _failAndClearSession('终端会话已过期或不存在，请点击重试重新启动会话');
        return;
      }
      _scheduleNextReconnect(expectedEpoch);
      return;
    } catch (_) {
      if (_disposed || expectedEpoch != _wsEpoch) return;
      _scheduleNextReconnect(expectedEpoch);
      return;
    }
    if (_disposed || expectedEpoch != _wsEpoch) return;
    if (status == TerminalSessionStatus.exited ||
        status == TerminalSessionStatus.error) {
      return;
    }
    final exists = sessions.any((s) => s.sessionId == sid);
    if (!exists) {
      _failAndClearSession('终端会话已过期或已结束，请点击重试重新启动会话');
      return;
    }
    _openWs(repo, sid);
  }

  void _fail(String message) {
    if (_disposed) return;
    status = TerminalSessionStatus.error;
    errorMessage = message;
    notifyListeners();
  }

  Future<void> _teardown({required bool deleteRemote}) async {
    _resizeDebounce?.cancel();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _wsEpoch++;
    if (deleteRemote) {
      final sid = sessionId;
      sessionId = null;
      if (sid != null) {
        final repo = _connectedRepo;
        if (repo != null) {
          unawaited(
            repo.deleteTerminalSession(sid).then((_) {}, onError: (_) {}),
          );
        }
      }
    }
    _closeActiveWs();
  }

  Future<void> disposeSession() async {
    if (_disposed) return;
    _disposed = true;
    await _teardown(deleteRemote: true);
    adapter.onOutput = null;
    adapter.onResize = null;
    adapter.onTitleChanged = null;
    adapter.onBell = null;
    adapter.dispose();
    super.dispose();
  }
}

/// Owns one [TerminalTabSession] per dock terminal tab, keyed by tab id, so
/// collapsing the panel or switching sections never kills the shell.
class TerminalSessionRegistry {
  final ConnectionSessionPort connection;
  final TerminalEmulatorAdapter Function()? adapterFactory;
  final Duration? reconnectDelay;
  final Duration reconnectMaxDelay;
  final int reconnectMaxAttempts;
  final double Function()? reconnectRandom;
  final TerminalReconnectTimerFactory? reconnectTimerFactory;
  final Map<String, TerminalTabSession> _sessions = {};

  TerminalSessionRegistry({
    required this.connection,
    this.adapterFactory,
    this.reconnectDelay,
    this.reconnectMaxDelay = AppDefaults.defaultTerminalReconnectMaxDelay,
    this.reconnectMaxAttempts = AppDefaults.defaultTerminalReconnectMaxAttempts,
    this.reconnectRandom,
    this.reconnectTimerFactory,
  });

  TerminalTabSession sessionFor({
    required String tabId,
    String? cwd,
    String? projectName,
    void Function(String title)? onTitleChanged,
  }) {
    final existing = _sessions[tabId];
    if (existing != null) return existing;
    final session = TerminalTabSession(
      tabId: tabId,
      cwd: cwd ?? '~',
      projectName: projectName,
      repository: () {
        final repo = connection.currentSession.repositories?.terminal;
        if (repo == null) throw StateError('not connected');
        return repo;
      },
      adapter: (adapterFactory ?? createTerminalEmulatorAdapter)(),
      reconnectDelay: reconnectDelay,
      reconnectMaxDelay: reconnectMaxDelay,
      reconnectMaxAttempts: reconnectMaxAttempts,
      reconnectRandom: reconnectRandom,
      reconnectTimerFactory: reconnectTimerFactory,
      onTitleChanged: onTitleChanged,
    );
    _sessions[tabId] = session;
    return session;
  }

  void disposeTabById(String tabId) {
    final session = _sessions.remove(tabId);
    if (session != null) {
      unawaited(session.disposeSession());
    }
  }

  void disposeAllByIds(Iterable<String> tabIds) {
    for (final id in tabIds) {
      disposeTabById(id);
    }
  }

  void dispose() {
    for (final session in _sessions.values.toList()) {
      unawaited(session.disposeSession());
    }
    _sessions.clear();
  }
}
