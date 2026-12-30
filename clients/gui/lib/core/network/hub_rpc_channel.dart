import 'dart:async';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../models/hub_models.dart';

export '../models/connection_models.dart' show WebSocketConnectionState;
export '../models/hub_error.dart';

typedef WebSocketConnector = WebSocketChannel Function(Uri uri);

/// Low-level RPC + WebSocket transport channel to a SuperAgent Hub.
///
/// Domain BLoCs and UI widgets MUST NOT depend on [HubRpcChannel] directly;
/// they consume narrow domain repositories from `lib/data/repositories/` and
/// session events from `lib/data/sync/ConnectionSessionPort`.
abstract interface class HubRpcChannel {
  String get clientSessionId;
  bool get isWebSocketConnected;
  WebSocketConnectionState get webSocketState;
  Stream<WebSocketConnectionState> get webSocketStates;
  Stream<bool> get webSocketConnectedChanges;
  Stream<UiActionEvent> get uiActions;
  Stream<HubChangeEvent> get hubChanges;
  Stream<PreviewLogStreamEvent> get previewLogStream;

  Future<void> connectWebSocket();

  Future<Map<String, dynamic>> call(
    String op, [
    Map<String, dynamic> body = const {},
  ]);

  Future<HubBuildInfo> health();
  Future<HubUser> whoami();
  Future<HubStatus> status();
  Future<void> setPaused({required bool pause, String? reason});

  Future<TerminalSessionView> createTerminalSession({
    String? cwd,
    int cols = 80,
    int rows = 24,
    String? shell,
  });
  Future<List<TerminalSessionView>> listTerminalSessions();
  Future<void> deleteTerminalSession(String sessionId);
  WebSocketChannel connectTerminalWs(String sessionId);

  Future<void> close();
}
