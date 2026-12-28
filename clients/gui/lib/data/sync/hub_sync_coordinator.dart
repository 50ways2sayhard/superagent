import 'dart:async';

import '../../core/models/hub_models.dart';
import 'connection_session_port.dart';

/// Unified synchronization coordinator for domain BLoCs/Cubits.
///
/// Consolidates:
/// - `syncGeneration` tracking & disconnect reset (replacing `ConnectionFollower`)
/// - Remote WS `hub.changed` + local `emitLocalChange` filtering
/// - Coalesced refresh execution (at most one in-flight + one trailing rerun)
/// - Adaptive, non-overlapping, lifecycle-aware polling [Timer] (off when
///   [pollInterval] is null)
class HubSyncCoordinator {
  /// Default multiplier applied to [pollInterval] when the WebSocket is
  /// connected and no explicit [connectedPollInterval] is provided.
  static const int defaultConnectedPollMultiplier = 5;

  final ConnectionSessionPort sessionPort;
  final void Function(HubConnectionSession session, {required bool fresh})
  onSync;
  final void Function() onReset;
  final bool Function(HubChangeEvent event)? changeFilter;
  final void Function(HubChangeEvent event, HubConnectionSession session)?
  onChange;
  final Future<void> Function(HubConnectionSession session)? onRefresh;
  final FutureOr<void> Function(HubConnectionSession session)? onPoll;

  /// Fast fallback poll interval used when the WebSocket is disconnected;
  /// null disables periodic polling completely.
  final Duration? pollInterval;

  /// Relaxed catch-up poll interval used when the WebSocket is connected;
  /// defaults to `pollInterval * defaultConnectedPollMultiplier` when omitted.
  final Duration? connectedPollInterval;
  final bool autoRefreshOnChange;

  StreamSubscription<HubConnectionSession>? _sessionSub;
  StreamSubscription<HubChangeEvent>? _remoteChangesSub;
  StreamSubscription<HubChangeEvent>? _localChangesSub;
  Stream<HubChangeEvent>? _boundRemoteStream;
  Timer? _pollTimer;
  Duration? _scheduledPollInterval;

  int? _syncedGeneration;
  bool _wasForeground = true;
  bool _refreshInFlight = false;
  bool _refreshQueued = false;
  bool _pollInFlight = false;
  bool _pollQueued = false;
  bool _disposed = false;

  HubSyncCoordinator({
    required this.sessionPort,
    required this.onSync,
    required this.onReset,
    this.changeFilter,
    this.onChange,
    this.onRefresh,
    this.onPoll,
    this.pollInterval,
    this.connectedPollInterval,
    this.autoRefreshOnChange = true,
  }) {
    _wasForeground = sessionPort.currentSession.isForeground;
    _sessionSub = sessionPort.sessionStream.listen(_follow);
    _localChangesSub = sessionPort.localChanges.listen(_handleChangeEvent);
    _follow(sessionPort.currentSession);
  }

  void _follow(HubConnectionSession session) {
    if (_disposed) return;
    final prevForeground = _wasForeground;
    _wasForeground = session.isForeground;

    if (session.isConnected) {
      _bindRemoteChanges(session.hubChanges);
      if (_syncedGeneration != session.syncGeneration) {
        final fresh = _syncedGeneration == null;
        _syncedGeneration = session.syncGeneration;
        onSync(session, fresh: fresh);
      }
      if (!session.isForeground) {
        _pollQueued = false;
        _cancelPollTimer();
      } else if (!prevForeground) {
        if (pollInterval != null && onPoll != null) {
          unawaited(_executePoll());
        }
      } else {
        _ensurePollTimer(session);
      }
    } else if (_syncedGeneration != null) {
      _syncedGeneration = null;
      _refreshQueued = false;
      _pollQueued = false;
      _unbindRemoteChanges();
      _cancelPollTimer();
      onReset();
    } else {
      _pollQueued = false;
      _unbindRemoteChanges();
      _cancelPollTimer();
    }
  }

