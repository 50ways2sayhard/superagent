import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../data/repositories/preview_repository.dart';
import '../../../data/sync/connection_session_port.dart';
import '../../../data/sync/hub_sync_coordinator.dart';

enum PreviewViewportPreset {
  desktop('桌面', null, 1280, 800),
  tablet('平板', 768, 768, 1024),
  mobile('手机', 390, 390, 844);

  final String label;
  final double? maxWidth;
  final int verifyWidth;
  final int verifyHeight;

  const PreviewViewportPreset(
    this.label,
    this.maxWidth,
    this.verifyWidth,
    this.verifyHeight,
  );
}

/// Deterministic top-level lifecycle phase for the Preview workspace.
enum PreviewLoadStatus { unconfigured, loading, ready, error }

/// Transport mode currently feeding the Server Logs pane.
enum PreviewLogTransportMode { idle, streaming, polling }

/// Identifies which operation triggered a [PreviewFailure] so the UI can offer
/// targeted retry recovery.
enum PreviewFailureSource {
  load,
  detect,
  saveConfig,
  autoVerify,
  startServer,
  stopServer,
  restartServer,
  verify,
  navigation,
}

/// Outcome of a start/restart server request so the UI can prompt for
/// explicit confirmation when the Hub responds with `CONFIRMATION_REQUIRED`.
enum PreviewServerActionOutcome { succeeded, confirmationRequired, failed }

class PreviewFailure extends Equatable {
  final String message;
  final PreviewFailureSource source;
  final String? targetServer;
  final bool retryable;

  const PreviewFailure({
    required this.message,
    required this.source,
    this.targetServer,
    this.retryable = true,
  });

  @override
  List<Object?> get props => [message, source, targetServer, retryable];
}

class PreviewState extends Equatable {
  static const Set<String> defaultStreamFilters = {'stdout', 'stderr'};

  final String? projectName;
  final String? rootPath;
  final PreviewLoadStatus status;
  final Map<String, String> busyActions;
  final PreviewFailure? failure;
  final PreviewMountMode mountMode;
  final WorkspacePreviewStateView? workspace;
  final List<PreviewLogEntryView> logs;
  final int lastLogSeq;
  final String? logServerFilter;
  final Set<String> logStreamFilters;
  final PreviewLogTransportMode logTransportMode;
  final String currentUrl;
  final List<String> history;
  final int historyIndex;
  final int reloadSeq;
  final PreviewViewportPreset viewport;
  final bool logsOpen;
  final List<PreviewLogEntryView>? _filteredLogs;

  const PreviewState({
    this.projectName,
    this.rootPath,
    this.status = PreviewLoadStatus.unconfigured,
    this.busyActions = const {},
    this.failure,
    this.mountMode = PreviewMountMode.fallback,
    this.workspace,
    this.logs = const [],
    this.lastLogSeq = 0,
    this.logServerFilter,
    this.logStreamFilters = defaultStreamFilters,
    this.logTransportMode = PreviewLogTransportMode.idle,
    this.currentUrl = '',
    this.history = const [],
    this.historyIndex = -1,
    this.reloadSeq = 0,
    this.viewport = PreviewViewportPreset.desktop,
    this.logsOpen = false,
  }) : _filteredLogs = null;

  const PreviewState._(
    this._filteredLogs, {
    this.projectName,
    this.rootPath,
    required this.status,
    required this.busyActions,
    this.failure,
    required this.mountMode,
    this.workspace,
    required this.logs,
    required this.lastLogSeq,
    this.logServerFilter,
    required this.logStreamFilters,
    required this.logTransportMode,
    required this.currentUrl,
    required this.history,
    required this.historyIndex,
    required this.reloadSeq,
    required this.viewport,
    required this.logsOpen,
  });

  bool get isUnconfigured => status == PreviewLoadStatus.unconfigured;
  bool get isLoading => status == PreviewLoadStatus.loading;
  bool get isReady => status == PreviewLoadStatus.ready;
  bool get isError => status == PreviewLoadStatus.error;

  bool get hasWorkspaceContext =>
      (projectName != null && projectName!.trim().isNotEmpty) ||
      (rootPath != null && rootPath!.trim().isNotEmpty);

  bool get isAnyActionBusy => busyActions.isNotEmpty;
  bool isActionBusy(String key) => busyActions.containsKey(key);
  bool isServerBusy(String serverName) =>
      busyActions.containsKey(PreviewCubit.serverActionKey(serverName));
  String? serverBusyLabel(String serverName) =>
      busyActions[PreviewCubit.serverActionKey(serverName)];
  String? get primaryBusyLabel =>
      busyActions.isEmpty ? null : busyActions.values.first;

  bool get canGoBack => historyIndex > 0;
  bool get canGoForward =>
      historyIndex >= 0 && historyIndex < history.length - 1;

  List<PreviewServerStateView> get servers => workspace?.servers ?? const [];
  int get runningServerCount => workspace?.runningCount ?? 0;
  bool get autoVerify => workspace?.autoVerify ?? true;
  PreviewVerificationStateView get verification =>
      workspace?.verification ?? const PreviewVerificationStateView();

