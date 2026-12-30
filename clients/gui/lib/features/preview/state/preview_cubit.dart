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

class PreviewState extends Equatable {
  final String? projectName;
  final String? rootPath;
  final WorkspacePreviewStateView? workspace;
  final List<PreviewLogEntryView> logs;
  final int lastLogSeq;
  final String? logServerFilter;
  final String currentUrl;
  final List<String> history;
  final int historyIndex;
  final int reloadSeq;
  final PreviewViewportPreset viewport;
  final bool logsOpen;
  final bool loading;
  final bool busy;
  final String? error;

  const PreviewState({
    this.projectName,
    this.rootPath,
    this.workspace,
    this.logs = const [],
    this.lastLogSeq = 0,
    this.logServerFilter,
    this.currentUrl = '',
    this.history = const [],
    this.historyIndex = -1,
    this.reloadSeq = 0,
    this.viewport = PreviewViewportPreset.desktop,
    this.logsOpen = false,
    this.loading = false,
    this.busy = false,
    this.error,
  });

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

  PreviewState copyWith({
    String? projectName,
    String? rootPath,
    WorkspacePreviewStateView? workspace,
    bool clearWorkspace = false,
    List<PreviewLogEntryView>? logs,
    int? lastLogSeq,
    String? logServerFilter,
    bool clearLogServerFilter = false,
    String? currentUrl,
    List<String>? history,
    int? historyIndex,
    int? reloadSeq,
    PreviewViewportPreset? viewport,
    bool? logsOpen,
    bool? loading,
    bool? busy,
    String? error,
    bool clearError = false,
  }) {
    return PreviewState(
      projectName: projectName ?? this.projectName,
      rootPath: rootPath ?? this.rootPath,
      workspace: clearWorkspace ? null : (workspace ?? this.workspace),
      logs: logs ?? this.logs,
      lastLogSeq: lastLogSeq ?? this.lastLogSeq,
      logServerFilter: clearLogServerFilter
          ? null
          : (logServerFilter ?? this.logServerFilter),
      currentUrl: currentUrl ?? this.currentUrl,
      history: history ?? this.history,
      historyIndex: historyIndex ?? this.historyIndex,
      reloadSeq: reloadSeq ?? this.reloadSeq,
      viewport: viewport ?? this.viewport,
      logsOpen: logsOpen ?? this.logsOpen,
      loading: loading ?? this.loading,
      busy: busy ?? this.busy,
      error: clearError ? null : (error ?? this.error),
    );
  }

  @override
  List<Object?> get props => [
    projectName,
    rootPath,
    workspace,
    logs,
    lastLogSeq,
    logServerFilter,
    currentUrl,
    history,
    historyIndex,
    reloadSeq,
    viewport,
    logsOpen,
    loading,
    busy,
    error,
  ];
}

class PreviewCubit extends Cubit<PreviewState> {
  static const int _maxLogs = 500;

  final ConnectionSessionPort _connection;
  late final HubSyncCoordinator _sync;
  Timer? _logPollTimer;
  int _refreshEpoch = 0;

  PreviewCubit({
    required ConnectionSessionPort connection,
    String? projectName,
    String? rootPath,
    String? initialUrl,
  }) : _connection = connection,
       super(
         PreviewState(
           projectName: projectName,
           rootPath: rootPath,
           currentUrl: (initialUrl != null && isLoopbackPreviewUrl(initialUrl))
               ? initialUrl
               : '',
           history: (initialUrl != null && isLoopbackPreviewUrl(initialUrl))
               ? [initialUrl]
               : const [],
           historyIndex:
               (initialUrl != null && isLoopbackPreviewUrl(initialUrl))
               ? 0
               : -1,
         ),
       ) {
    _sync = HubSyncCoordinator(
      sessionPort: connection,
      changeFilter: (event) => event.kind == 'preview',
      onSync: (session, {required bool fresh}) {
        unawaited(refresh());
      },
      onRefresh: (_) => refresh(silent: true),
      onReset: () {
        _stopLogPolling();
        emit(
          state.copyWith(
            clearWorkspace: true,
            logs: const [],
            lastLogSeq: 0,
            loading: false,
            busy: false,
          ),
        );
      },
    );
  }

  PreviewRepository? get _repo =>
      _connection.currentSession.repositories?.preview;

