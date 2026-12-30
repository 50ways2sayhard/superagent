import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../data/sync/connection_session_port.dart';
import '../../../data/sync/hub_sync_coordinator.dart';

enum PreviewViewportPreset {
  desktop('Desktop', null),
  tablet('Tablet', 768),
  mobile('Mobile', 390);

  final String label;
  final double? maxWidth;
  const PreviewViewportPreset(this.label, this.maxWidth);
}

class PreviewState extends Equatable {
  final String? rootPath;
  final String? projectName;
  final bool loading;
  final bool detecting;
  final bool verifying;
  final String? mutatingServer;
  final String? error;
  final PreviewWorkspaceSnapshot? snapshot;
  final String? selectedServerName;
  final String currentUrl;
  final List<String> history;
  final int historyIndex;
  final int reloadSeq;
  final PreviewViewportPreset viewport;
  final bool logsExpanded;
  final List<DevServerLogEntry> logs;
  final PreviewDetectResult? pendingDetection;

  const PreviewState({
    this.rootPath,
    this.projectName,
    this.loading = false,
    this.detecting = false,
    this.verifying = false,
    this.mutatingServer,
    this.error,
    this.snapshot,
    this.selectedServerName,
    this.currentUrl = '',
    this.history = const [],
    this.historyIndex = -1,
    this.reloadSeq = 0,
    this.viewport = PreviewViewportPreset.desktop,
    this.logsExpanded = true,
    this.logs = const [],
    this.pendingDetection,
  });

  bool get canGoBack => historyIndex > 0;
  bool get canGoForward =>
      historyIndex >= 0 && historyIndex < history.length - 1;

  List<DevServerView> get servers => snapshot?.servers ?? const [];
  bool get hasLaunchJson => snapshot?.hasLaunchJson ?? false;
  bool get autoVerify => snapshot?.autoVerify ?? true;
  PreviewVerificationStatus? get lastVerification => snapshot?.lastVerification;

  DevServerView? get selectedServer {
    final list = servers;
    if (list.isEmpty) return null;
    if (selectedServerName != null) {
      for (final s in list) {
        if (s.name == selectedServerName) return s;
      }
    }
    for (final s in list) {
      if (s.status == DevServerStatus.running) return s;
    }
    return list.first;
  }

  PreviewState copyWith({
    String? rootPath,
    bool clearRootPath = false,
    String? projectName,
    bool clearProjectName = false,
    bool? loading,
    bool? detecting,
    bool? verifying,
    String? mutatingServer,
    bool clearMutatingServer = false,
    String? error,
    bool clearError = false,
    PreviewWorkspaceSnapshot? snapshot,
    bool clearSnapshot = false,
    String? selectedServerName,
    bool clearSelectedServerName = false,
    String? currentUrl,
    List<String>? history,
    int? historyIndex,
    int? reloadSeq,
    PreviewViewportPreset? viewport,
    bool? logsExpanded,
    List<DevServerLogEntry>? logs,
    PreviewDetectResult? pendingDetection,
    bool clearPendingDetection = false,
  }) {
    return PreviewState(
      rootPath: clearRootPath ? null : (rootPath ?? this.rootPath),
      projectName: clearProjectName ? null : (projectName ?? this.projectName),
      loading: loading ?? this.loading,
      detecting: detecting ?? this.detecting,
      verifying: verifying ?? this.verifying,
      mutatingServer: clearMutatingServer
          ? null
          : (mutatingServer ?? this.mutatingServer),
      error: clearError ? null : (error ?? this.error),
      snapshot: clearSnapshot ? null : (snapshot ?? this.snapshot),
      selectedServerName: clearSelectedServerName
          ? null
          : (selectedServerName ?? this.selectedServerName),
      currentUrl: currentUrl ?? this.currentUrl,
      history: history ?? this.history,
      historyIndex: historyIndex ?? this.historyIndex,
      reloadSeq: reloadSeq ?? this.reloadSeq,
      viewport: viewport ?? this.viewport,
      logsExpanded: logsExpanded ?? this.logsExpanded,
      logs: logs ?? this.logs,
      pendingDetection: clearPendingDetection
          ? null
          : (pendingDetection ?? this.pendingDetection),
    );
  }