  PreviewServerStateView? get activeServer {
    final list = servers;
    if (list.isEmpty) return null;
    if (currentUrl.isNotEmpty) {
      final curUri = Uri.tryParse(currentUrl);
      if (curUri != null) {
        for (final s in list) {
          final sUri = Uri.tryParse(s.url);
          if (sUri != null && sUri.port == curUri.port) {
            return s;
          }
        }
      }
    }
    for (final s in list) {
      if (s.isRunning) return s;
    }
    return list.first;
  }

  static bool _sameStringSet(Set<String> a, Set<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final value in a) {
      if (!b.contains(value)) return false;
    }
    return true;
  }

  static List<PreviewLogEntryView> _computeFilteredLogs({
    required List<PreviewLogEntryView> logs,
    required String? logServerFilter,
    required Set<String> logStreamFilters,
  }) {
    if (logs.isEmpty) return const [];
    final hasServerFilter =
        logServerFilter != null && logServerFilter.isNotEmpty;
    final showAllStreams =
        logStreamFilters.contains('stdout') &&
        logStreamFilters.contains('stderr');
    if (!hasServerFilter && showAllStreams) {
      return logs;
    }
    if (logStreamFilters.isEmpty) {
      return const [];
    }
    return [
      for (final entry in logs)
        if ((!hasServerFilter || entry.server == logServerFilter) &&
            (showAllStreams || logStreamFilters.contains(entry.stream)))
          entry,
    ];
  }

  List<PreviewLogEntryView> get filteredLogs =>
      _filteredLogs ??
      _computeFilteredLogs(
        logs: logs,
        logServerFilter: logServerFilter,
        logStreamFilters: logStreamFilters,
      );

  PreviewState copyWith({
    String? projectName,
    bool clearProjectName = false,
    String? rootPath,
    bool clearRootPath = false,
    PreviewLoadStatus? status,
    Map<String, String>? busyActions,
    PreviewFailure? failure,
    bool clearFailure = false,
    PreviewMountMode? mountMode,
    WorkspacePreviewStateView? workspace,
    bool clearWorkspace = false,
    List<PreviewLogEntryView>? logs,
    int? lastLogSeq,
    String? logServerFilter,
    bool clearLogServerFilter = false,
    Set<String>? logStreamFilters,
    PreviewLogTransportMode? logTransportMode,
    String? currentUrl,
    List<String>? history,
    int? historyIndex,
    int? reloadSeq,
    PreviewViewportPreset? viewport,
    bool? logsOpen,
  }) {
    final nextLogs = logs ?? this.logs;
    final nextServerFilter = clearLogServerFilter
        ? null
        : (logServerFilter ?? this.logServerFilter);
    final nextStreamFilters = logStreamFilters ?? this.logStreamFilters;
    final filterInputsChanged =
        !identical(nextLogs, this.logs) ||
        nextServerFilter != this.logServerFilter ||
        !_sameStringSet(nextStreamFilters, this.logStreamFilters);
    final nextFilteredLogs = filterInputsChanged
        ? _computeFilteredLogs(
            logs: nextLogs,
            logServerFilter: nextServerFilter,
            logStreamFilters: nextStreamFilters,
          )
        : (_filteredLogs ??
              _computeFilteredLogs(
                logs: nextLogs,
                logServerFilter: nextServerFilter,
                logStreamFilters: nextStreamFilters,
              ));

    return PreviewState._(
      nextFilteredLogs,
      projectName: clearProjectName ? null : (projectName ?? this.projectName),
      rootPath: clearRootPath ? null : (rootPath ?? this.rootPath),
      status: status ?? this.status,
      busyActions: busyActions ?? this.busyActions,
      failure: clearFailure ? null : (failure ?? this.failure),
      mountMode: mountMode ?? this.mountMode,
      workspace: clearWorkspace ? null : (workspace ?? this.workspace),
      logs: nextLogs,
      lastLogSeq: lastLogSeq ?? this.lastLogSeq,
      logServerFilter: nextServerFilter,
      logStreamFilters: nextStreamFilters,
      logTransportMode: logTransportMode ?? this.logTransportMode,
      currentUrl: currentUrl ?? this.currentUrl,
      history: history ?? this.history,
      historyIndex: historyIndex ?? this.historyIndex,
      reloadSeq: reloadSeq ?? this.reloadSeq,
      viewport: viewport ?? this.viewport,
      logsOpen: logsOpen ?? this.logsOpen,
    );
  }

  @override
  List<Object?> get props => [
    projectName,
    rootPath,
    status,
    busyActions,
    failure,
    mountMode,
    workspace,
    logs,
    lastLogSeq,
    logServerFilter,
    logStreamFilters,
    logTransportMode,
    currentUrl,
    history,
    historyIndex,
    reloadSeq,
    viewport,
    logsOpen,
  ];
}

class PreviewCubit extends Cubit<PreviewState> {
  static const int _maxLogs = 500;
  static const Duration _logBurstCoalesceDelay = Duration(milliseconds: 50);
  static const Duration defaultLogPollFallbackInterval = Duration(seconds: 2);

  static const String actionDetect = 'detect';
  static const String actionSaveConfig = 'saveConfig';
  static const String actionAutoVerify = 'autoVerify';
  static const String actionVerify = 'verify';
  static String serverActionKey(String server) => 'server:$server';

