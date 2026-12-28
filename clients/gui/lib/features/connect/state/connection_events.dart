import 'package:equatable/equatable.dart';

import '../../../core/models/connection_models.dart';

sealed class ConnectionEvent extends Equatable {
  const ConnectionEvent();

  @override
  List<Object?> get props => [];
}

final class ConnectionBootstrapped extends ConnectionEvent {
  const ConnectionBootstrapped();
}

final class ConnectionRequested extends ConnectionEvent {
  final String hubUrl;
  final String token;
  final HubConnectionMode mode;
  final String? profileName;

  const ConnectionRequested({
    required this.hubUrl,
    required this.token,
    this.mode = HubConnectionMode.remote,
    this.profileName,
  });

  @override
  List<Object?> get props => [hubUrl, token, mode, profileName];
}

final class LocalHubConnectRequested extends ConnectionEvent {
  final int? portOverride;

  const LocalHubConnectRequested({this.portOverride});

  @override
  List<Object?> get props => [portOverride];
}

final class LocalHubInitializeAndStartRequested extends ConnectionEvent {
  final int? portOverride;

  const LocalHubInitializeAndStartRequested({this.portOverride});

  @override
  List<Object?> get props => [portOverride];
}

final class LocalHubRestartRequested extends ConnectionEvent {
  final int? portOverride;

  const LocalHubRestartRequested({this.portOverride});

  @override
  List<Object?> get props => [portOverride];
}

final class LocalHubStopRequested extends ConnectionEvent {
  const LocalHubStopRequested();
}

final class LocalHubAutoStartCancelled extends ConnectionEvent {
  const LocalHubAutoStartCancelled();
}

final class LocalHubStatusInspected extends ConnectionEvent {
  const LocalHubStatusInspected();
}

final class LocalHubPreferencesUpdated extends ConnectionEvent {
  final LocalHubPreferences preferences;

  const LocalHubPreferencesUpdated(this.preferences);

  @override
  List<Object?> get props => [preferences];
}

final class ConnectionProfileRemoved extends ConnectionEvent {
  final String profileId;

  const ConnectionProfileRemoved(this.profileId);

  @override
  List<Object?> get props => [profileId];
}

/// Switches to the connection picker without clearing saved profiles/tokens.
final class ConnectionSwitchRequested extends ConnectionEvent {
  const ConnectionSwitchRequested();
}

/// Cancels an in-progress Hub switch and returns to the active connection.
final class ConnectionSwitchCancelled extends ConnectionEvent {
  const ConnectionSwitchCancelled();
}

/// Re-reads the Hub status and bumps `syncGeneration`, so every bloc that
/// follows the connection reloads its data.
final class ConnectionRefreshed extends ConnectionEvent {
  const ConnectionRefreshed();
}

/// Reads the Hub's build identity at `hubUrl` without authenticating, so the
/// connect page can show which Hub it is about to talk to.
final class ConnectionHubBuildProbed extends ConnectionEvent {
  const ConnectionHubBuildProbed();
}

/// Fired by the periodic health check while connected, and by the offline
/// banner's manual retry button.
final class ConnectionHealthCheckTicked extends ConnectionEvent {
  final bool forceHealthRefresh;

  const ConnectionHealthCheckTicked({this.forceHealthRefresh = false});

  @override
  List<Object?> get props => [forceHealthRefresh];
}

/// Emitted when the active transport's WebSocket lifecycle state changes.
final class ConnectionWebSocketStateChanged extends ConnectionEvent {
  final WebSocketConnectionState webSocketState;

  const ConnectionWebSocketStateChanged(this.webSocketState);

  @override
  List<Object?> get props => [webSocketState];
}

/// Reports foreground/background app lifecycle transitions from the shell.
final class ConnectionLifecycleChanged extends ConnectionEvent {
  final bool isForeground;

  const ConnectionLifecycleChanged({required this.isForeground});

  @override
  List<Object?> get props => [isForeground];
}

/// Internal notification emitted when the active transport's WebSocket
/// connectivity flips so domain [HubSyncCoordinator]s can adapt poll cadence.
final class ConnectionWebSocketStatusChanged extends ConnectionEvent {
  final bool isConnected;

  const ConnectionWebSocketStatusChanged(this.isConnected);

  @override
  List<Object?> get props => [isConnected];
}

final class ConnectionPauseToggled extends ConnectionEvent {
  final String? reason;

  const ConnectionPauseToggled({this.reason});

  @override
  List<Object?> get props => [reason];
}

final class ConnectionDisconnected extends ConnectionEvent {
  const ConnectionDisconnected();
}

/// A bloc that follows the connection failed an action; shown in the shell's
/// single error banner.
final class ConnectionErrorReported extends ConnectionEvent {
  final String message;

  const ConnectionErrorReported(this.message);

  @override
  List<Object?> get props => [message];
}

/// A following bloc's action started or succeeded; clears the error banner,
/// as a successful action on this bloc does.
final class ConnectionErrorCleared extends ConnectionEvent {
  const ConnectionErrorCleared();
}