  @override
  List<Object?> get props => [
    rootPath,
    projectName,
    loading,
    detecting,
    verifying,
    mutatingServer,
    error,
    snapshot,
    selectedServerName,
    currentUrl,
    history,
    historyIndex,
    reloadSeq,
    viewport,
    logsExpanded,
    logs,
    pendingDetection,
  ];
}

class PreviewCubit extends Cubit<PreviewState> {
  final ConnectionSessionPort _connection;
  late final HubSyncCoordinator _sync;

  PreviewCubit({
    required ConnectionSessionPort connection,
    String? initialRootPath,
    String? initialProjectName,
    String? initialUrl,
    String? initialServerName,
  }) : _connection = connection,
       super(
         PreviewState(
           rootPath: initialRootPath,
           projectName: initialProjectName,
           selectedServerName: initialServerName,
           currentUrl: (initialUrl != null && isLoopbackPreviewUrl(initialUrl))
               ? initialUrl.trim()
               : '',
           history: (initialUrl != null && isLoopbackPreviewUrl(initialUrl))
               ? [initialUrl.trim()]
               : const [],
           historyIndex:
               (initialUrl != null && isLoopbackPreviewUrl(initialUrl))
               ? 0
               : -1,
         ),
       ) {
    _sync = HubSyncCoordinator(
      sessionPort: connection,
      changeFilter: (event) => event.kind == 'preview.changed',
      onSync: (session, {required bool fresh}) {
        if (state.rootPath != null || state.projectName != null) {
          unawaited(refresh());
        }
      },
      onRefresh: (session) => refresh(silent: true),
      onReset: () {
        emit(
          state.copyWith(
            clearSnapshot: true,
            logs: const [],
            clearPendingDetection: true,
            clearError: true,
          ),
        );
      },
    );
  }

  Future<void> bindWorkspace({
    String? rootPath,
    String? projectName,
    String? url,
    String? serverName,
  }) async {
    final trimmedRoot = rootPath?.trim();
    final trimmedProject = projectName?.trim();
    final workspaceChanged =
        (trimmedRoot != null &&
            trimmedRoot.isNotEmpty &&
            trimmedRoot != state.rootPath) ||
        (trimmedProject != null &&
            trimmedProject.isNotEmpty &&
            trimmedProject != state.projectName);

    var next = state.copyWith(
      rootPath: (trimmedRoot != null && trimmedRoot.isNotEmpty)
          ? trimmedRoot
          : state.rootPath,
      projectName: (trimmedProject != null && trimmedProject.isNotEmpty)
          ? trimmedProject
          : state.projectName,
      selectedServerName: (serverName != null && serverName.trim().isNotEmpty)
          ? serverName.trim()
          : state.selectedServerName,
      clearPendingDetection: workspaceChanged,
      clearError: true,
    );
    if (url != null && isLoopbackPreviewUrl(url)) {
      next = _pushUrl(next, url.trim());
    }
    emit(next);
    await refresh();
  }

  Future<void> refresh({bool silent = false}) async {
    final repos = _connection.currentSession.repositories;
    if (repos == null) return;
    if ((state.rootPath == null || state.rootPath!.isEmpty) &&
        (state.projectName == null || state.projectName!.isEmpty)) {
      return;
    }
    if (!silent) {
      emit(state.copyWith(loading: true, clearError: true));
    }
    try {
      final snap = await repos.preview.status(
        path: state.rootPath,
        project: state.projectName,
      );
      if (isClosed) return;
      final next = _applySnapshot(state.copyWith(loading: false), snap);
      emit(next);
      final activeName = next.selectedServer?.name;
      if (activeName != null && activeName.isNotEmpty) {
        await refreshLogs(serverName: activeName);
      }
    } catch (e) {
      if (isClosed) return;
      emit(state.copyWith(loading: false, error: '$e'));
    }
  }

  Future<void> detectServers() async {
    final repos = _connection.currentSession.repositories;
    if (repos == null) return;
    emit(state.copyWith(detecting: true, clearError: true));
    try {
      final detected = await repos.preview.detect(
        path: state.rootPath,
        project: state.projectName,
      );
      if (isClosed) return;
      emit(state.copyWith(detecting: false, pendingDetection: detected));
    } catch (e) {
      if (isClosed) return;
      emit(state.copyWith(detecting: false, error: '$e'));
    }
  }

  void dismissDetection() {
    emit(state.copyWith(clearPendingDetection: true));
  }