  static int _nextSubscriptionTokenSeq = 0;
  static String _allocateSubscriptionToken() =>
      'preview-sub-${++_nextSubscriptionTokenSeq}';

  final ConnectionSessionPort _connection;
  final Duration logPollFallbackInterval;
  late final HubSyncCoordinator _sync;
  StreamSubscription<HubConnectionSession>? _sessionSub;
  StreamSubscription<PreviewLogStreamEvent>? _previewLogsSub;
  Timer? _logPollTimer;
  Timer? _logFlushTimer;
  final List<PreviewLogEntryView> _pendingStreamLogs = [];
  int _refreshEpoch = 0;
  int _logTransportEpoch = 0;
  bool _wasWsConnected = false;
  bool _wsLogSubscribed = false;
  bool _wsSubscribeDesired = false;
  String? _wsSubscriptionToken;
  bool _tabActive;
  bool _manualLoopbackPreferred = false;

  // Saved parameters for retryLastFailure().
  LaunchConfigView? _lastFailedConfig;
  bool _lastFailedAutoVerify = true;
  bool _lastFailedStartConfirmed = false;
  bool _lastFailedRestartConfirmed = false;

  PreviewCubit({
    required ConnectionSessionPort connection,
    String? projectName,
    String? rootPath,
    String? initialUrl,
    bool isActive = true,
    this.logPollFallbackInterval = defaultLogPollFallbackInterval,
  }) : _connection = connection,
       _tabActive = isActive,
       super(
         _initialState(
           projectName: projectName,
           rootPath: rootPath,
           initialUrl: initialUrl,
         ),
       ) {
    _manualLoopbackPreferred =
        initialUrl != null && isLoopbackPreviewUrl(initialUrl);
    _wasWsConnected = connection.currentSession.isWebSocketConnected;
    _sessionSub = connection.sessionStream.listen(_handleSessionChange);
    _sync = HubSyncCoordinator(
      sessionPort: connection,
      changeFilter: (event) => event.kind == 'preview',
      onSync: (session, {required bool fresh}) {
        unawaited(refresh());
      },
      onRefresh: (_) => refresh(silent: true),
      onReset: () {
        unawaited(_teardownLogTransport(notifyServer: false));
        emit(
          state.copyWith(
            clearWorkspace: true,
            status: state.hasWorkspaceContext
                ? PreviewLoadStatus.loading
                : PreviewLoadStatus.unconfigured,
            busyActions: const {},
            clearFailure: true,
            mountMode: _resolveMountMode(
              url: state.currentUrl,
              workspace: null,
              manualPreferred: _manualLoopbackPreferred,
            ),
            logs: const [],
            lastLogSeq: 0,
            logTransportMode: PreviewLogTransportMode.idle,
          ),
        );
      },
    );
  }

  static PreviewState _initialState({
    String? projectName,
    String? rootPath,
    String? initialUrl,
  }) {
    final hasWorkspace =
        (projectName != null && projectName.trim().isNotEmpty) ||
        (rootPath != null && rootPath.trim().isNotEmpty);
    final validInitialUrl =
        initialUrl != null && isLoopbackPreviewUrl(initialUrl)
        ? initialUrl.trim()
        : '';
    return PreviewState(
      projectName: projectName,
      rootPath: rootPath,
      status: hasWorkspace
          ? PreviewLoadStatus.loading
          : PreviewLoadStatus.unconfigured,
      mountMode: validInitialUrl.isNotEmpty
          ? PreviewMountMode.manualLoopback
          : PreviewMountMode.fallback,
      currentUrl: validInitialUrl,
      history: validInitialUrl.isNotEmpty ? [validInitialUrl] : const [],
      historyIndex: validInitialUrl.isNotEmpty ? 0 : -1,
    );
  }

  PreviewRepository? get _repo =>
      _connection.currentSession.repositories?.preview;

  static PreviewMountMode _resolveMountMode({
    required String url,
    required WorkspacePreviewStateView? workspace,
    required bool manualPreferred,
  }) {
    if (!isLoopbackPreviewUrl(url)) {
      return PreviewMountMode.fallback;
    }
    final curUri = Uri.tryParse(url);
    if (curUri != null && workspace != null) {
      for (final s in workspace.servers) {
        final sUri = Uri.tryParse(s.url);
        if (sUri != null && sUri.port == curUri.port && s.isRunning) {
          return PreviewMountMode.managedServer;
        }
      }
    }
    if (manualPreferred) {
      return PreviewMountMode.manualLoopback;
    }
    return PreviewMountMode.fallback;
  }

  void _handleSessionChange(HubConnectionSession session) {
    if (isClosed) return;
    final prevWs = _wasWsConnected;
    _wasWsConnected = session.isWebSocketConnected;
    if (!session.isConnected) return;
    if (prevWs && !session.isWebSocketConnected) {
      _wsLogSubscribed = false;
      _wsSubscriptionToken = null;
    }
    if (!_tabActive || !state.logsOpen) return;
    if (!prevWs && session.isWebSocketConnected) {
      // WebSocket reconnected: re-subscribe and backfill missed log lines.
      unawaited(_syncLogTransport(forceResubscribe: true, backfill: true));
    } else if (prevWs && !session.isWebSocketConnected) {
      // WebSocket dropped: fall back smoothly to polling.
      unawaited(_syncLogTransport(backfill: false));
    }
  }

