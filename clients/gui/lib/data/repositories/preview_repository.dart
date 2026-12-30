import '../../core/models/hub_models.dart';
import '../../core/protocol/superagent_client.dart';

/// Narrow repository port for managed `.superagent/launch.json` dev servers
/// and embedded Preview verification.
abstract interface class PreviewRepository {
  Future<PreviewWorkspaceSnapshot> status({String? path, String? project});
  Future<PreviewDetectResult> detect({String? path, String? project});
  Future<PreviewWorkspaceSnapshot> saveConfig({
    String? path,
    String? project,
    required Map<String, dynamic> config,
    required bool confirmed,
  });
  Future<PreviewWorkspaceSnapshot> startServer({
    String? path,
    String? project,
    required String name,
  });
  Future<PreviewWorkspaceSnapshot> stopServer({
    String? path,
    String? project,
    required String name,
  });
  Future<PreviewWorkspaceSnapshot> restartServer({
    String? path,
    String? project,
    required String name,
  });
  Future<List<DevServerLogEntry>> logs({
    String? path,
    String? project,
    required String name,
    int? afterSeq,
    int? limit,
  });
  Future<bool> setAutoVerify({
    String? path,
    String? project,
    required bool enabled,
  });
  Future<
    ({
      PreviewVerificationStatus verification,
      PreviewWorkspaceSnapshot snapshot,
    })
  >
  verify({String? path, String? project, String? name, String? url});
}

class TransportPreviewRepository implements PreviewRepository {
  final SuperAgentTransport _transport;

  const TransportPreviewRepository(this._transport);

  @override
  Future<PreviewWorkspaceSnapshot> status({String? path, String? project}) =>
      _transport.previewStatus(path: path, project: project);

  @override
  Future<PreviewDetectResult> detect({String? path, String? project}) =>
      _transport.previewDetect(path: path, project: project);

  @override
  Future<PreviewWorkspaceSnapshot> saveConfig({
    String? path,
    String? project,
    required Map<String, dynamic> config,
    required bool confirmed,
  }) => _transport.previewSaveConfig(
    path: path,
    project: project,
    config: config,
    confirmed: confirmed,
  );

  @override
  Future<PreviewWorkspaceSnapshot> startServer({
    String? path,
    String? project,
    required String name,
  }) => _transport.previewStart(path: path, project: project, name: name);

  @override
  Future<PreviewWorkspaceSnapshot> stopServer({
    String? path,
    String? project,
    required String name,
  }) => _transport.previewStop(path: path, project: project, name: name);

  @override
  Future<PreviewWorkspaceSnapshot> restartServer({
    String? path,
    String? project,
    required String name,
  }) => _transport.previewRestart(path: path, project: project, name: name);

  @override
  Future<List<DevServerLogEntry>> logs({
    String? path,
    String? project,
    required String name,
    int? afterSeq,
    int? limit,
  }) => _transport.previewLogs(
    path: path,
    project: project,
    name: name,
    afterSeq: afterSeq,
    limit: limit,
  );

  @override
  Future<bool> setAutoVerify({
    String? path,
    String? project,
    required bool enabled,
  }) => _transport.previewSetAutoVerify(
    path: path,
    project: project,
    enabled: enabled,
  );

  @override
  Future<
    ({
      PreviewVerificationStatus verification,
      PreviewWorkspaceSnapshot snapshot,
    })
  >
  verify({String? path, String? project, String? name, String? url}) =>
      _transport.previewVerify(
        path: path,
        project: project,
        name: name,
        url: url,
      );
}

class UnsupportedPreviewRepository implements PreviewRepository {
  const UnsupportedPreviewRepository();

  @override
  Future<PreviewWorkspaceSnapshot> status({String? path, String? project}) =>
      Future.value(
        PreviewWorkspaceSnapshot(
          rootPath: path ?? '',
          configPath: '',
          hasLaunchJson: false,
        ),
      );

  @override
  Future<PreviewDetectResult> detect({String? path, String? project}) =>
      Future.value(
        PreviewDetectResult(
          rootPath: path ?? '',
          configPath: '',
          hasLaunchJson: false,
        ),
      );

  @override
  Future<PreviewWorkspaceSnapshot> saveConfig({
    String? path,
    String? project,
    required Map<String, dynamic> config,
    required bool confirmed,
  }) => throw UnsupportedError('PreviewRepository not configured');

  @override
  Future<PreviewWorkspaceSnapshot> startServer({
    String? path,
    String? project,
    required String name,
  }) => throw UnsupportedError('PreviewRepository not configured');

  @override
  Future<PreviewWorkspaceSnapshot> stopServer({
    String? path,
    String? project,
    required String name,
  }) => throw UnsupportedError('PreviewRepository not configured');

  @override
  Future<PreviewWorkspaceSnapshot> restartServer({
    String? path,
    String? project,
    required String name,
  }) => throw UnsupportedError('PreviewRepository not configured');

  @override
  Future<List<DevServerLogEntry>> logs({
    String? path,
    String? project,
    required String name,
    int? afterSeq,
    int? limit,
  }) => Future.value(const []);

  @override
  Future<bool> setAutoVerify({
    String? path,
    String? project,
    required bool enabled,
  }) => Future.value(enabled);

  @override
  Future<
    ({
      PreviewVerificationStatus verification,
      PreviewWorkspaceSnapshot snapshot,
    })
  >
  verify({String? path, String? project, String? name, String? url}) =>
      throw UnsupportedError('PreviewRepository not configured');
}