  Future<void> approveAndSaveDetectedConfig({bool startFirst = false}) async {
    final repos = _connection.currentSession.repositories;
    final pending = state.pendingDetection;
    if (repos == null || pending == null) return;
    emit(state.copyWith(loading: true, clearError: true));
    try {
      final snap = await repos.preview.saveConfig(
        path: state.rootPath ?? pending.rootPath,
        project: state.projectName,
        config: pending.proposedConfig,
        confirmed: true,
      );
      if (isClosed) return;
      final next = _applySnapshot(
        state.copyWith(loading: false, clearPendingDetection: true),
        snap,
      );
      emit(next);
      if (startFirst && snap.servers.isNotEmpty) {
        await startServer(snap.servers.first.name);
      }
    } catch (e) {
      if (isClosed) return;
      emit(state.copyWith(loading: false, error: '$e'));
    }
  }

  Future<void> startServer(String name) async {
    final repos = _connection.currentSession.repositories;
    if (repos == null) return;
    emit(
      state.copyWith(
        mutatingServer: name,
        selectedServerName: name,
        clearError: true,
      ),
    );
    try {
      final snap = await repos.preview.startServer(
        path: state.rootPath,
        project: state.projectName,
        name: name,
      );
      if (isClosed) return;
      var next = _applySnapshot(
        state.copyWith(clearMutatingServer: true, selectedServerName: name),
        snap,
        preferServerName: name,
      );
      next = next.copyWith(reloadSeq: next.reloadSeq + 1);
      emit(next);
      await refreshLogs(serverName: name);
    } catch (e) {
      if (isClosed) return;
      emit(state.copyWith(clearMutatingServer: true, error: '$e'));
    }
  }

  Future<void> stopServer(String name) async {
    final repos = _connection.currentSession.repositories;
    if (repos == null) return;
    emit(state.copyWith(mutatingServer: name, clearError: true));
    try {
      final snap = await repos.preview.stopServer(
        path: state.rootPath,
        project: state.projectName,
        name: name,
      );
      if (isClosed) return;
      emit(_applySnapshot(state.copyWith(clearMutatingServer: true), snap));
      await refreshLogs(serverName: name);
    } catch (e) {
      if (isClosed) return;
      emit(state.copyWith(clearMutatingServer: true, error: '$e'));
    }
  }

  Future<void> restartServer(String name) async {
    final repos = _connection.currentSession.repositories;
    if (repos == null) return;
    emit(
      state.copyWith(
        mutatingServer: name,
        selectedServerName: name,
        clearError: true,
      ),
    );
    try {
      final snap = await repos.preview.restartServer(
        path: state.rootPath,
        project: state.projectName,
        name: name,
      );
      if (isClosed) return;
      var next = _applySnapshot(
        state.copyWith(clearMutatingServer: true, selectedServerName: name),
        snap,
        preferServerName: name,
      );
      next = next.copyWith(reloadSeq: next.reloadSeq + 1);
      emit(next);
      await refreshLogs(serverName: name);
    } catch (e) {
      if (isClosed) return;
      emit(state.copyWith(clearMutatingServer: true, error: '$e'));
    }
  }

  void selectServer(String name) {
    DevServerView? matched;
    for (final s in state.servers) {
      if (s.name == name) {
        matched = s;
        break;
      }
    }
    var next = state.copyWith(selectedServerName: name, clearError: true);
    if (matched != null && isLoopbackPreviewUrl(matched.url)) {
      next = _pushUrl(next, matched.url);
    }
    emit(next);
    unawaited(refreshLogs(serverName: name));
  }

  Future<void> refreshLogs({String? serverName}) async {
    final repos = _connection.currentSession.repositories;
    final name = serverName ?? state.selectedServer?.name;
    if (repos == null || name == null || name.isEmpty) return;
    try {
      final entries = await repos.preview.logs(
        path: state.rootPath,
        project: state.projectName,
        name: name,
        limit: 120,
      );
      if (isClosed) return;
      emit(state.copyWith(logs: entries));
    } catch (_) {
      // Non-fatal log fetch error.
    }
  }