  void _setBusy(String key, String label) {
    if (isClosed) return;
    final next = Map<String, String>.from(state.busyActions)..[key] = label;
    emit(state.copyWith(busyActions: next, clearFailure: true));
  }

  void _clearBusy(String key) {
    if (isClosed) return;
    if (!state.busyActions.containsKey(key)) return;
    final next = Map<String, String>.from(state.busyActions)..remove(key);
    emit(state.copyWith(busyActions: next));
  }

  void _emitActionFailure(
    String busyKey,
    Object error, {
    required PreviewFailureSource source,
    String? targetServer,
    bool retryable = true,
  }) {
    if (isClosed) return;
    final nextBusy = Map<String, String>.from(state.busyActions)
      ..remove(busyKey);
    emit(
      state.copyWith(
        busyActions: nextBusy,
        failure: PreviewFailure(
          message: formatHubError(error),
          source: source,
          targetServer: targetServer,
          retryable: retryable,
        ),
      ),
    );
  }

  void dismissFailure() {
    if (state.failure == null && state.status != PreviewLoadStatus.error) {
      return;
    }
    final nextStatus = state.status == PreviewLoadStatus.error
        ? (state.hasWorkspaceContext
              ? PreviewLoadStatus.ready
              : PreviewLoadStatus.unconfigured)
        : state.status;
    emit(state.copyWith(status: nextStatus, clearFailure: true));
  }

  Future<void> retryLastFailure() async {
    final failure = state.failure;
    if (failure == null || !failure.retryable) return;
    switch (failure.source) {
      case PreviewFailureSource.load:
        await refresh();
      case PreviewFailureSource.detect:
        await detectServers();
      case PreviewFailureSource.saveConfig:
        if (_lastFailedConfig != null) {
          await saveConfig(_lastFailedConfig!, confirmed: true);
        }
      case PreviewFailureSource.autoVerify:
        await setAutoVerify(_lastFailedAutoVerify);
      case PreviewFailureSource.startServer:
        if (failure.targetServer != null) {
          await startServer(
            failure.targetServer!,
            confirmed: _lastFailedStartConfirmed,
          );
        }
      case PreviewFailureSource.stopServer:
        if (failure.targetServer != null) {
          await stopServer(failure.targetServer!);
        }
      case PreviewFailureSource.restartServer:
        if (failure.targetServer != null) {
          await restartServer(
            failure.targetServer!,
            confirmed: _lastFailedRestartConfirmed,
          );
        }
      case PreviewFailureSource.verify:
        await verifyNow();
      case PreviewFailureSource.navigation:
        dismissFailure();
    }
  }

  void updateWorkspace({
    String? projectName,
    String? rootPath,
    String? targetUrl,
  }) {
    final nextProject = projectName;
    final nextRoot = rootPath;
    final workspaceChanged =
        nextProject != state.projectName || nextRoot != state.rootPath;
    if (workspaceChanged) {
      final hasContext =
          (nextProject != null && nextProject.trim().isNotEmpty) ||
          (nextRoot != null && nextRoot.trim().isNotEmpty);
      unawaited(_teardownLogTransport(notifyServer: true));
      emit(
        state.copyWith(
          projectName: nextProject,
          clearProjectName: nextProject == null,
          rootPath: nextRoot,
          clearRootPath: nextRoot == null,
          clearWorkspace: true,
          status: hasContext
              ? PreviewLoadStatus.loading
              : PreviewLoadStatus.unconfigured,
          logs: const [],
          lastLogSeq: 0,
          clearLogServerFilter: true,
          logTransportMode: PreviewLogTransportMode.idle,
          clearFailure: true,
          mountMode: _resolveMountMode(
            url: state.currentUrl,
            workspace: null,
            manualPreferred: _manualLoopbackPreferred,
          ),
        ),
      );
      if (hasContext) {
        unawaited(refresh());
      }
    }
    if (targetUrl != null && isLoopbackPreviewUrl(targetUrl)) {
      navigateToUrl(targetUrl);
    }
  }

  Future<void> refresh({bool silent = false}) async {
    final repo = _repo;
    if (!state.hasWorkspaceContext) {
      if (!isClosed && state.status != PreviewLoadStatus.unconfigured) {
        emit(
          state.copyWith(
            status: PreviewLoadStatus.unconfigured,
            clearWorkspace: true,
            clearFailure: true,
          ),
        );
      }
      return;
    }
    if (repo == null) return;
    final epoch = ++_refreshEpoch;
    if (!silent) {
      emit(
        state.copyWith(status: PreviewLoadStatus.loading, clearFailure: true),
      );
    }
    try {
      final ws = await repo.state(
        project: state.projectName,
        path: state.rootPath,
      );
      if (isClosed || epoch != _refreshEpoch) return;
      var nextUrl = state.currentUrl;
      var nextHistory = state.history;
      var nextHistoryIndex = state.historyIndex;
      if (nextUrl.isEmpty && ws.servers.isNotEmpty) {
        final preferred = ws.servers.firstWhere(
          (s) => s.isRunning,
          orElse: () => ws.servers.first,
        );
        if (isLoopbackPreviewUrl(preferred.url)) {
          nextUrl = preferred.url;
          nextHistory = [nextUrl];
          nextHistoryIndex = 0;
          _manualLoopbackPreferred = false;
        }
      }
      final nextMountMode = _resolveMountMode(
        url: nextUrl,
        workspace: ws,
        manualPreferred: _manualLoopbackPreferred,
      );
      emit(
        state.copyWith(
          status: PreviewLoadStatus.ready,
          workspace: ws,
          currentUrl: nextUrl,
          history: nextHistory,
          historyIndex: nextHistoryIndex,
          mountMode: nextMountMode,
          clearFailure: true,
        ),
      );
      unawaited(_syncLogTransport(backfill: state.logsOpen));
    } catch (e) {
      if (isClosed || epoch != _refreshEpoch) return;
      emit(
        state.copyWith(
          status: state.workspace == null
              ? PreviewLoadStatus.error
              : PreviewLoadStatus.ready,
          failure: PreviewFailure(
            message: formatHubError(e),
            source: PreviewFailureSource.load,
          ),
        ),
      );
    }
  }

