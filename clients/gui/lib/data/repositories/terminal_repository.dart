import 'package:web_socket_channel/web_socket_channel.dart';

import '../../core/models/hub_models.dart';
import '../../core/protocol/superagent_client.dart';

/// Narrow repository port for Hub PTY terminal session lifecycle & binary WS.
abstract interface class TerminalRepository {
  Future<TerminalSessionView> createTerminalSession({
    String? cwd,
    int cols = 80,
    int rows = 24,
    String? shell,
  });
  Future<List<TerminalSessionView>> listTerminalSessions();
  Future<void> deleteTerminalSession(String sessionId);
  WebSocketChannel connectTerminalWs(String sessionId);
}

class TransportTerminalRepository implements TerminalRepository {
  final SuperAgentTransport _transport;

  const TransportTerminalRepository(this._transport);

  @override
  Future<TerminalSessionView> createTerminalSession({
    String? cwd,
    int cols = 80,
    int rows = 24,
    String? shell,
  }) => _transport.createTerminalSession(
    cwd: cwd,
    cols: cols,
    rows: rows,
    shell: shell,
  );

  @override
  Future<List<TerminalSessionView>> listTerminalSessions() =>
      _transport.listTerminalSessions();

  @override
  Future<void> deleteTerminalSession(String sessionId) =>
      _transport.deleteTerminalSession(sessionId);

  @override
  WebSocketChannel connectTerminalWs(String sessionId) =>
      _transport.connectTerminalWs(sessionId);
}