  Future<void> setAutoVerify(bool enabled) async {
    final repos = _connection.currentSession.repositories;
    if (repos == null) return;
    try {
      final saved = await repos.preview.setAutoVerify(
        path: state.rootPath,
        project: state.projectName,
        enabled: enabled,
      );
      if (isClosed) return;
      final snap = state.snapshot;
      if (snap != null) {
        emit(
          state.copyWith(
            snapshot: PreviewWorkspaceSnapshot(
              rootPath: snap.rootPath,
              configPath: snap.configPath,
              hasLaunchJson: snap.hasLaunchJson,
              servers: snap.servers,
              autoVerify: saved,
              lastVerification: snap.lastVerification,
              configError: snap.configError,
            ),
          ),
        );
      }
    } catch (e) {
      if (isClosed) return;
      emit(state.copyWith(error: '$e'));
    }
  }

  Future<void> runVerify() async {
    final repos = _connection.currentSession.repositories;
    if (repos == null) return;
    emit(state.copyWith(verifying: true, clearError: true));
    try {
      final res = await repos.preview.verify(
        path: state.rootPath,
        project: state.projectName,
        name: state.selectedServer?.name,
        url: state.currentUrl.isNotEmpty ? state.currentUrl : null,
      );
      if (isClosed) return;
      emit(_applySnapshot(state.copyWith(verifying: false), res.snapshot));
    } catch (e) {
      if (isClosed) return;
      emit(state.copyWith(verifying: false, error: '$e'));
    }
  }

  bool navigateToUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    if (!isLoopbackPreviewUrl(trimmed)) {
      emit(
        state.copyWith(
          error: '仅允许预览本地回环地址（localhost / 127.0.0.1 / [::1]）：$trimmed',
        ),
      );
      return false;
    }
    final next = _pushUrl(state.copyWith(clearError: true), trimmed);
    emit(next.copyWith(reloadSeq: next.reloadSeq + 1));
    return true;
  }

  void goBack() {
    if (!state.canGoBack) return;
    final idx = state.historyIndex - 1;
    emit(
      state.copyWith(
        historyIndex: idx,
        currentUrl: state.history[idx],
        clearError: true,
      ),
    );
  }

  void goForward() {
    if (!state.canGoForward) return;
    final idx = state.historyIndex + 1;
    emit(
      state.copyWith(
        historyIndex: idx,
        currentUrl: state.history[idx],
        clearError: true,
      ),
    );
  }

  void reload() {
    emit(state.copyWith(reloadSeq: state.reloadSeq + 1, clearError: true));
  }

  void setViewportPreset(PreviewViewportPreset preset) {
    if (state.viewport == preset) return;
    emit(state.copyWith(viewport: preset));
  }

  void toggleLogsExpanded() {
    emit(state.copyWith(logsExpanded: !state.logsExpanded));
  }

  PreviewState _applySnapshot(
    PreviewState base,
    PreviewWorkspaceSnapshot snap, {
    String? preferServerName,
  }) {
    String? selectedName = preferServerName ?? base.selectedServerName;
    if (selectedName == null ||
        !snap.servers.any((s) => s.name == selectedName)) {
      final running = snap.servers.where(
        (s) => s.status == DevServerStatus.running,
      );
      selectedName = running.isNotEmpty
          ? running.first.name
          : (snap.servers.isNotEmpty ? snap.servers.first.name : null);
    }

    var next = base.copyWith(
      rootPath: snap.rootPath.isNotEmpty ? snap.rootPath : base.rootPath,
      snapshot: snap,
      selectedServerName: selectedName,
      clearSelectedServerName: selectedName == null,
    );

    if (preferServerName != null) {
      for (final s in snap.servers) {
        if (s.name == preferServerName && isLoopbackPreviewUrl(s.url)) {
          next = _pushUrl(next, s.url);
          break;
        }
      }
    } else if (next.currentUrl.isEmpty && selectedName != null) {
      for (final s in snap.servers) {
        if (s.name == selectedName && isLoopbackPreviewUrl(s.url)) {
          next = _pushUrl(next, s.url);
          break;
        }
      }
    }
    return next;
  }

  PreviewState _pushUrl(PreviewState base, String url) {
    if (base.currentUrl == url && base.history.isNotEmpty) {
      return base;
    }
    final prefix = base.historyIndex >= 0
        ? base.history.sublist(0, base.historyIndex + 1)
        : <String>[];
    final nextHistory = [...prefix, url];
    return base.copyWith(
      currentUrl: url,
      history: nextHistory,
      historyIndex: nextHistory.length - 1,
    );
  }

  @override
  Future<void> close() async {
    await _sync.dispose();
    return super.close();
  }
}