  Future<PreviewDetectResultView?> detectServers() async {
    final repo = _repo;
    if (repo == null || !state.hasWorkspaceContext) return null;
    _setBusy(actionDetect, '检测服务…');
    try {
      final detected = await repo.detect(
        project: state.projectName,
        path: state.rootPath,
      );
      _clearBusy(actionDetect);
      return detected;
    } catch (e) {
      _emitActionFailure(actionDetect, e, source: PreviewFailureSource.detect);
      return null;
    }
  }

  Future<bool> saveConfig(
    LaunchConfigView config, {
    required bool confirmed,
  }) async {
    final repo = _repo;
    if (repo == null || !state.hasWorkspaceContext) return false;
    _lastFailedConfig = config;
    _setBusy(actionSaveConfig, '保存配置…');
    try {
      final ws = await repo.saveConfig(
        project: state.projectName,
        path: state.rootPath,
        config: config,
        confirmed: confirmed,
      );
      if (isClosed) return false;
      var nextUrl = state.currentUrl;
      var nextHistory = state.history;
      var nextHistoryIndex = state.historyIndex;
      if (nextUrl.isEmpty && ws.servers.isNotEmpty) {
        nextUrl = ws.servers.first.url;
        nextHistory = [nextUrl];
        nextHistoryIndex = 0;
        _manualLoopbackPreferred = false;
      }
      final nextBusy = Map<String, String>.from(state.busyActions)
        ..remove(actionSaveConfig);
      emit(
        state.copyWith(
          status: PreviewLoadStatus.ready,
          workspace: ws,
          currentUrl: nextUrl,
          history: nextHistory,
          historyIndex: nextHistoryIndex,
          mountMode: _resolveMountMode(
            url: nextUrl,
            workspace: ws,
            manualPreferred: _manualLoopbackPreferred,
          ),
          busyActions: nextBusy,
          clearFailure: true,
        ),
      );
      return true;
    } catch (e) {
      _emitActionFailure(
        actionSaveConfig,
        e,
        source: PreviewFailureSource.saveConfig,
      );
      return false;
    }
  }

  Future<void> setAutoVerify(bool enabled) async {
    final repo = _repo;
    if (repo == null || !state.hasWorkspaceContext) return;
    _lastFailedAutoVerify = enabled;
    _setBusy(actionAutoVerify, '更新配置…');
    try {
      final ws = await repo.setAutoVerify(
        project: state.projectName,
        path: state.rootPath,
        enabled: enabled,
      );
      if (!isClosed) {
        final nextBusy = Map<String, String>.from(state.busyActions)
          ..remove(actionAutoVerify);
        emit(
          state.copyWith(
            workspace: ws,
            busyActions: nextBusy,
            clearFailure: true,
          ),
        );
      }
    } catch (e) {
      _emitActionFailure(
        actionAutoVerify,
        e,
        source: PreviewFailureSource.autoVerify,
      );
    }
  }

  bool _isConfirmationRequiredError(Object error) {
    return error is SuperAgentApiException &&
        error.details?['code']?.toString().trim() == 'CONFIRMATION_REQUIRED';
  }

  Future<PreviewServerActionOutcome> startServer(
    String server, {
    bool confirmed = false,
  }) async {
    final repo = _repo;
    if (repo == null || !state.hasWorkspaceContext) {
      return PreviewServerActionOutcome.failed;
    }
    final key = serverActionKey(server);
    _lastFailedStartConfirmed = confirmed;
    _setBusy(key, '启动 $server…');
    try {
      final ws = await repo.startServer(
        project: state.projectName,
        path: state.rootPath,
        server: server,
        confirmed: confirmed,
      );
      if (isClosed) return PreviewServerActionOutcome.failed;
      final started = ws.servers.where((s) => s.name == server).firstOrNull;
      var nextUrl = state.currentUrl;
      var nextHistory = state.history;
      var nextHistoryIndex = state.historyIndex;
      if (started != null && isLoopbackPreviewUrl(started.url)) {
        nextUrl = started.url;
        nextHistory = [...state.history, nextUrl];
        nextHistoryIndex = nextHistory.length - 1;
        _manualLoopbackPreferred = false;
      }
      final nextBusy = Map<String, String>.from(state.busyActions)..remove(key);
      emit(
        state.copyWith(
          status: PreviewLoadStatus.ready,
          workspace: ws,
          currentUrl: nextUrl,
          history: nextHistory,
          historyIndex: nextHistoryIndex,
          mountMode: _resolveMountMode(
            url: nextUrl,
            workspace: ws,
            manualPreferred: _manualLoopbackPreferred,
          ),
          reloadSeq: state.reloadSeq + 1,
          busyActions: nextBusy,
          clearFailure: true,
        ),
      );
      unawaited(_syncLogTransport(backfill: state.logsOpen));
      return PreviewServerActionOutcome.succeeded;
    } catch (e) {
      if (!confirmed && _isConfirmationRequiredError(e)) {
        _clearBusy(key);
        return PreviewServerActionOutcome.confirmationRequired;
      }
      _emitActionFailure(
        key,
        e,
        source: PreviewFailureSource.startServer,
        targetServer: server,
      );
      return PreviewServerActionOutcome.failed;
    }
  }

