import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/config/app_defaults.dart';
import '../../../core/local_hub/local_hub_supervisor.dart';
import '../../../core/models/hub_models.dart';
import '../../../core/platform/directory_picker.dart';
import '../../../core/protocol/superagent_client.dart';
import '../../../core/storage/connection_storage.dart';
import '../../../core/ui_labels.dart';
import '../../../data/repositories/hub_repositories.dart';
import '../../../data/sync/connection_session_port.dart';
import 'connection_events.dart';
import 'connection_state.dart';

export 'connection_events.dart';
export 'connection_state.dart';
export '../../../data/sync/connection_session_port.dart';

typedef ClientFactory = SuperAgentTransport Function({
  required String baseUrl,
  required String token,
});

/// Owns the Hub session: connect, local Hub auto-start supervision, health
/// probe, pause, disconnect and the shell's single error banner.
///
/// Hub data lives in blocs that follow this one through `ConnectionFollower`:
/// `TicketBoardCubit` / `TicketDetailBloc` (tickets), `MainSessionBloc`
/// (router conversation), `GovernanceBloc` and `InsightsBloc`. They reload
/// whenever [HubConnectionState.syncGeneration] changes and report failures
/// through [ConnectionErrorReported].
class ConnectionBloc extends Bloc<ConnectionEvent, HubConnectionState>
    implements ConnectionSessionPort {
  final ConnectionStorage? _storage;
  final ClientFactory _clientFactory;
  final LocalHubSupervisor _localHubSupervisor;

  /// Interval between `status()` probes while connected; null disables the
  /// heartbeat (used by tests, since a periodic timer never lets
  /// `pumpAndSettle` return).
  final Duration? healthCheckInterval;
  SuperAgentTransport? _client;
  SuperAgentTransport? _reposClient;
  HubRepositories? _repositories;
  SuperAgentTransport? _uiActionsClient;
  StreamSubscription<UiActionEvent>? _uiActionsSub;
  SuperAgentTransport? _wsStateClient;
  StreamSubscription<WebSocketConnectionState>? _wsStateSub;
  bool _wsNeedsRecoveryResync = false;
  SuperAgentTransport? _wsStatusClient;
  StreamSubscription<bool>? _wsStatusSub;
  final StreamController<UiActionEvent> _uiActionsController =
      StreamController<UiActionEvent>.broadcast();
  final StreamController<HubChangeEvent> _localChangesController =
      StreamController<HubChangeEvent>.broadcast();
  Timer? _healthTimer;
  bool _healthCheckInFlight = false;
  bool _healthCheckQueued = false;
  bool _healthCheckQueuedForceBuild = false;
  int _bootstrapEpoch = 0;
  ({
    HubConnectionMode mode,
    String hubUrl,
    String token,
    LocalHubOwnership ownership,
  })?
  _switchOrigin;

  ConnectionBloc({
    ConnectionStorage? storage,
    ClientFactory? clientFactory,
    LocalHubSupervisor? localHubSupervisor,
    this.healthCheckInterval,
  }) : _storage = storage,
       _clientFactory =
           clientFactory ??
           (({required baseUrl, required token}) =>
               SuperAgentClient(baseUrl: baseUrl, token: token)),
       _localHubSupervisor =
           localHubSupervisor ?? const UnsupportedLocalHubSupervisor(),
       super(
         _buildInitialState(
           storage: storage,
           supervisor:
               localHubSupervisor ?? const UnsupportedLocalHubSupervisor(),
         ),
       ) {
    on<ConnectionBootstrapped>(_onBootstrapped);
    on<ConnectionRequested>(_onConnectRequested);
    on<LocalHubConnectRequested>(_onLocalHubConnectRequested);
    on<LocalHubInitializeAndStartRequested>(
      _onLocalHubInitializeAndStartRequested,
    );
    on<LocalHubRestartRequested>(_onLocalHubRestartRequested);
    on<LocalHubStopRequested>(_onLocalHubStopRequested);
    on<LocalHubAutoStartCancelled>(_onLocalHubAutoStartCancelled);
    on<LocalHubStatusInspected>(_onLocalHubStatusInspected);
    on<LocalHubPreferencesUpdated>(_onLocalHubPreferencesUpdated);
    on<ConnectionProfileRemoved>(_onProfileRemoved);
    on<ConnectionSwitchRequested>(_onSwitchRequested);
    on<ConnectionSwitchCancelled>(_onSwitchCancelled);
    on<ConnectionRefreshed>(_onRefreshed);
    on<ConnectionHubBuildProbed>(_onHubBuildProbed);
    on<ConnectionHealthCheckTicked>(_onHealthCheckTicked);
    on<ConnectionWebSocketStateChanged>(_onWebSocketStateChanged);
    on<ConnectionLifecycleChanged>(_onLifecycleChanged);
    on<ConnectionWebSocketStatusChanged>(_onWebSocketStatusChanged);
    on<ConnectionPauseToggled>(_onPauseToggled);
    on<ConnectionDisconnected>(_onDisconnected);
    on<ConnectionErrorReported>(
      (event, emit) => emit(state.copyWith(errorMessage: event.message)),
    );
    on<ConnectionErrorCleared>(
      (event, emit) => emit(state.copyWith(clearError: true)),
    );
  }

  static HubConnectionState _buildInitialState({
    required ConnectionStorage? storage,
    required LocalHubSupervisor supervisor,
  }) {
    final supported = supervisor.isSupported;
    final cfg = storage?.load();
    final profiles = storage?.loadProfiles() ?? const <HubProfile>[];
    final localPrefs =
        storage?.loadLocalHubPreferences() ?? const LocalHubPreferences();

    if (!supported) {
      if (cfg == null) return const HubConnectionState();
      return HubConnectionState(
        phase: cfg.isConfigured
            ? HubConnectionPhase.connecting
            : HubConnectionPhase.disconnected,
        hubUrl: cfg.hubUrl,
        token: cfg.token,
        savedProfiles: profiles,
        localPreferences: localPrefs,
      );
    }

    final savedMode = storage?.loadActiveMode();
    final isLegacyRemote =
        savedMode == null &&
        cfg != null &&
        cfg.isConfigured &&
        !NativeDirectoryPicker.isLoopbackHubUrl(cfg.hubUrl);
    final initialMode =
        (savedMode == HubConnectionMode.remote || isLegacyRemote)
        ? HubConnectionMode.remote
        : HubConnectionMode.local;

    if (initialMode == HubConnectionMode.remote) {
      return HubConnectionState(
        phase: (cfg != null && cfg.isConfigured)
            ? HubConnectionPhase.connecting
            : HubConnectionPhase.disconnected,
        hubUrl: cfg?.hubUrl ?? AppDefaults.defaultHubUrl,
        token: cfg?.token ?? '',
        localHubSupported: true,
        mode: HubConnectionMode.remote,
        savedProfiles: profiles,
        localPreferences: localPrefs,
      );
    }

    return HubConnectionState(
      phase: localPrefs.autoStartOnLaunch
          ? HubConnectionPhase.connecting
          : HubConnectionPhase.disconnected,
      hubUrl: cfg?.hubUrl ?? ConnectionStorage.defaultHubUrl,
      token: cfg?.token ?? '',
      localHubSupported: true,
      mode: HubConnectionMode.local,
      localBootstrapStage: localPrefs.autoStartOnLaunch
          ? LocalHubBootstrapStage.checking
          : LocalHubBootstrapStage.idle,
      savedProfiles: profiles,
      localPreferences: localPrefs,
    );
  }

  /// The live client while connected (null otherwise).
  SuperAgentTransport? get client => _client;

  /// Narrow domain repositories for the active connected Hub session.
  HubRepositories? get repositories {
    final active = _client;
    if (active == null) {
      _reposClient = null;
      _repositories = null;
      return null;
    }
    if (!identical(_reposClient, active)) {
      _reposClient = active;
      _repositories = HubRepositories.fromTransport(active);
    }
    return _repositories;
  }

  /// UI action stream forwarded from the active Hub transport so UI views
  /// never import [SuperAgentTransport].
  Stream<UiActionEvent> get uiActions {
    _syncUiActionsBridge(_client);
    return _uiActionsController.stream;
  }

  void _syncUiActionsBridge(SuperAgentTransport? active) {
    if (identical(_uiActionsClient, active)) return;
    _uiActionsClient = active;
    final prev = _uiActionsSub;
    _uiActionsSub = null;
    if (prev != null) {
      unawaited(prev.cancel());
    }
    if (active != null && !_uiActionsController.isClosed) {
      _uiActionsSub = active.uiActions.listen((event) {
        if (!_uiActionsController.isClosed) {
          _uiActionsController.add(event);
        }
      });
    }
  }

  void _bindWebSocketState(SuperAgentTransport? active) {
    if (identical(_wsStateClient, active)) return;
    _wsStateClient = active;
    _wsNeedsRecoveryResync = false;
    final prev = _wsStateSub;
    _wsStateSub = null;
    if (prev != null) {
      unawaited(prev.cancel());
    }
    if (active != null && !isClosed) {
      _wsStateSub = active.webSocketStates.listen((wsState) {
        if (!isClosed && identical(_client, active)) {
          add(ConnectionWebSocketStateChanged(wsState));
        }
      });
    }
  }

  void _syncWsStatusBridge(SuperAgentTransport? active) {
    if (identical(_wsStatusClient, active)) return;
    _wsStatusClient = active;
    final prev = _wsStatusSub;
    _wsStatusSub = null;
    if (prev != null) {
      unawaited(prev.cancel());
    }
    if (active != null && !isClosed) {
      _wsStatusSub = active.webSocketConnectedChanges.listen((connected) {
        if (!isClosed && identical(_client, active)) {
          add(ConnectionWebSocketStatusChanged(connected));
        }
      });
    }
  }

  @override
  void onChange(Change<HubConnectionState> change) {
    super.onChange(change);
    final active = change.nextState.isConnected ? _client : null;
    _syncUiActionsBridge(active);
    _syncWsStatusBridge(active);
    _bindWebSocketState(active);
  }

  HubConnectionSession _toSession(HubConnectionState s) {
    final active = s.isConnected ? _client : null;
    if (active == null) {
      return HubConnectionSession.disconnected(
        hubUrl: s.hubUrl,
        syncGeneration: s.syncGeneration,
        isForeground: s.isForeground,
        routerHistoryStorage: _storage,
      );
    }
    return HubConnectionSession(
      isConnected: true,
      isWebSocketConnected: active.isWebSocketConnected,
      isForeground: s.isForeground,
      syncGeneration: s.syncGeneration,
      hubUrl: s.hubUrl,
      isAdmin: s.user?.admin ?? false,
      userLogin: s.user?.login,
      clientSessionId: active.clientSessionId,
      repositories: repositories,
      hubChanges: active.hubChanges,
      uiActions: uiActions,
      previewLogStream: active.previewLogStream,
      routerHistoryStorage: _storage,
    );
  }

  @override
  HubConnectionSession get currentSession => _toSession(state);

  @override
  Stream<HubConnectionSession> get sessionStream => stream.map(_toSession);

  @override
  Stream<HubChangeEvent> get localChanges => _localChangesController.stream;

  @override
  void reportError(String message) {
    if (!isClosed) add(ConnectionErrorReported(message));
  }

  @override
  void clearError() {
    if (!isClosed) add(const ConnectionErrorCleared());
  }

  @override
  void requestHealthRefresh() {
    if (!isClosed && state.isConnected) {
      add(const ConnectionHealthCheckTicked(forceHealthRefresh: true));
    }
  }

  @override
  void emitLocalChange(HubChangeEvent event) {
    if (!_localChangesController.isClosed) {
      _localChangesController.add(event);
    }
  }

  /// Where the session persists its config and per-Hub router history.
  ConnectionStorage? get storage => _storage;

  /// Narrow UI preferences storage port for [ShellLayoutCubit].
  UiPreferencesStorage? get uiPreferencesStorage => _storage;

  /// Narrow Router history storage port for [MainSessionBloc].
  RouterHistoryStorage? get routerHistoryStorage => _storage;

  /// Reveals a local Hub file (such as `hub.log`) in the OS file manager.
  Future<bool> revealLocalPath(String path) =>
      _localHubSupervisor.revealPath(path);

  void _startHealthCheck() {
    _healthTimer?.cancel();
    _healthTimer = null;
    final interval = healthCheckInterval;
    if (interval == null ||
        isClosed ||
        _healthCheckInFlight ||
        !state.isConnected ||
        !state.isForeground) {
      return;
    }
    _healthTimer = Timer(interval, () {
      _healthTimer = null;
      if (isClosed || !state.isConnected || !state.isForeground) return;
      add(const ConnectionHealthCheckTicked());
    });
  }

  void _stopHealthCheck() {
    _healthTimer?.cancel();
    _healthTimer = null;
  }

  /// 5xx, timeouts, and non-API failures mean the Hub did not answer; a 4xx
  /// means it answered and rejected us (e.g. revoked token) — still reachable.
  bool _isConnectivityError(Object e) =>
      e is! SuperAgentApiException || e.status >= 500 || e.status == 408;

  Future<void> _onBootstrapped(
    ConnectionBootstrapped event,
    Emitter<HubConnectionState> emit,
  ) async {
    if (!_localHubSupervisor.isSupported) {
      final config = _storage?.load();
      if (config != null && config.isConfigured) {
        add(ConnectionRequested(hubUrl: config.hubUrl, token: config.token));
      }
      return;
    }

    await _localHubSupervisor.syncQuitPolicy(
      stopOnQuit: state.localPreferences.stopManagedHubOnQuit,
    );

    if (state.mode == HubConnectionMode.remote) {
      final config = _storage?.load();
      if (config != null && config.isConfigured) {
        add(
          ConnectionRequested(
            hubUrl: config.hubUrl,
            token: config.token,
            mode: HubConnectionMode.remote,
          ),
        );
      }
      return;
    }

    if (state.localPreferences.autoStartOnLaunch) {
      add(const LocalHubConnectRequested());
    } else {
      add(const LocalHubStatusInspected());
    }
  }

  Future<void> _onLocalHubStatusInspected(
    LocalHubStatusInspected event,
    Emitter<HubConnectionState> emit,
  ) async {
    if (!_localHubSupervisor.isSupported) return;
    final inspection = await _localHubSupervisor.inspect(
      prefs: state.localPreferences,
    );
    emit(
      state.copyWith(
        localInspection: inspection,
        localOwnership: inspection.running
            ? inspection.ownership
            : LocalHubOwnership.none,
        localLogFile: inspection.logFile,
      ),
    );
  }

  Future<void> _onLocalHubConnectRequested(
    LocalHubConnectRequested event,
    Emitter<HubConnectionState> emit,
  ) async {
    if (!_localHubSupervisor.isSupported) return;
    final epoch = ++_bootstrapEpoch;
    final isSwitching = state.canCancelSwitch;
    emit(
      state.copyWith(
        phase: isSwitching ? null : HubConnectionPhase.connecting,
        switchConnecting: isSwitching ? true : false,
        mode: isSwitching ? null : HubConnectionMode.local,
        localBootstrapStage: LocalHubBootstrapStage.checking,
        clearError: true,
        clearLocalFailure: true,
        clearLocalLogTail: true,
      ),
    );

    final inspection = await _localHubSupervisor.inspect(
      prefs: state.localPreferences,
      portOverride: event.portOverride,
    );
    if (epoch != _bootstrapEpoch) return;

    emit(
      state.copyWith(
        localInspection: inspection,
        hubUrl: isSwitching ? null : inspection.hubUrl,
        localLogFile: inspection.logFile,
      ),
    );

    if (!inspection.initialized && !inspection.running) {
      if (inspection.failureKind != null) {
        emit(
          state.copyWith(
            phase: isSwitching ? null : HubConnectionPhase.error,
            switchConnecting: false,
            localBootstrapStage: LocalHubBootstrapStage.failed,
            localFailureKind: inspection.failureKind,
            errorMessage: inspection.errorMessage ?? '本机环境检查未通过',
          ),
        );
        return;
      }
      emit(
        state.copyWith(
          phase: isSwitching ? null : HubConnectionPhase.disconnected,
          switchConnecting: false,
          localBootstrapStage: LocalHubBootstrapStage.needsInit,
        ),
      );
      return;
    }

    if (inspection.portOccupiedByOther) {
      emit(
        state.copyWith(
          phase: isSwitching ? null : HubConnectionPhase.error,
          switchConnecting: false,
          localBootstrapStage: LocalHubBootstrapStage.failed,
          localFailureKind: LocalHubFailureKind.portConflict,
          errorMessage:
              inspection.errorMessage ?? '本机端口 ${inspection.port} 已被其他程序占用',
        ),
      );
      return;
    }

    if (!inspection.running && inspection.failureKind != null) {
      emit(
        state.copyWith(
          phase: isSwitching ? null : HubConnectionPhase.error,
          switchConnecting: false,
          localBootstrapStage: LocalHubBootstrapStage.failed,
          localFailureKind: inspection.failureKind,
          errorMessage: inspection.errorMessage ?? '无法启动本机 SuperAgent 服务',
        ),
      );
      return;
    }

    if (!inspection.running) {
      emit(
        state.copyWith(localBootstrapStage: LocalHubBootstrapStage.starting),
      );
    }

    final ensured = await _localHubSupervisor.ensureRunning(
      prefs: state.localPreferences,
      portOverride: event.portOverride,
    );
    if (epoch != _bootstrapEpoch) return;

    if (!ensured.ok) {
      emit(
        state.copyWith(
          phase: isSwitching ? null : HubConnectionPhase.error,
          switchConnecting: false,
          localBootstrapStage: LocalHubBootstrapStage.failed,
          localFailureKind: ensured.failureKind ?? LocalHubFailureKind.unknown,
          localLogTail: ensured.logTail,
          localLogFile: ensured.logFile,
          errorMessage: ensured.errorMessage ?? '无法启动本机 SuperAgent 服务',
        ),
      );
      return;
    }

    await _localHubSupervisor.syncQuitPolicy(
      stopOnQuit: state.localPreferences.stopManagedHubOnQuit,
    );
    if (epoch != _bootstrapEpoch) return;

    emit(
      state.copyWith(
        hubUrl: isSwitching ? null : ensured.hubUrl,
        localBootstrapStage: LocalHubBootstrapStage.connecting,
        localOwnership: isSwitching ? null : ensured.ownership,
        localLogFile: ensured.logFile,
        localMainSessionStatus: ensured.mainSessionStatus,
        localDegradedReasons: ensured.degradedReasons.isNotEmpty
            ? ensured.degradedReasons
            : (ensured.mainSessionStatus == 'active' ? const [] : null),
      ),
    );

    final creds = await _resolveLocalCredentials(ensured.hubUrl);
    if (epoch != _bootstrapEpoch) return;

    if (creds == null || creds.token.trim().isEmpty) {
      emit(
        state.copyWith(
          phase: isSwitching ? null : HubConnectionPhase.error,
          switchConnecting: false,
          localBootstrapStage: LocalHubBootstrapStage.failed,
          localFailureKind: LocalHubFailureKind.configError,
          errorMessage: '未找到本机访问令牌（client.json），请运行 `superagent init --force` 或切换到其他服务手动输入 Token。',
        ),
      );
      return;
    }

    await _connectAndVerify(
      emit: emit,
      epoch: epoch,
      hubUrl: ensured.hubUrl,
      token: creds.token,
      mode: HubConnectionMode.local,
      ownership: ensured.ownership,
      allowLocalTokenRefreshOn401: true,
      logFile: ensured.logFile,
      portOverride: ensured.port,
    );
  }

  Future<ConnectionConfig?> _resolveLocalCredentials(
    String targetHubUrl,
  ) async {
    final fromFile = await _localHubSupervisor.readLocalCredentials(
      prefs: state.localPreferences,
    );
    if (fromFile != null && fromFile.token.trim().isNotEmpty) {
      return ConnectionConfig(
        hubUrl: targetHubUrl,
        token: fromFile.token.trim(),
      );
    }
    final localProfile = state.savedProfiles
        .where((p) => p.id == HubProfile.localDefaultId)
        .firstOrNull;
    if (localProfile != null && localProfile.token.trim().isNotEmpty) {
      return ConnectionConfig(
        hubUrl: targetHubUrl,
        token: localProfile.token.trim(),
      );
    }
    final legacy = _storage?.load();
    if (legacy != null &&
        legacy.token.trim().isNotEmpty &&
        NativeDirectoryPicker.isLoopbackHubUrl(legacy.hubUrl)) {
      return ConnectionConfig(hubUrl: targetHubUrl, token: legacy.token.trim());
    }
    return null;
  }

  Future<void> _onLocalHubInitializeAndStartRequested(
    LocalHubInitializeAndStartRequested event,
    Emitter<HubConnectionState> emit,
  ) async {
    if (!_localHubSupervisor.isSupported) return;
    final epoch = ++_bootstrapEpoch;
    final isSwitching = state.canCancelSwitch;
    emit(
      state.copyWith(
        phase: isSwitching ? null : HubConnectionPhase.connecting,
        switchConnecting: isSwitching ? true : false,
        mode: isSwitching ? null : HubConnectionMode.local,
        localBootstrapStage: LocalHubBootstrapStage.initializing,
        clearError: true,
        clearLocalFailure: true,
        clearLocalLogTail: true,
      ),
    );

    final initRes = await _localHubSupervisor.initialize(
      prefs: state.localPreferences,
      portOverride: event.portOverride,
    );
    if (epoch != _bootstrapEpoch) return;

    if (!initRes.ok) {
      emit(
        state.copyWith(
          phase: isSwitching ? null : HubConnectionPhase.error,
          switchConnecting: false,
          localBootstrapStage: LocalHubBootstrapStage.failed,
          localFailureKind: initRes.failureKind ?? LocalHubFailureKind.unknown,
          localLogTail: initRes.logTail,
          localLogFile: initRes.logFile,
          errorMessage: initRes.errorMessage ?? '初始化本机 SuperAgent 失败',
        ),
      );
      return;
    }

    if (initRes.mainSessionStatus != null ||
        initRes.degradedReasons.isNotEmpty) {
      emit(
        state.copyWith(
          localMainSessionStatus: initRes.mainSessionStatus,
          localDegradedReasons: initRes.degradedReasons,
        ),
      );
    }

    add(LocalHubConnectRequested(portOverride: event.portOverride));
  }

  Future<void> _onLocalHubRestartRequested(
    LocalHubRestartRequested event,
    Emitter<HubConnectionState> emit,
  ) async {
    if (!_localHubSupervisor.isSupported) return;
    final wasConnected = state.isConnected;
    final epoch = ++_bootstrapEpoch;

    if (!wasConnected) {
      emit(
        state.copyWith(
          phase: HubConnectionPhase.connecting,
          mode: HubConnectionMode.local,
          localBootstrapStage: LocalHubBootstrapStage.starting,
          clearError: true,
          clearLocalFailure: true,
          clearLocalLogTail: true,
        ),
      );
    } else {
      emit(state.copyWith(checkingHealth: true, clearError: true));
    }

    final res = await _localHubSupervisor.restart(
      prefs: state.localPreferences,
      portOverride: event.portOverride,
    );
    if (isClosed || epoch != _bootstrapEpoch) return;

    if (!res.ok) {
      final updatedOwnership = res.ownership != LocalHubOwnership.none
          ? res.ownership
          : null;
      if (wasConnected) {
        emit(
          state.copyWith(
            checkingHealth: false,
            localOwnership: updatedOwnership,
            errorMessage: res.errorMessage ?? '重启本机服务失败',
            localLogTail: res.logTail,
            localLogFile: res.logFile,
          ),
        );
      } else {
        emit(
          state.copyWith(
            phase: HubConnectionPhase.error,
            localBootstrapStage: LocalHubBootstrapStage.failed,
            localFailureKind: res.failureKind ?? LocalHubFailureKind.unknown,
            localOwnership: updatedOwnership,
            localLogTail: res.logTail,
            localLogFile: res.logFile,
            errorMessage: res.errorMessage ?? '重启本机服务失败',
          ),
        );
      }
      return;
    }

    await _localHubSupervisor.syncQuitPolicy(
      stopOnQuit: state.localPreferences.stopManagedHubOnQuit,
    );
    if (isClosed || epoch != _bootstrapEpoch) return;
    final inspection = await _localHubSupervisor.inspect(
      prefs: state.localPreferences,
      portOverride: event.portOverride,
    );
    if (isClosed || epoch != _bootstrapEpoch) return;

    emit(
      state.copyWith(
        localOwnership: res.ownership,
        localInspection: inspection,
        localLogFile: res.logFile,
        localMainSessionStatus:
            res.mainSessionStatus ?? inspection.mainSessionStatus,
        localDegradedReasons: res.degradedReasons.isNotEmpty
            ? res.degradedReasons
            : inspection.degradedReasons,
        clearLocalDegradedStatus:
            (res.mainSessionStatus ?? inspection.mainSessionStatus) == 'active',
        checkingHealth: false,
      ),
    );

    if (wasConnected && state.isLocalMode) {
      add(const ConnectionRefreshed());
    } else if (!wasConnected) {
      add(LocalHubConnectRequested(portOverride: event.portOverride));
    }
  }

  Future<void> _onLocalHubStopRequested(
    LocalHubStopRequested event,
    Emitter<HubConnectionState> emit,
  ) async {
    if (!_localHubSupervisor.isSupported) return;
    final res = await _localHubSupervisor.stop(prefs: state.localPreferences);
    if (isClosed) return;
    if (!res.ok) {
      emit(
        state.copyWith(
          localOwnership: res.ownership != LocalHubOwnership.none
              ? res.ownership
              : null,
          errorMessage: res.errorMessage ?? '停止本机服务失败',
        ),
      );
      return;
    }
    final inspection = await _localHubSupervisor.inspect(
      prefs: state.localPreferences,
    );
    if (isClosed) return;
    if (state.isConnected && state.isLocalMode) {
      _stopHealthCheck();
      await _client?.close();
      _client = null;
      if (isClosed) return;
      emit(
        state.copyWith(
          phase: HubConnectionPhase.disconnected,
          clearUser: true,
          localBootstrapStage: LocalHubBootstrapStage.idle,
          localOwnership: LocalHubOwnership.none,
          localInspection: inspection,
          clearError: true,
        ),
      );
    } else {
      emit(
        state.copyWith(
          localOwnership: LocalHubOwnership.none,
          localInspection: inspection,
          clearError: true,
        ),
      );
    }
  }

  Future<void> _onLocalHubAutoStartCancelled(
    LocalHubAutoStartCancelled event,
    Emitter<HubConnectionState> emit,
  ) async {
    _bootstrapEpoch++;
    if (state.canCancelSwitch) {
      emit(
        state.copyWith(
          switchConnecting: false,
          localBootstrapStage: LocalHubBootstrapStage.idle,
          clearError: true,
          clearLocalFailure: true,
          clearLocalLogTail: true,
        ),
      );
      return;
    }
    emit(
      state.copyWith(
        phase: HubConnectionPhase.disconnected,
        mode: HubConnectionMode.remote,
        localBootstrapStage: LocalHubBootstrapStage.idle,
        clearError: true,
        clearLocalFailure: true,
        clearLocalLogTail: true,
      ),
    );
  }

  Future<void> _onLocalHubPreferencesUpdated(
    LocalHubPreferencesUpdated event,
    Emitter<HubConnectionState> emit,
  ) async {
    await _storage?.saveLocalHubPreferences(event.preferences);
    await _localHubSupervisor.syncQuitPolicy(
      stopOnQuit: event.preferences.stopManagedHubOnQuit,
    );
    emit(state.copyWith(localPreferences: event.preferences));
    if (_localHubSupervisor.isSupported) {
      add(const LocalHubStatusInspected());
    }
  }

  Future<void> _onProfileRemoved(
    ConnectionProfileRemoved event,
    Emitter<HubConnectionState> emit,
  ) async {
    final next =
        await _storage?.deleteProfile(event.profileId) ??
        state.savedProfiles.where((p) => p.id != event.profileId).toList();
    emit(state.copyWith(savedProfiles: next));
  }

  Future<void> _onSwitchRequested(
    ConnectionSwitchRequested event,
    Emitter<HubConnectionState> emit,
  ) async {
    _bootstrapEpoch++;
    if (state.isConnected) {
      _switchOrigin = (
        mode: state.mode,
        hubUrl: state.hubUrl,
        token: state.token,
        ownership: state.localOwnership,
      );
      emit(
        state.copyWith(
          switchingHub: true,
          switchConnecting: false,
          localBootstrapStage: LocalHubBootstrapStage.idle,
          clearError: true,
          clearLocalFailure: true,
          clearLocalLogTail: true,
        ),
      );
    } else {
      _stopHealthCheck();
      await _client?.close();
      _client = null;
      emit(
        state.copyWith(
          phase: HubConnectionPhase.disconnected,
          clearUser: true,
          switchingHub: false,
          switchConnecting: false,
          localBootstrapStage: LocalHubBootstrapStage.idle,
          clearError: true,
          clearLocalFailure: true,
          clearLocalLogTail: true,
        ),
      );
    }
    if (_localHubSupervisor.isSupported) {
      add(const LocalHubStatusInspected());
    }
  }

  Future<void> _onSwitchCancelled(
    ConnectionSwitchCancelled event,
    Emitter<HubConnectionState> emit,
  ) async {
    _bootstrapEpoch++;
    final origin = _switchOrigin;
    _switchOrigin = null;
    emit(
      state.copyWith(
        switchingHub: false,
        switchConnecting: false,
        mode: origin?.mode,
        hubUrl: origin?.hubUrl,
        token: origin?.token,
        localOwnership: origin?.ownership,
        localBootstrapStage: LocalHubBootstrapStage.idle,
        clearError: true,
        clearLocalFailure: true,
        clearLocalLogTail: true,
      ),
    );
  }

  Future<void> _onConnectRequested(
    ConnectionRequested event,
    Emitter<HubConnectionState> emit,
  ) async {
    final epoch = ++_bootstrapEpoch;
    final isSwitching = state.canCancelSwitch;
    final hubUrl = normalizeHubUrl(event.hubUrl);
    final token = event.token.trim();
    if (hubUrl.isEmpty || token.isEmpty) {
      emit(
        state.copyWith(
          phase: isSwitching ? null : HubConnectionPhase.error,
          switchConnecting: false,
          hubUrl: isSwitching ? null : hubUrl,
          token: isSwitching ? null : token,
          mode: isSwitching ? null : event.mode,
          localBootstrapStage: LocalHubBootstrapStage.idle,
          errorMessage: '请填写 Hub 地址与访问令牌（Bearer Token）',
        ),
      );
      return;
    }

    if (event.mode == HubConnectionMode.remote &&
        !_isManagedLocalHubUrl(hubUrl)) {
      final matchesLocalToken = await _matchesLocalHubToken(token);
      if (isClosed || epoch != _bootstrapEpoch) return;
      if (matchesLocalToken) {
        emit(
          state.copyWith(
            phase: isSwitching ? null : HubConnectionPhase.error,
            switchConnecting: false,
            hubUrl: isSwitching ? null : hubUrl,
            token: isSwitching ? null : '',
            mode: isSwitching ? null : event.mode,
            localBootstrapStage: LocalHubBootstrapStage.idle,
            errorMessage: '检测到正在向远程地址发送本机服务访问令牌，已拦截该连接请求。请填写目标远程服务的访问令牌。',
          ),
        );
        return;
      }
    }

    emit(
      state.copyWith(
        phase: isSwitching ? null : HubConnectionPhase.connecting,
        switchConnecting: isSwitching ? true : false,
        hubUrl: isSwitching ? null : hubUrl,
        token: isSwitching ? null : token,
        mode: isSwitching ? null : event.mode,
        localBootstrapStage: LocalHubBootstrapStage.idle,
        clearError: true,
        clearLocalFailure: true,
        clearLocalLogTail: true,
      ),
    );

    await _connectAndVerify(
      emit: emit,
      epoch: epoch,
      hubUrl: hubUrl,
      token: token,
      mode: event.mode,
      profileName: event.profileName,
      ownership: event.mode == HubConnectionMode.local
          ? state.localOwnership
          : LocalHubOwnership.none,
      allowLocalTokenRefreshOn401: false,
    );
  }

  Future<void> _connectAndVerify({
    required Emitter<HubConnectionState> emit,
    required int epoch,
    required String hubUrl,
    required String token,
    required HubConnectionMode mode,
    required LocalHubOwnership ownership,
    required bool allowLocalTokenRefreshOn401,
    String? profileName,
    String? logFile,
    int? portOverride,
  }) async {
    final isSwitching = state.canCancelSwitch;
    final previousClient = _client;
    if (!isSwitching) {
      _stopHealthCheck();
      await previousClient?.close();
      _client = null;
    }
    var activeToken = token;
    var nextClient = _clientFactory(baseUrl: hubUrl, token: activeToken);
    if (!isSwitching) {
      _client = nextClient;
    }
    // The build identity needs no token, so read it before authenticating: a rejected token still
    // leaves the connect page showing which Hub answered.
    final hubBuild = await _readHubBuild(nextClient);

    try {
      HubUser user;
      try {
        user = await nextClient.whoami();
      } on SuperAgentApiException catch (e) {
        if (e.status == 401 && allowLocalTokenRefreshOn401) {
          final refreshed = await _localHubSupervisor.readLocalCredentials(
            prefs: state.localPreferences,
          );
          if (refreshed != null &&
              refreshed.token.trim().isNotEmpty &&
              refreshed.token.trim() != activeToken) {
            await nextClient.close();
            activeToken = refreshed.token.trim();
            nextClient = _clientFactory(baseUrl: hubUrl, token: activeToken);
            if (!isSwitching) {
              _client = nextClient;
            }
            user = await nextClient.whoami();
          } else {
            rethrow;
          }
        } else {
          rethrow;
        }
      }

      if (epoch != _bootstrapEpoch) {
        await nextClient.close();
        if (!isSwitching && identical(_client, nextClient)) _client = null;
        return;
      }

      final status = await nextClient.status();
      if (epoch != _bootstrapEpoch) {
        await nextClient.close();
        if (!isSwitching && identical(_client, nextClient)) _client = null;
        return;
      }

      if (isSwitching) {
        _switchOrigin = null;
        _stopHealthCheck();
        _bindWebSocketState(null);
        await previousClient?.close();
        _client = nextClient;
        // Flush ConnectionFollower caches from the previous Hub before syncing the new one.
        emit(
          state.copyWith(
            phase: HubConnectionPhase.connecting,
            webSocketState: WebSocketConnectionState.disconnected,
            clearUser: true,
            switchingHub: false,
            switchConnecting: false,
          ),
        );
      }

      final skipDuplicateLocalRemoteProfile =
          mode == HubConnectionMode.remote && _isManagedLocalHubUrl(hubUrl);
      await _storage?.save(
        ConnectionConfig(hubUrl: hubUrl, token: activeToken),
      );
      if (!skipDuplicateLocalRemoteProfile) {
        await _storage?.saveActiveMode(mode);
      }

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      final List<HubProfile> updatedProfiles;
      if (skipDuplicateLocalRemoteProfile) {
        updatedProfiles = state.savedProfiles;
      } else {
        final profile = mode == HubConnectionMode.local
            ? HubProfile(
                id: HubProfile.localDefaultId,
                name: '本机服务',
                mode: HubConnectionMode.local,
                hubUrl: hubUrl,
                token: activeToken,
                dataDir: state.localPreferences.dataDir,
                lastConnectedAtMs: nowMs,
              )
            : HubProfile(
                id: 'remote:${Uri.encodeComponent(hubUrl)}',
                name: (profileName != null && profileName.trim().isNotEmpty)
                    ? profileName.trim()
                    : _deriveProfileName(hubUrl),
                mode: HubConnectionMode.remote,
                hubUrl: hubUrl,
                token: activeToken,
                lastConnectedAtMs: nowMs,
              );
        updatedProfiles =
            await _storage?.upsertProfile(profile) ?? state.savedProfiles;
      }

      LocalHubInspection? refreshedInspection = state.localInspection;
      if (mode == HubConnectionMode.local && _localHubSupervisor.isSupported) {
        final activePort = portOverride ?? _extractPort(hubUrl);
        refreshedInspection = await _localHubSupervisor.inspect(
          prefs: state.localPreferences,
          portOverride: activePort,
        );
      }

      _bindWebSocketState(nextClient);
      emit(
        state.copyWith(
          phase: HubConnectionPhase.connected,
          hubUrl: hubUrl,
          token: activeToken,
          user: user,
          hubStatus: status,
          hubBuild: hubBuild,
          hubBuildUrl: hubUrl,
          clearHubBuild: hubBuild == null,
          hubReachable: true,
          webSocketState: nextClient.webSocketState,
          isWebSocketConnected: nextClient.isWebSocketConnected,
          syncGeneration: state.syncGeneration + 1,
          mode: mode,
          switchingHub: false,
          switchConnecting: false,
          localBootstrapStage: LocalHubBootstrapStage.idle,
          localOwnership: ownership,
          localInspection: refreshedInspection,
          localLogFile: logFile ?? refreshedInspection?.logFile,
          savedProfiles: updatedProfiles,
          clearError: true,
          clearLocalFailure: true,
          clearLocalLogTail: true,
        ),
      );
      _startHealthCheck();
      unawaited(nextClient.connectWebSocket().catchError((_) {}));
    } catch (e) {
      await nextClient.close();
      if (!isSwitching && identical(_client, nextClient)) _client = null;
      if (epoch != _bootstrapEpoch) return;
      emit(
        state.copyWith(
          phase: isSwitching ? null : HubConnectionPhase.error,
          clearUser: !isSwitching,
          switchConnecting: false,
          hubBuild: hubBuild,
          hubBuildUrl: hubUrl,
          clearHubBuild: hubBuild == null,
          localBootstrapStage: mode == HubConnectionMode.local
              ? LocalHubBootstrapStage.failed
              : LocalHubBootstrapStage.idle,
          errorMessage: formatHubError(e, fallbackPrefix: '无法连接到 Hub'),
        ),
      );
    }
  }

  Future<bool> _matchesLocalHubToken(String token) async {
    if (token.isEmpty) return false;
    if (state.mode == HubConnectionMode.local && state.token.trim() == token) {
      return true;
    }
    if (_switchOrigin?.mode == HubConnectionMode.local &&
        _switchOrigin!.token.trim() == token) {
      return true;
    }
    for (final profile in state.savedProfiles) {
      if (profile.mode == HubConnectionMode.local &&
          profile.token.trim() == token) {
        return true;
      }
    }
    if (_localHubSupervisor.isSupported) {
      final localCreds = await _localHubSupervisor.readLocalCredentials(
        prefs: state.localPreferences,
      );
      if (localCreds != null && localCreds.token.trim() == token) {
        return true;
      }
    }
    return false;
  }

  bool _isManagedLocalHubUrl(String hubUrl) {
    if (!_localHubSupervisor.isSupported) return false;
    if (!NativeDirectoryPicker.isLoopbackHubUrl(hubUrl)) return false;
    final candidateUri = Uri.tryParse(normalizeHubUrl(hubUrl));
    if (candidateUri == null) return false;
    final candidatePort = candidateUri.hasPort
        ? candidateUri.port
        : (candidateUri.scheme == 'https' ? 443 : 80);

    final knownLocalUrls = <String>{
      if (state.localInspection != null) state.localInspection!.hubUrl,
      for (final p in state.savedProfiles)
        if (p.mode == HubConnectionMode.local) p.hubUrl,
      AppDefaults.defaultHubUrl,
    };
    for (final localUrl in knownLocalUrls) {
      final localUri = Uri.tryParse(normalizeHubUrl(localUrl));
      if (localUri == null) continue;
      final localPort = localUri.hasPort
          ? localUri.port
          : (localUri.scheme == 'https' ? 443 : 80);
      if (candidateUri.scheme == localUri.scheme &&
          candidatePort == localPort) {
        return true;
      }
    }
    return false;
  }

  int? _extractPort(String hubUrl) {
    final uri = Uri.tryParse(hubUrl);
    if (uri == null || !uri.hasPort || uri.port < 1 || uri.port > 65535) {
      return null;
    }
    return uri.port;
  }

  String _deriveProfileName(String hubUrl) {
    final uri = Uri.tryParse(hubUrl);
    if (uri == null || uri.host.isEmpty) return hubUrl;
    return uri.hasPort ? '${uri.host}:${uri.port}' : uri.host;
  }

  /// The Hub's build identity, or null when it cannot be read: an unreachable Hub must never leave
  /// a stale version on screen.
  Future<HubBuildInfo?> _readHubBuild(SuperAgentTransport client) async {
    try {
      return await client.health();
    } catch (_) {
      return null;
    }
  }

  Future<void> _onHubBuildProbed(
    ConnectionHubBuildProbed event,
    Emitter<HubConnectionState> emit,
  ) async {
    final hubUrl = normalizeHubUrl(state.hubUrl);
    if (hubUrl.isEmpty) return;
    final probe = _clientFactory(baseUrl: hubUrl, token: '');
    final hubBuild = await _readHubBuild(probe);
    await probe.close();
    emit(
      state.copyWith(
        hubBuild: hubBuild,
        hubBuildUrl: hubUrl,
        clearHubBuild: hubBuild == null,
      ),
    );
  }

  Future<void> _onRefreshed(
    ConnectionRefreshed event,
    Emitter<HubConnectionState> emit,
  ) async {
    final active = _client;
    if (active == null || !state.isConnected) return;
    try {
      final status = await active.status();
      if (!active.isWebSocketConnected) {
        unawaited(active.connectWebSocket().catchError((_) {}));
      }
      // A refresh also follows a Hub restart, so re-read which build is answering.
      final hubBuild = await _readHubBuild(active);
      emit(
        state.copyWith(
          hubStatus: status,
          hubBuild: hubBuild,
          hubBuildUrl: normalizeHubUrl(state.hubUrl),
          clearHubBuild: hubBuild == null,
          hubReachable: true,
          syncGeneration: state.syncGeneration + 1,
          clearError: true,
        ),
      );
    } catch (e) {
      emit(
        state.copyWith(
          errorMessage: formatHubError(e, fallbackPrefix: '刷新失败'),
          // A failed manual refresh means the probe would fail too; mark the
          // Hub unreachable right away instead of waiting for the next tick.
          hubReachable: !_isConnectivityError(e),
        ),
      );
    }
  }

  Future<void> _onWebSocketStateChanged(
    ConnectionWebSocketStateChanged event,
    Emitter<HubConnectionState> emit,
  ) async {
    if (!state.isConnected) return;
    final nextWsState = event.webSocketState;
    if (nextWsState == WebSocketConnectionState.disconnected ||
        nextWsState == WebSocketConnectionState.degraded) {
      _wsNeedsRecoveryResync = true;
    }
    final recovered =
        nextWsState == WebSocketConnectionState.connected &&
        _wsNeedsRecoveryResync;
    if (recovered) {
      _wsNeedsRecoveryResync = false;
    }
    final nextConnected = nextWsState == WebSocketConnectionState.connected;
    if (state.webSocketState != nextWsState ||
        state.isWebSocketConnected != nextConnected) {
      emit(
        state.copyWith(
          webSocketState: nextWsState,
          isWebSocketConnected: nextConnected,
        ),
      );
    }
    if (recovered) {
      add(const ConnectionRefreshed());
    }
  }

  Future<void> _onHealthCheckTicked(
    ConnectionHealthCheckTicked event,
    Emitter<HubConnectionState> emit,
  ) async {
    final active = _client;
    if (active == null || !state.isConnected) return;
    if (_healthCheckInFlight) {
      if (event.forceHealthRefresh) {
        _healthCheckQueued = true;
        _healthCheckQueuedForceBuild = true;
      }
      return;
    }
    _stopHealthCheck();
    _healthCheckInFlight = true;
    final wasUnreachable = !state.hubReachable;
    if (wasUnreachable) {
      emit(state.copyWith(checkingHealth: true));
    }
    try {
      final status = await active.status();
      if (!identical(_client, active) || !state.isConnected) return;
      HubBuildInfo? refreshedBuild;
      if (event.forceHealthRefresh ||
          state.isMainSessionDegraded ||
          state.hubBuild == null) {
        try {
          refreshedBuild = await active.health();
        } catch (_) {
          // Best-effort: older Hubs may not return build fields.
        }
        if (!identical(_client, active) || !state.isConnected) return;
      }
      final wsState = active.webSocketState;
      if (!active.isWebSocketConnected) {
        unawaited(active.connectWebSocket().catchError((_) {}));
      }
      final becameActive = refreshedBuild?.mainSessionStatus == 'active';
      emit(
        state.copyWith(
          hubStatus: status,
          hubBuild: refreshedBuild,
          hubBuildUrl: refreshedBuild != null ? state.hubUrl : null,
          localMainSessionStatus: becameActive ? 'active' : null,
          localDegradedReasons: becameActive ? const [] : null,
          hubReachable: true,
          checkingHealth: false,
          webSocketState: wsState,
          isWebSocketConnected: active.isWebSocketConnected,
          // Errors raised during an outage are connectivity noise; clear them
          // on recovery but never swallow errors from normal operation.
          clearError: wasUnreachable,
        ),
      );
      // Pull fresh data once after an HTTP outage recovery. WebSocket recovery
      // resyncs are triggered by `_onWebSocketStateChanged` when the socket
      // transitions back to `connected`.
      if (wasUnreachable) {
        add(const ConnectionRefreshed());
      }
    } catch (e) {
      if (!identical(_client, active) || !state.isConnected) return;
      emit(
        state.copyWith(
          hubReachable: !_isConnectivityError(e),
          checkingHealth: false,
          isWebSocketConnected: active.isWebSocketConnected,
        ),
      );
    } finally {
      _healthCheckInFlight = false;
      final runFollowUp = _healthCheckQueued;
      final forceBuild = _healthCheckQueuedForceBuild;
      _healthCheckQueued = false;
      _healthCheckQueuedForceBuild = false;
      if (!isClosed && state.isConnected) {
        if (runFollowUp) {
          add(ConnectionHealthCheckTicked(forceHealthRefresh: forceBuild));
        } else if (state.isForeground) {
          _startHealthCheck();
        }
      }
    }
  }

  void _onLifecycleChanged(
    ConnectionLifecycleChanged event,
    Emitter<HubConnectionState> emit,
  ) {
    if (state.isForeground == event.isForeground) return;
    emit(state.copyWith(isForeground: event.isForeground));
    if (!event.isForeground) {
      _stopHealthCheck();
      return;
    }
    if (state.isConnected && healthCheckInterval != null) {
      if (_healthCheckInFlight) return;
      add(const ConnectionHealthCheckTicked());
    }
  }

  void _onWebSocketStatusChanged(
    ConnectionWebSocketStatusChanged event,
    Emitter<HubConnectionState> emit,
  ) {
    if (!state.isConnected) return;
    if (state.isWebSocketConnected == event.isConnected) return;
    emit(state.copyWith(isWebSocketConnected: event.isConnected));
  }

  Future<void> _onPauseToggled(
    ConnectionPauseToggled event,
    Emitter<HubConnectionState> emit,
  ) async {
    final active = _client;
    if (active == null || !state.isConnected || state.isTogglingPause) return;
    emit(state.copyWith(isTogglingPause: true));
    try {
      final nextPause = !state.isPaused;
      await active.setPaused(pause: nextPause, reason: event.reason);
      final status = await active.status();
      if (isClosed || !identical(_client, active)) return;
      emit(
        state.copyWith(
          hubStatus: status,
          isTogglingPause: false,
          clearError: true,
        ),
      );
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      emit(
        state.copyWith(
          isTogglingPause: false,
          errorMessage: formatHubError(e, fallbackPrefix: '切换暂停状态失败'),
        ),
      );
    }
  }

  Future<void> _onDisconnected(
    ConnectionDisconnected event,
    Emitter<HubConnectionState> emit,
  ) async {
    _bootstrapEpoch++;
    _switchOrigin = null;
    _stopHealthCheck();
    _bindWebSocketState(null);
    await _client?.close();
    _client = null;
    await _storage?.clearToken();
    emit(
      HubConnectionState(
        phase: HubConnectionPhase.disconnected,
        hubUrl: state.hubUrl,
        token: '',
        webSocketState: WebSocketConnectionState.disconnected,
        isForeground: state.isForeground,
        syncGeneration: state.syncGeneration,
        localHubSupported: state.localHubSupported,
        mode: state.mode,
        localOwnership: state.localOwnership,
        localInspection: state.localInspection,
        localLogFile: state.localLogFile,
        savedProfiles: state.savedProfiles,
        localPreferences: state.localPreferences,
      ),
    );
  }

  @override
  Future<void> close() async {
    _bootstrapEpoch++;
    _stopHealthCheck();
    _wsStateClient = null;
    await _wsStateSub?.cancel();
    _wsStateSub = null;
    _uiActionsClient = null;
    await _uiActionsSub?.cancel();
    _uiActionsSub = null;
    _wsStatusClient = null;
    await _wsStatusSub?.cancel();
    _wsStatusSub = null;
    await _uiActionsController.close();
    await _localChangesController.close();
    _reposClient = null;
    _repositories = null;
    await _client?.close();
    return super.close();
  }
}
