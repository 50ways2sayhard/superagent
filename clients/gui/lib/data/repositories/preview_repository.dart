import '../../core/models/hub_models.dart';
import '../../core/protocol/superagent_client.dart';

/// Narrow repository port for Hub-managed `.superagent/launch.json` dev
/// servers, logs, and auto-verification.
abstract interface class PreviewRepository {
  Future<WorkspacePreviewStateView> state({String? project, String? path});

  Future<PreviewDetectResultView> detect({String? project, String? path});

  Future<WorkspacePreviewStateView> saveConfig({
    String? project,
    String? path,
    required LaunchConfigView config,
    required bool confirmed,
  });

  Future<WorkspacePreviewStateView> setAutoVerify({
    String? project,
    String? path,
    required bool enabled,
  });

  Future<WorkspacePreviewStateView> startServer({
    String? project,
    String? path,
    required String server,
    bool confirmed = false,
  });

  Future<WorkspacePreviewStateView> stopServer({
    String? project,
    String? path,
    required String server,
  });

  Future<WorkspacePreviewStateView> restartServer({
    String? project,
    String? path,
    required String server,
    bool confirmed = false,
  });

  Future<PreviewLogsResultView> logs({
    String? project,
    String? path,
    String? server,
    int? afterSeq,
    int? limit,
  });

  Future<bool> subscribeLogs({String? project, String? path, String? token});

  Future<void> unsubscribeLogs({String? token});

  Future<PreviewVerifyResultView> verify({
    String? project,
    String? path,
    String mode = 'screenshot',
    String? server,
    String? url,
    int? viewportWidth,
    int? viewportHeight,
  });
}

class TransportPreviewRepository implements PreviewRepository {
  final SuperAgentTransport _transport;

  const TransportPreviewRepository(this._transport);

  @override
  Future<WorkspacePreviewStateView> state({String? project, String? path}) =>
      _transport.previewState(project: project, path: path);

  @override
  Future<PreviewDetectResultView> detect({String? project, String? path}) =>
      _transport.previewDetect(project: project, path: path);

  @override
  Future<WorkspacePreviewStateView> saveConfig({
    String? project,
    String? path,
    required LaunchConfigView config,
    required bool confirmed,
  }) => _transport.previewSaveConfig(
    project: project,
    path: path,
    config: config,
    confirmed: confirmed,
  );

  @override
  Future<WorkspacePreviewStateView> setAutoVerify({
    String? project,
    String? path,
    required bool enabled,
  }) => _transport.previewSetAutoVerify(
    project: project,
    path: path,
    enabled: enabled,
  );

  @override
  Future<WorkspacePreviewStateView> startServer({
    String? project,
    String? path,
    required String server,
    bool confirmed = false,
  }) => _transport.previewStartServer(
    project: project,
    path: path,
    server: server,
    confirmed: confirmed,
  );

  @override
  Future<WorkspacePreviewStateView> stopServer({
    String? project,
    String? path,
    required String server,
  }) => _transport.previewStopServer(
    project: project,
    path: path,
    server: server,
  );

  @override
  Future<WorkspacePreviewStateView> restartServer({
    String? project,
    String? path,
    required String server,
    bool confirmed = false,
  }) => _transport.previewRestartServer(
    project: project,
    path: path,
    server: server,
    confirmed: confirmed,
  );

  @override
  Future<PreviewLogsResultView> logs({
    String? project,
    String? path,
    String? server,
    int? afterSeq,
    int? limit,
  }) => _transport.previewLogs(
    project: project,
    path: path,
    server: server,
    afterSeq: afterSeq,
    limit: limit,
  );

  @override
  Future<bool> subscribeLogs({String? project, String? path, String? token}) =>
      _transport.previewSubscribeLogs(
        project: project,
        path: path,
        token: token,
      );

  @override
  Future<void> unsubscribeLogs({String? token}) =>
      _transport.previewUnsubscribeLogs(token: token);

  @override
  Future<PreviewVerifyResultView> verify({
    String? project,
    String? path,
    String mode = 'screenshot',
    String? server,
    String? url,
    int? viewportWidth,
    int? viewportHeight,
  }) => _transport.previewVerify(
    project: project,
    path: path,
    mode: mode,
    server: server,
    url: url,
    viewportWidth: viewportWidth,
    viewportHeight: viewportHeight,
  );
}