  Future<void> stopServer(String server) async {
    final repo = _repo;
    if (repo == null || !state.hasWorkspaceContext) return;
    final key = serverActionKey(server);
    _setBusy(key, '停止 $server…');
    try {
      final ws = await repo.stopServer(
        project: state.projectName,
        path: state.rootPath,
        server: server,
      );
      if (!isClosed) {
        final nextBusy = Map<String, String>.from(state.busyActions)
          ..remove(key);
        emit(
          state.copyWith(
            workspace: ws,
            mountMode: _resolveMountMode(
              url: state.currentUrl,
              workspace: ws,
              manualPreferred: _manualLoopbackPreferred,
            ),
            busyActions: nextBusy,
            clearFailure: true,
          ),
        );
        unawaited(_syncLogTransport(backfill: state.logsOpen));
      }
    } catch (e) {
      _emitActionFailure(
        key,
        e,
        source: PreviewFailureSource.stopServer,
        targetServer: server,
      );
    }
  }

  Future<PreviewServerActionOutcome> restartServer(
    String server, {
    bool confirmed = false,
  }) async {
    final repo = _repo;
    if (repo == null || !state.hasWorkspaceContext) {
      return PreviewServerActionOutcome.failed;
    }
    final key = serverActionKey(server);
    _lastFailedRestartConfirmed = confirmed;
    _setBusy(key, '重启 $server…');
    try {
      final ws = await repo.restartServer(
        project: state.projectName,
        path: state.rootPath,
        server: server,
        confirmed: confirmed,
      );
      if (isClosed) return PreviewServerActionOutcome.failed;
      final nextBusy = Map<String, String>.from(state.busyActions)..remove(key);
      emit(
        state.copyWith(
          workspace: ws,
          mountMode: _resolveMountMode(
            url: state.currentUrl,
            workspace: ws,
            manualPreferred: _manualLoopbackPreferred,
          ),
          reloadSeq: state.reloadSeq + 1,
          busyActions: nextBusy,
          clearFailure: true,
        ),
      );
      unawaited(_syncLogTransport(backfill: state.logsOpen));
      return PreviewServerActionOutcome.succeeded;
    } catch (e) {
      if (!confirmed && _isConfirmationRequiredError(e)) {
        _clearBusy(key);
        return PreviewServerActionOutcome.confirmationRequired;
      }
      _emitActionFailure(
        key,
        e,
        source: PreviewFailureSource.restartServer,
        targetServer: server,
      );
      return PreviewServerActionOutcome.failed;
    }
  }

  Future<PreviewVerifyResultView?> verifyNow() async {
    final repo = _repo;
    if (repo == null || !state.hasWorkspaceContext) return null;
    _setBusy(actionVerify, '截图验证…');
    try {
      final result = await repo.verify(
        project: state.projectName,
        path: state.rootPath,
        mode: 'screenshot',
        server: state.activeServer?.name,
        url: isLoopbackPreviewUrl(state.currentUrl) ? state.currentUrl : null,
        viewportWidth: state.viewport.verifyWidth,
        viewportHeight: state.viewport.verifyHeight,
      );
      if (!isClosed) {
        _clearBusy(actionVerify);
        await refresh(silent: true);
      }
      return result;
    } catch (e) {
      _emitActionFailure(actionVerify, e, source: PreviewFailureSource.verify);
      return null;
    }
  }

  Future<void> fetchLogs() async {
    final repo = _repo;
    if (repo == null || !state.hasWorkspaceContext) return;
    try {
      final res = await repo.logs(
        project: state.projectName,
        path: state.rootPath,
        afterSeq: state.lastLogSeq > 0 ? state.lastLogSeq : null,
        limit: 200,
      );
      if (isClosed) return;
      if (res.entries.isEmpty) return;
      _appendLogs(res.entries, explicitNextSeq: res.nextSeq);
    } catch (_) {
      // Non-fatal background log poll / backfill.
    }
  }