  void _bindRemoteChanges(Stream<HubChangeEvent>? stream) {
    if (identical(_boundRemoteStream, stream)) return;
    _unbindRemoteChanges();
    _boundRemoteStream = stream;
    if (stream != null) {
      _remoteChangesSub = stream.listen(_handleChangeEvent);
    }
  }

  void _unbindRemoteChanges() {
    _boundRemoteStream = null;
    final sub = _remoteChangesSub;
    _remoteChangesSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
  }

  void _handleChangeEvent(HubChangeEvent event) {
    if (_disposed) return;
    final session = sessionPort.currentSession;
    if (!session.isConnected) return;
    if (changeFilter != null && !changeFilter!(event)) return;
    onChange?.call(event, session);
    if (autoRefreshOnChange && onRefresh != null) {
      unawaited(requestCoalescedRefresh());
    }
  }

  /// Triggers [onRefresh] with coalescing: if a refresh is already running,
  /// queues at most one trailing rerun after it completes.
  Future<void> requestCoalescedRefresh() async {
    final refreshFn = onRefresh;
    if (_disposed || refreshFn == null) return;
    if (_refreshInFlight) {
      _refreshQueued = true;
      return;
    }
    _refreshInFlight = true;
    try {
      while (!_disposed) {
        _refreshQueued = false;
        final session = sessionPort.currentSession;
        if (!session.isConnected) break;
        await refreshFn(session);
        if (!_refreshQueued) break;
      }
    } finally {
      _refreshInFlight = false;
    }
  }

  Duration? _effectivePollInterval(HubConnectionSession session) {
    final fallback = pollInterval;
    if (fallback == null) return null;
    if (session.isWebSocketConnected) {
      return connectedPollInterval ??
          (fallback * defaultConnectedPollMultiplier);
    }
    return fallback;
  }

  void _ensurePollTimer(HubConnectionSession session) {
    if (_disposed ||
        _pollInFlight ||
        !session.isConnected ||
        !session.isForeground) {
      return;
    }
    final interval = _effectivePollInterval(session);
    if (interval == null || onPoll == null) {
      _cancelPollTimer();
      return;
    }
    if (_pollTimer != null && _scheduledPollInterval == interval) return;
    _cancelPollTimer();
    _scheduledPollInterval = interval;
    _pollTimer = Timer(interval, () {
      _pollTimer = null;
      _scheduledPollInterval = null;
      if (_disposed) return;
      final current = sessionPort.currentSession;
      if (!current.isConnected || !current.isForeground) return;
      unawaited(_executePoll());
    });
  }

  Future<void> _executePoll() async {
    final pollFn = onPoll;
    if (_disposed || pollFn == null || pollInterval == null) return;
    if (_pollInFlight) {
      _pollQueued = true;
      return;
    }
    _cancelPollTimer();
    _pollInFlight = true;
    try {
      while (!_disposed) {
        _pollQueued = false;
        final session = sessionPort.currentSession;
        if (!session.isConnected || !session.isForeground) break;
        try {
          await pollFn(session);
        } catch (_) {
          // Keep polling alive even if a single poll fails unexpectedly.
        }
        if (!_pollQueued) break;
      }
    } finally {
      _pollInFlight = false;
      if (!_disposed) {
        final latest = sessionPort.currentSession;
        if (latest.isConnected && latest.isForeground) {
          _ensurePollTimer(latest);
        }
      }
    }
  }

  void _cancelPollTimer() {
    _pollTimer?.cancel();
    _pollTimer = null;
    _scheduledPollInterval = null;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _pollQueued = false;
    _cancelPollTimer();
    _boundRemoteStream = null;
    await _sessionSub?.cancel();
    _sessionSub = null;
    await _remoteChangesSub?.cancel();
    _remoteChangesSub = null;
    await _localChangesSub?.cancel();
    _localChangesSub = null;
  }
}
