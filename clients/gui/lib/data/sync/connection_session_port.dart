import 'dart:async';

import '../../core/models/hub_models.dart';
import '../../core/storage/router_history_storage.dart';
import '../repositories/hub_repositories.dart';

/// Immutable snapshot of the active Hub session consumed by domain BLoCs/Cubits
/// and [HubSyncCoordinator], without depending on [ConnectionBloc].
class HubConnectionSession {
  final bool isConnected;
  final bool isWebSocketConnected;
  final bool isForeground;
  final int syncGeneration;
  final String hubUrl;
  final bool isAdmin;
  final String? userLogin;
  final String? clientSessionId;
  final HubRepositories? repositories;
  final Stream<HubChangeEvent>? hubChanges;
  final Stream<UiActionEvent>? uiActions;
  final Stream<PreviewLogStreamEvent>? previewLogStream;
  final RouterHistoryStorage? routerHistoryStorage;

  const HubConnectionSession({
    required this.isConnected,
    required this.syncGeneration,
    required this.hubUrl,
    this.isWebSocketConnected = false,
    this.isForeground = true,
    this.isAdmin = false,
    this.userLogin,
    this.clientSessionId,
    this.repositories,
    this.hubChanges,
    this.uiActions,
    this.previewLogStream,
    this.routerHistoryStorage,
  });

  const HubConnectionSession.disconnected({
    this.hubUrl = '',
    this.syncGeneration = 0,
    this.isForeground = true,
    this.routerHistoryStorage,
  }) : isConnected = false,
       isWebSocketConnected = false,
       isAdmin = false,
       userLogin = null,
       clientSessionId = null,
       repositories = null,
       hubChanges = null,
       uiActions = null,
       previewLogStream = null;
}

/// Narrow session port implemented by [ConnectionBloc] so domain BLoCs/Cubits,
/// [HubSyncCoordinator], and [TerminalSessionRegistry] never couple to
/// [ConnectionBloc] internals or [SuperAgentTransport].
abstract interface class ConnectionSessionPort {
  HubConnectionSession get currentSession;
  Stream<HubConnectionSession> get sessionStream;

  /// Fine-grained local invalidation events emitted after mutations so only
  /// affected BLoCs refresh (replacing nuclear `ConnectionRefreshed`).
  Stream<HubChangeEvent> get localChanges;

  void reportError(String message);
  void clearError();

  /// Triggers a lightweight status/health probe without bumping
  /// `syncGeneration` (unlike `ConnectionRefreshed`).
  void requestHealthRefresh();

  /// Publishes a fine-grained local invalidation event to sibling subscribers.
  void emitLocalChange(HubChangeEvent event);
}