  void _appendLogs(List<PreviewLogEntryView> incoming, {int? explicitNextSeq}) {
    if (isClosed || incoming.isEmpty) return;
    final seen = <int>{for (final e in state.logs) e.seq};
    final deduped = <PreviewLogEntryView>[];
    var maxSeq = state.lastLogSeq;
    for (final entry in incoming) {
      if (entry.seq > 0 && !seen.add(entry.seq)) continue;
      deduped.add(entry);
      if (entry.seq > maxSeq) maxSeq = entry.seq;
    }
    if (explicitNextSeq != null && explicitNextSeq > maxSeq) {
      maxSeq = explicitNextSeq;
    }
    if (deduped.isEmpty && maxSeq == state.lastLogSeq) return;
    final merged = [...state.logs, ...deduped];
    final trimmed = merged.length > _maxLogs
        ? merged.sublist(merged.length - _maxLogs)
        : merged;
    emit(state.copyWith(logs: trimmed, lastLogSeq: maxSeq));
  }

  void _enqueueStreamLog(PreviewLogStreamEvent event) {
    if (isClosed) return;
    final expectedRoot = state.workspace?.workspaceRoot;
    if (expectedRoot != null &&
        expectedRoot.isNotEmpty &&
        event.workspaceRoot.isNotEmpty &&
        event.workspaceRoot != expectedRoot) {
      return;
    }
    _pendingStreamLogs.add(event.entry);
    _logFlushTimer ??= Timer(_logBurstCoalesceDelay, _flushPendingStreamLogs);
  }

  void _flushPendingStreamLogs() {
    _logFlushTimer?.cancel();
    _logFlushTimer = null;
    if (isClosed || _pendingStreamLogs.isEmpty) return;
    final batch = List<PreviewLogEntryView>.of(_pendingStreamLogs);
    _pendingStreamLogs.clear();
    _appendLogs(batch);
  }

  void clearLogsLocal() {
    _pendingStreamLogs.clear();
    _logFlushTimer?.cancel();
    _logFlushTimer = null;
    emit(state.copyWith(logs: const []));
  }

  void setLogServerFilter(String? server) {
    emit(
      state.copyWith(
        logServerFilter: server,
        clearLogServerFilter: server == null || server.isEmpty,
      ),
    );
  }

  void toggleLogStreamFilter(String stream) {
    final next = Set<String>.from(state.logStreamFilters);
    if (next.contains(stream)) {
      if (next.length > 1) {
        next.remove(stream);
      }
    } else {
      next.add(stream);
    }
    emit(state.copyWith(logStreamFilters: next));
  }

  void toggleLogsDrawer() {
    final next = !state.logsOpen;
    emit(state.copyWith(logsOpen: next));
    unawaited(_syncLogTransport(backfill: next));
  }

  void setTabActive(bool active) {
    if (isClosed || _tabActive == active) return;
    _tabActive = active;
    unawaited(_syncLogTransport(backfill: active && state.logsOpen));
  }

  void setViewport(PreviewViewportPreset preset) {
    if (state.viewport == preset) return;
    emit(state.copyWith(viewport: preset));
  }

  void selectServer(PreviewServerStateView server) {
    final trimmed = server.url.trim();
    if (!isLoopbackPreviewUrl(trimmed)) return;
    _manualLoopbackPreferred = false;
    final prefix = state.historyIndex >= 0
        ? state.history.sublist(0, state.historyIndex + 1)
        : <String>[];
    final nextHistory = [...prefix, trimmed];
    emit(
      state.copyWith(
        currentUrl: trimmed,
        history: nextHistory,
        historyIndex: nextHistory.length - 1,
        mountMode: _resolveMountMode(
          url: trimmed,
          workspace: state.workspace,
          manualPreferred: false,
        ),
        reloadSeq: state.reloadSeq + 1,
        clearFailure: true,
      ),
    );
  }

