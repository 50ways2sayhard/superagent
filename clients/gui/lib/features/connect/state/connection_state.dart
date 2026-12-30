import 'package:equatable/equatable.dart';

import '../../../core/config/app_defaults.dart';
import '../../../core/local_hub/local_hub_models.dart';
import '../../../core/models/hub_models.dart';

enum HubConnectionPhase { disconnected, connecting, connected, error }

/// The Hub session: who is connected where, whether the Hub answers, and the
/// shell's single error banner.
class HubConnectionState extends Equatable {
  final HubConnectionPhase phase;
  final String hubUrl;
  final String token;
  final HubUser? user;
  final HubStatus? hubStatus;

  /// Which code the Hub at [hubBuildUrl] reported; null until a probe or a
  /// connect attempt reads it.
  final HubBuildInfo? hubBuild;

  /// The Hub URL [hubBuild] was read from, so a version is never shown for
  /// another Hub.
  final String? hubBuildUrl;

  /// Whether the Hub answered the latest health probe. Flips to false when
  /// the local `serve` process (or the network path to it) goes away.
  final bool hubReachable;

  /// Realtime WebSocket transport health for the active Hub session.
  final WebSocketConnectionState webSocketState;

  /// Whether a manual/scheduled health probe is currently in flight while disconnected.
  final bool checkingHealth;

  /// Whether a Hub pause/resume toggle request is currently in flight.
  final bool isTogglingPause;

  /// Whether the active transport currently holds a live WebSocket channel.
  final bool isWebSocketConnected;

  /// Whether the application is currently in the foreground lifecycle state.
  final bool isForeground;

  /// Bumped after every successful connect or refresh. Blocs holding Hub data
  /// (tickets, main session, governance, insights) reload when it changes;
  /// see `ConnectionFollower`.
  final int syncGeneration;
  final String? errorMessage;

  // Local Hub supervision & multi-profile connection metadata.
  final bool localHubSupported;
  final HubConnectionMode mode;
  final LocalHubBootstrapStage localBootstrapStage;
  final LocalHubOwnership localOwnership;
  final LocalHubInspection? localInspection;
  final LocalHubFailureKind? localFailureKind;
  final String? localLogTail;
  final String? localLogFile;
  final String? localMainSessionStatus;
  final List<String> localDegradedReasons;
  final List<HubProfile> savedProfiles;
  final LocalHubPreferences localPreferences;
  final bool switchingHub;
  final bool switchConnecting;

  const HubConnectionState({
    this.phase = HubConnectionPhase.disconnected,
    this.hubUrl = AppDefaults.defaultHubUrl,
    this.token = '',
    this.user,
    this.hubStatus,
    this.hubBuild,
    this.hubBuildUrl,
    this.hubReachable = true,
    this.webSocketState = WebSocketConnectionState.disconnected,
    this.checkingHealth = false,
    this.isTogglingPause = false,
    this.isWebSocketConnected = false,
    this.isForeground = true,
    this.syncGeneration = 0,
    this.errorMessage,
    this.localHubSupported = false,
    this.mode = HubConnectionMode.remote,
    this.localBootstrapStage = LocalHubBootstrapStage.idle,
    this.localOwnership = LocalHubOwnership.none,
    this.localInspection,
    this.localFailureKind,
    this.localLogTail,
    this.localLogFile,
    this.localMainSessionStatus,
    this.localDegradedReasons = const [],
    this.savedProfiles = const [],
    this.localPreferences = const LocalHubPreferences(),
    this.switchingHub = false,
    this.switchConnecting = false,
  });

  bool get isConnected => phase == HubConnectionPhase.connected && user != null;
  bool get isRealtimeDegraded =>
      isConnected &&
      hubReachable &&
      (webSocketState == WebSocketConnectionState.disconnected ||
          webSocketState == WebSocketConnectionState.degraded);
  bool get isPaused => hubStatus?.isPaused ?? false;
  bool get isLocalMode => mode == HubConnectionMode.local;
  bool get canCancelSwitch => switchingHub && isConnected;
  bool get isMainSessionDegraded {
    if (hubBuild?.mainSessionStatus == 'active') return false;
    if (hubBuild?.isMainSessionDegraded == true) return true;
    if (isLocalMode) {
      if (localMainSessionStatus == 'degraded' ||
          localDegradedReasons.isNotEmpty) {
        return true;
      }
      if (localInspection?.isMainSessionDegraded == true) return true;
    }
    return false;
  }

  List<String> get degradedReasons {
    if (hubBuild?.mainSessionStatus == 'active') return const [];
    if (hubBuild != null && hubBuild!.degradedReasons.isNotEmpty) {
      return hubBuild!.degradedReasons;
    }
    if (isLocalMode) {
      if (localDegradedReasons.isNotEmpty) return localDegradedReasons;
      if (localInspection != null &&
          localInspection!.degradedReasons.isNotEmpty) {
        return localInspection!.degradedReasons;
      }
    }
    return const [];
  }

