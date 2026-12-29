import '../../core/models/hub_models.dart';
import '../../core/protocol/superagent_client.dart';

/// Narrow repository port for remote Hub filesystem browsing, file search,
/// read-only file previews, and read-only git diff inspection
/// (`fs/dirs`, `fs/entries`, `fs/search`, `fs/read`, `fs/git-status`, `fs/diff`).
abstract interface class WorkspaceFsRepository {
  Future<DirectoryListingView> listDirectories({
    String? path,
    bool showHidden = false,
  });
  Future<FsListingView> listFsEntries({String? path, bool showHidden = false});
  Future<List<FileSearchMatchView>> searchFiles({
    String? project,
    String? path,
    String? query,
    int limit = 20,
  });
  Future<FsFilePreviewView> readFile({required String path, int? maxBytes});
  Future<GitStatusView> gitStatus({
    String? path,
    String scope = 'working',
    String? baseRef,
  });
  Future<GitFileDiffView> gitDiff({
    required String path,
    required String filePath,
    String scope = 'working',
    String? baseRef,
  });
}

class TransportWorkspaceFsRepository implements WorkspaceFsRepository {
  final SuperAgentTransport _transport;

  const TransportWorkspaceFsRepository(this._transport);

  @override
  Future<DirectoryListingView> listDirectories({
    String? path,
    bool showHidden = false,
  }) => _transport.listDirectories(path: path, showHidden: showHidden);

  @override
  Future<FsListingView> listFsEntries({
    String? path,
    bool showHidden = false,
  }) => _transport.listFsEntries(path: path, showHidden: showHidden);

  @override
  Future<List<FileSearchMatchView>> searchFiles({
    String? project,
    String? path,
    String? query,
    int limit = 20,
  }) => _transport.searchFiles(
    project: project,
    path: path,
    query: query,
    limit: limit,
  );

  @override
  Future<FsFilePreviewView> readFile({required String path, int? maxBytes}) =>
      _transport.readFile(path: path, maxBytes: maxBytes);

  @override
  Future<GitStatusView> gitStatus({
    String? path,
    String scope = 'working',
    String? baseRef,
  }) => _transport.gitStatus(path: path, scope: scope, baseRef: baseRef);

  @override
  Future<GitFileDiffView> gitDiff({
    required String path,
    required String filePath,
    String scope = 'working',
    String? baseRef,
  }) => _transport.gitDiff(
    path: path,
    filePath: filePath,
    scope: scope,
    baseRef: baseRef,
  );
}