  void updateWorkspace({
    String? projectName,
    String? rootPath,
    String? targetUrl,
  }) {
    final nextProject = projectName ?? state.projectName;
    final nextRoot = rootPath ?? state.rootPath;
    final workspaceChanged =
        nextProject != state.projectName || nextRoot != state.rootPath;
    if (workspaceChanged) {
      emit(
        state.copyWith(
          projectName: nextProject,
          rootPath: nextRoot,
          logs: const [],
          lastLogSeq: 0,
          clearError: true,
        ),
      );
      unawaited(refresh());
    }
    if (targetUrl != null && isLoopbackPreviewUrl(targetUrl)) {
      navigateToUrl(targetUrl);
    }
  }

  Future<void> refresh({bool silent = false}) async {
    final repo = _repo;
    if (repo == null) return;
    if ((state.projectName == null || state.projectName!.trim().isEmpty) &&
        (state.rootPath == null || state.rootPath!.trim().isEmpty)) {
      return;
    }
    final epoch = ++_refreshEpoch;
    if (!silent) {
      emit(state.copyWith(loading: true, clearError: true));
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
        }
      }
      emit(
        state.copyWith(
          workspace: ws,
          currentUrl: nextUrl,
          history: nextHistory,
          historyIndex: nextHistoryIndex,
          loading: false,
          clearError: true,
        ),
      );
      _syncLogPolling();
      if (state.logsOpen || ws.runningCount > 0) {
        await fetchLogs();
      }
    } catch (e) {
      if (isClosed || epoch != _refreshEpoch) return;
      emit(state.copyWith(loading: false, error: '$e'));
    }
  }

  Future<PreviewDetectResultView?> detectServers() async {
    final repo = _repo;
    if (repo == null) return null;
    emit(state.copyWith(busy: true, clearError: true));
    try {
      final detected = await repo.detect(
        project: state.projectName,
        path: state.rootPath,
      );
      if (!isClosed) emit(state.copyWith(busy: false));
      return detected;
    } catch (e) {
      if (!isClosed) emit(state.copyWith(busy: false, error: '$e'));
      return null;
    }
  }

  Future<bool> saveConfig(
    LaunchConfigView config, {
    required bool confirmed,
  }) async {
    final repo = _repo;
    if (repo == null) return false;
    emit(state.copyWith(busy: true, clearError: true));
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
      }
      emit(
        state.copyWith(
          workspace: ws,
          currentUrl: nextUrl,
          history: nextHistory,
          historyIndex: nextHistoryIndex,
          busy: false,
          clearError: true,
        ),
      );
      return true;
    } catch (e) {
      if (!isClosed) emit(state.copyWith(busy: false, error: '$e'));
      return false;
    }
  }

  Future<void> setAutoVerify(bool enabled) async {
    final repo = _repo;
    if (repo == null) return;
    emit(state.copyWith(busy: true, clearError: true));
    try {
      final ws = await repo.setAutoVerify(
        project: state.projectName,
        path: state.rootPath,
        enabled: enabled,
      );
      if (!isClosed) {
        emit(state.copyWith(workspace: ws, busy: false, clearError: true));
      }
    } catch (e) {
      if (!isClosed) emit(state.copyWith(busy: false, error: '$e'));
    }
  }

  Future<void> startServer(String server, {bool confirmed = false}) async {
    final repo = _repo;
    if (repo == null) return;
    emit(state.copyWith(busy: true, clearError: true));
    try {
      final ws = await repo.startServer(
        project: state.projectName,
        path: state.rootPath,
        server: server,
        confirmed: confirmed,
      );
      if (isClosed) return;
      final started = ws.servers.where((s) => s.name == server).firstOrNull;
      var nextUrl = state.currentUrl;
      var nextHistory = state.history;
      var nextHistoryIndex = state.historyIndex;
      if (started != null && isLoopbackPreviewUrl(started.url)) {
        nextUrl = started.url;
        nextHistory = [...state.history, nextUrl];
        nextHistoryIndex = nextHistory.length - 1;
      }
      emit(
        state.copyWith(
          workspace: ws,
          currentUrl: nextUrl,
          history: nextHistory,
          historyIndex: nextHistoryIndex,
          reloadSeq: state.reloadSeq + 1,
          busy: false,
          clearError: true,
        ),
      );
      _syncLogPolling();
      await fetchLogs();
    } catch (e) {
      if (!isClosed) emit(state.copyWith(busy: false, error: '$e'));
    }
  }

  Future<void> stopServer(String server) async {
    final repo = _repo;
    if (repo == null) return;
    emit(state.copyWith(busy: true, clearError: true));
    try {
      final ws = await repo.stopServer(
        project: state.projectName,
        path: state.rootPath,
        server: server,
      );
      if (!isClosed) {
        emit(state.copyWith(workspace: ws, busy: false, clearError: true));
        _syncLogPolling();
      }
    } catch (e) {
      if (!isClosed) emit(state.copyWith(busy: false, error: '$e'));
    }
  }

  Future<void> restartServer(String server) async {
    final repo = _repo;
    if (repo == null) return;
    emit(state.copyWith(busy: true, clearError: true));
    try {
      final ws = await repo.restartServer(
        project: state.projectName,
        path: state.rootPath,
        server: server,
      );
      if (!isClosed) {
        emit(
          state.copyWith(
            workspace: ws,
            reloadSeq: state.reloadSeq + 1,
            busy: false,
            clearError: true,
          ),
        );
        _syncLogPolling();
        await fetchLogs();
      }
    } catch (e) {
      if (!isClosed) emit(state.copyWith(busy: false, error: '$e'));
    }
  }

  Future<PreviewVerifyResultView?> verifyNow() async {
    final repo = _repo;
    if (repo == null) return null;
    emit(state.copyWith(busy: true, clearError: true));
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
        emit(state.copyWith(busy: false));
        await refresh(silent: true);
      }
      return result;
    } catch (e) {
      if (!isClosed) emit(state.copyWith(busy: false, error: '$e'));
      return null;
    }
  }

  Future<void> fetchLogs() async {
    final repo = _repo;
    if (repo == null) return;
    if ((state.projectName == null || state.projectName!.trim().isEmpty) &&
        (state.rootPath == null || state.rootPath!.trim().isEmpty)) {
      return;
    }
    try {
      final res = await repo.logs(
        project: state.projectName,
        path: state.rootPath,
        afterSeq: state.lastLogSeq > 0 ? state.lastLogSeq : null,
        limit: 200,
      );
      if (isClosed) return;
      if (res.entries.isEmpty) return;
      final merged = [...state.logs, ...res.entries];
      final trimmed = merged.length > _maxLogs
          ? merged.sublist(merged.length - _maxLogs)
          : merged;
      emit(state.copyWith(logs: trimmed, lastLogSeq: res.nextSeq));
    } catch (_) {
      // Non-fatal background log poll.
    }
  }

  void clearLogsLocal() {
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

  void toggleLogsDrawer() {
    final next = !state.logsOpen;
    emit(state.copyWith(logsOpen: next));
    _syncLogPolling();
    if (next) {
      unawaited(fetchLogs());
    }
  }

  void setViewport(PreviewViewportPreset preset) {
    if (state.viewport == preset) return;
    emit(state.copyWith(viewport: preset));
  }

  bool navigateToUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (!isLoopbackPreviewUrl(trimmed)) {
      emit(state.copyWith(error: '仅允许访问本地回环地址（localhost / 127.0.0.1 / [::1]）'));
      return false;
    }
    final prefix = state.historyIndex >= 0
        ? state.history.sublist(0, state.historyIndex + 1)
        : <String>[];
    final nextHistory = [...prefix, trimmed];
    emit(
      state.copyWith(
        currentUrl: trimmed,
        history: nextHistory,
        historyIndex: nextHistory.length - 1,
        reloadSeq: state.reloadSeq + 1,
        clearError: true,
      ),
    );
    return true;
  }

  void syncUrlFromWebView(String url) {
    if (!isLoopbackPreviewUrl(url) || url == state.currentUrl) return;
    emit(state.copyWith(currentUrl: url));
  }

  void goBack() {
    if (!state.canGoBack) return;
    final nextIdx = state.historyIndex - 1;
    emit(
      state.copyWith(
        historyIndex: nextIdx,
        currentUrl: state.history[nextIdx],
        clearError: true,
      ),
    );
  }

  void goForward() {
    if (!state.canGoForward) return;
    final nextIdx = state.historyIndex + 1;
    emit(
      state.copyWith(
        historyIndex: nextIdx,
        currentUrl: state.history[nextIdx],
        clearError: true,
      ),
    );
  }

  void reload() {
    emit(state.copyWith(reloadSeq: state.reloadSeq + 1, clearError: true));
  }

  void _syncLogPolling() {
    final shouldPoll = state.logsOpen && state.runningServerCount > 0;
    if (shouldPoll && _logPollTimer == null) {
      _logPollTimer = Timer.periodic(
        const Duration(seconds: 2),
        (_) => unawaited(fetchLogs()),
      );
    } else if (!shouldPoll) {
      _stopLogPolling();
    }
  }

  void _stopLogPolling() {
    _logPollTimer?.cancel();
    _logPollTimer = null;
  }

  @override
  Future<void> close() async {
    _stopLogPolling();
    await _sync.dispose();
    return super.close();
  }
}