  bool navigateToUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (!isLoopbackPreviewUrl(trimmed)) {
      emit(
        state.copyWith(
          failure: const PreviewFailure(
            message: '仅允许访问本地回环地址（localhost / 127.0.0.1 / [::1]）',
            source: PreviewFailureSource.navigation,
            retryable: false,
          ),
        ),
      );
      return false;
    }
    _manualLoopbackPreferred = true;
    final prefix = state.historyIndex >= 0
        ? state.history.sublist(0, state.historyIndex + 1)
        : <String>[];
    final nextHistory = [...prefix, trimmed];
    emit(
      state.copyWith(
        currentUrl: trimmed,
        history: nextHistory,
        historyIndex: nextHistory.length - 1,
        mountMode: _resolveMountMode(
          url: trimmed,
          workspace: state.workspace,
          manualPreferred: true,
        ),
        reloadSeq: state.reloadSeq + 1,
        clearFailure: true,
      ),
    );
    return true;
  }

  void syncUrlFromWebView(String url) {
    if (!isLoopbackPreviewUrl(url) || url == state.currentUrl) return;
    emit(
      state.copyWith(
        currentUrl: url,
        mountMode: _resolveMountMode(
          url: url,
          workspace: state.workspace,
          manualPreferred: _manualLoopbackPreferred,
        ),
      ),
    );
  }

  void goBack() {
    if (!state.canGoBack) return;
    final nextIdx = state.historyIndex - 1;
    final nextUrl = state.history[nextIdx];
    emit(
      state.copyWith(
        historyIndex: nextIdx,
        currentUrl: nextUrl,
        mountMode: _resolveMountMode(
          url: nextUrl,
          workspace: state.workspace,
          manualPreferred: _manualLoopbackPreferred,
        ),
        clearFailure: true,
      ),
    );
  }

  void goForward() {
    if (!state.canGoForward) return;
    final nextIdx = state.historyIndex + 1;
    final nextUrl = state.history[nextIdx];
    emit(
      state.copyWith(
        historyIndex: nextIdx,
        currentUrl: nextUrl,
        mountMode: _resolveMountMode(
          url: nextUrl,
          workspace: state.workspace,
          manualPreferred: _manualLoopbackPreferred,
        ),
        clearFailure: true,
      ),
    );
  }

  void reload() {
    emit(state.copyWith(reloadSeq: state.reloadSeq + 1, clearFailure: true));
  }

  Future<void> _syncLogTransport({
    bool forceResubscribe = false,
    bool backfill = false,
  }) async {
    if (isClosed) return;
    final session = _connection.currentSession;
    final repo = _repo;
    final shouldStream =
        _tabActive &&
        state.logsOpen &&
        state.hasWorkspaceContext &&
        session.isConnected &&
        repo != null;

    if (!shouldStream) {
      await _teardownLogTransport(notifyServer: true);
      if (!isClosed && state.logTransportMode != PreviewLogTransportMode.idle) {
        emit(state.copyWith(logTransportMode: PreviewLogTransportMode.idle));
      }
      return;
    }

    final epoch = ++_logTransportEpoch;
    final logStream = session.previewLogStream;

    if (session.isWebSocketConnected && logStream != null) {
      if (!_wsLogSubscribed || forceResubscribe) {
        final subToken = _allocateSubscriptionToken();
        _wsSubscribeDesired = true;
        _wsSubscriptionToken = subToken;
        final prevCancel = _previewLogsSub?.cancel();
        _previewLogsSub = null;
        await prevCancel;
        if (isClosed || epoch != _logTransportEpoch) return;
        _previewLogsSub = logStream.listen(_enqueueStreamLog);
        bool subscribed = false;
        try {
          subscribed = await repo.subscribeLogs(
            project: state.projectName,
            path: state.rootPath,
            token: subToken,
          );
        } catch (_) {
          subscribed = false;
        }
        if (isClosed || epoch != _logTransportEpoch) {
          if (subscribed &&
              (isClosed || (!_wsLogSubscribed && !_wsSubscribeDesired))) {
            unawaited(repo.unsubscribeLogs(token: subToken));
          }
          return;
        }
        if (subscribed) {
          _wsLogSubscribed = true;
          _stopLogPolling();
          emit(
            state.copyWith(logTransportMode: PreviewLogTransportMode.streaming),
          );
          if (backfill) {
            await fetchLogs();
          }
          return;
        }
        // Fallback when older Hub does not support WS log streaming.
        _wsSubscribeDesired = false;
        _wsSubscriptionToken = null;
        final fallbackCancel = _previewLogsSub?.cancel();
        _previewLogsSub = null;
        await fallbackCancel;
        _wsLogSubscribed = false;
      } else {
        if (state.logTransportMode != PreviewLogTransportMode.streaming) {
          emit(
            state.copyWith(logTransportMode: PreviewLogTransportMode.streaming),
          );
        }
        if (backfill) {
          await fetchLogs();
        }
        return;
      }
    }

    // Polling fallback when WS is disconnected or Hub doesn't support streaming.
    _wsSubscribeDesired = false;
    final shouldPoll =
        state.servers.isEmpty ||
        state.servers.any((s) => s.isStarting || s.isRunning);
    if (shouldPoll) {
      _startLogPolling();
      if (!isClosed &&
          state.logTransportMode != PreviewLogTransportMode.polling) {
        emit(state.copyWith(logTransportMode: PreviewLogTransportMode.polling));
      }
    } else {
      _stopLogPolling();
      if (!isClosed && state.logTransportMode != PreviewLogTransportMode.idle) {
        emit(state.copyWith(logTransportMode: PreviewLogTransportMode.idle));
      }
    }
    if (backfill) {
      await fetchLogs();
    }
  }

  void _startLogPolling() {
    _logPollTimer ??= Timer.periodic(
      logPollFallbackInterval,
      (_) => unawaited(fetchLogs()),
    );
  }

  void _stopLogPolling() {
    _logPollTimer?.cancel();
    _logPollTimer = null;
  }

  Future<void> _teardownLogTransport({required bool notifyServer}) async {
    _logTransportEpoch++;
    _stopLogPolling();
    _logFlushTimer?.cancel();
    _logFlushTimer = null;
    _pendingStreamLogs.clear();
    _wsSubscribeDesired = false;
    final wasSubscribed = _wsLogSubscribed;
    final activeToken = _wsSubscriptionToken;
    _wsLogSubscribed = false;
    _wsSubscriptionToken = null;
    if (wasSubscribed && notifyServer) {
      final repo = _repo;
      if (repo != null) {
        unawaited(repo.unsubscribeLogs(token: activeToken));
      }
    }
    final cancelFuture = _previewLogsSub?.cancel();
    _previewLogsSub = null;
    await cancelFuture;
  }

  @override
  Future<void> close() async {
    await _teardownLogTransport(notifyServer: true);
    await _sessionSub?.cancel();
    _sessionSub = null;
    await _sync.dispose();
    return super.close();
  }
}