  bool get isLocalBootstrapping =>
      localBootstrapStage == LocalHubBootstrapStage.checking ||
      localBootstrapStage == LocalHubBootstrapStage.initializing ||
      localBootstrapStage == LocalHubBootstrapStage.starting ||
      localBootstrapStage == LocalHubBootstrapStage.connecting;

  List<HubProfile> get remoteProfiles =>
      savedProfiles.where((p) => p.mode == HubConnectionMode.remote).toList();

  HubConnectionState copyWith({
    HubConnectionPhase? phase,
    String? hubUrl,
    String? token,
    HubUser? user,
    bool clearUser = false,
    HubStatus? hubStatus,
    HubBuildInfo? hubBuild,
    String? hubBuildUrl,
    bool clearHubBuild = false,
    bool? hubReachable,
    WebSocketConnectionState? webSocketState,
    bool? checkingHealth,
    bool? isTogglingPause,
    bool? isWebSocketConnected,
    bool? isForeground,
    int? syncGeneration,
    String? errorMessage,
    bool clearError = false,
    bool? localHubSupported,
    HubConnectionMode? mode,
    LocalHubBootstrapStage? localBootstrapStage,
    LocalHubOwnership? localOwnership,
    LocalHubInspection? localInspection,
    bool clearLocalInspection = false,
    LocalHubFailureKind? localFailureKind,
    bool clearLocalFailure = false,
    String? localLogTail,
    bool clearLocalLogTail = false,
    String? localLogFile,
    String? localMainSessionStatus,
    List<String>? localDegradedReasons,
    bool clearLocalDegradedStatus = false,
    List<HubProfile>? savedProfiles,
    LocalHubPreferences? localPreferences,
    bool? switchingHub,
    bool? switchConnecting,
  }) {
    return HubConnectionState(
      phase: phase ?? this.phase,
      hubUrl: hubUrl ?? this.hubUrl,
      token: token ?? this.token,
      user: clearUser ? null : (user ?? this.user),
      hubStatus: hubStatus ?? this.hubStatus,
      hubBuild: clearHubBuild ? null : (hubBuild ?? this.hubBuild),
      hubBuildUrl: clearHubBuild ? null : (hubBuildUrl ?? this.hubBuildUrl),
      hubReachable: hubReachable ?? this.hubReachable,
      webSocketState: webSocketState ?? this.webSocketState,
      checkingHealth: checkingHealth ?? this.checkingHealth,
      isTogglingPause: isTogglingPause ?? this.isTogglingPause,
      isWebSocketConnected: isWebSocketConnected ?? this.isWebSocketConnected,
      isForeground: isForeground ?? this.isForeground,
      syncGeneration: syncGeneration ?? this.syncGeneration,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      localHubSupported: localHubSupported ?? this.localHubSupported,
      mode: mode ?? this.mode,
      localBootstrapStage: localBootstrapStage ?? this.localBootstrapStage,
      localOwnership: localOwnership ?? this.localOwnership,
      localInspection: clearLocalInspection
          ? null
          : (localInspection ?? this.localInspection),
      localFailureKind: clearLocalFailure
          ? null
          : (localFailureKind ?? this.localFailureKind),
      localLogTail: clearLocalLogTail
          ? null
          : (localLogTail ?? this.localLogTail),
      localLogFile: localLogFile ?? this.localLogFile,
      localMainSessionStatus: clearLocalDegradedStatus
          ? null
          : (localMainSessionStatus ?? this.localMainSessionStatus),
      localDegradedReasons: clearLocalDegradedStatus
          ? const []
          : (localDegradedReasons ?? this.localDegradedReasons),
      savedProfiles: savedProfiles ?? this.savedProfiles,
      localPreferences: localPreferences ?? this.localPreferences,
      switchingHub: switchingHub ?? this.switchingHub,
      switchConnecting: switchConnecting ?? this.switchConnecting,
    );
  }

  @override
  List<Object?> get props => [
    phase,
    hubUrl,
    token.isNotEmpty,
    user,
    hubStatus,
    hubBuild,
    hubBuildUrl,
    hubReachable,
    webSocketState,
    checkingHealth,
    isTogglingPause,
    isWebSocketConnected,
    isForeground,
    syncGeneration,
    errorMessage,
    localHubSupported,
    mode,
    localBootstrapStage,
    localOwnership,
    localInspection,
    localFailureKind,
    localLogTail,
    localLogFile,
    localMainSessionStatus,
    localDegradedReasons,
    savedProfiles,
    localPreferences,
    switchingHub,
    switchConnecting,
  ];
}
