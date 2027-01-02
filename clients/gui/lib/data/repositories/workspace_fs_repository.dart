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
  Future<FsFileWriteResultView> writeFile({
    required String path,
    required String content,
    required int expectedMtimeMs,
    bool force = false,
  });
  Future<GitRefsView> gitRefs({
    required String path,
    String? query,
    int? limit,
    int? planId,
    String? ticketId,
  });
  Future<GitCommitsView> gitCommits({
    required String path,
    String scope = 'working',
    String? baseRef,
    String? sourceRef,
    String? targetRef,
    String? query,
    int? limit,
    int? planId,
    String? ticketId,
  });
  Future<GitStatusView> gitStatus({
    String? path,
    String scope = 'working',
    String? baseRef,
    String? sourceRef,
    String? targetRef,
    String? compareMode,
    String? commitSha,
    int? planId,
    String? ticketId,
  });
  Future<GitFileDiffView> gitDiff({
    required String path,
    required String filePath,
    String? oldPath,
    String scope = 'working',
    String? baseRef,
    String? sourceRef,
    String? targetRef,
    String? compareMode,
    String? commitSha,
    int? planId,
    String? ticketId,
  });
  Future<GitMutationResultView> gitStage({
    required String path,
    List<String>? filePaths,
    bool all = false,
  });
  Future<GitMutationResultView> gitUnstage({
    required String path,
    List<String>? filePaths,
    bool all = false,
  });
  Future<GitMutationResultView> gitRevert({
    required String path,
    required String filePath,
  });
  Future<GitMutationResultView> gitCommit({
    required String path,
    required String message,
    bool stageAll = false,
  });
  Future<GitMutationResultView> gitPush({
    required String path,
    String? remote,
    String? branch,
    bool setUpstream = true,
  });
  Future<PrStatusView> prStatus({required String path});
  Future<PrCreateResultView> prCreate({
    required String path,
    required String title,
    String body = '',
    String? baseRef,
    bool draft = false,
  });
  Future<PrMergeResultView> prMerge({
    required String path,
    int? prNumber,
    String method = 'squash',
    bool deleteBranch = false,
    String? ticketId,
  });
  Future<PrReviewThreadsView> prReviewThreads({
    required String path,
    int? prNumber,
  });
  Future<PrReviewReplyResultView> prReviewReply({
    required String path,
    required String threadId,
    required String body,
  });
  Future<PrReviewResolveResultView> prReviewResolve({
    required String path,
    required String threadId,
    required bool resolved,
  });
  Future<GithubRepoListView> listGithubRepos({String? query, int limit = 30});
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
  Future<FsFileWriteResultView> writeFile({
    required String path,
    required String content,
    required int expectedMtimeMs,
    bool force = false,
  }) => _transport.writeFile(
    path: path,
    content: content,
    expectedMtimeMs: expectedMtimeMs,
    force: force,
  );

  @override
  Future<GitRefsView> gitRefs({
    required String path,
    String? query,
    int? limit,
    int? planId,
    String? ticketId,
  }) => _transport.gitRefs(
    path: path,
    query: query,
    limit: limit,
    planId: planId,
    ticketId: ticketId,
  );

  @override
  Future<GitCommitsView> gitCommits({
    required String path,
    String scope = 'working',
    String? baseRef,
    String? sourceRef,
    String? targetRef,
    String? query,
    int? limit,
    int? planId,
    String? ticketId,
  }) => _transport.gitCommits(
    path: path,
    scope: scope,
    baseRef: baseRef,
    sourceRef: sourceRef,
    targetRef: targetRef,
    query: query,
    limit: limit,
    planId: planId,
    ticketId: ticketId,
  );

  @override
  Future<GitStatusView> gitStatus({
    String? path,
    String scope = 'working',
    String? baseRef,
    String? sourceRef,
    String? targetRef,
    String? compareMode,
    String? commitSha,
    int? planId,
    String? ticketId,
  }) => _transport.gitStatus(
    path: path,
    scope: scope,
    baseRef: baseRef,
    sourceRef: sourceRef,
    targetRef: targetRef,
    compareMode: compareMode,
    commitSha: commitSha,
    planId: planId,
    ticketId: ticketId,
  );

  @override
  Future<GitFileDiffView> gitDiff({
    required String path,
    required String filePath,
    String? oldPath,
    String scope = 'working',
    String? baseRef,
    String? sourceRef,
    String? targetRef,
    String? compareMode,
    String? commitSha,
    int? planId,
    String? ticketId,
  }) => _transport.gitDiff(
    path: path,
    filePath: filePath,
    oldPath: oldPath,
    scope: scope,
    baseRef: baseRef,
    sourceRef: sourceRef,
    targetRef: targetRef,
    compareMode: compareMode,
    commitSha: commitSha,
    planId: planId,
    ticketId: ticketId,
  );

  @override
  Future<GitMutationResultView> gitStage({
    required String path,
    List<String>? filePaths,
    bool all = false,
  }) => _transport.gitStage(path: path, filePaths: filePaths, all: all);

  @override
  Future<GitMutationResultView> gitUnstage({
    required String path,
    List<String>? filePaths,
    bool all = false,
  }) => _transport.gitUnstage(path: path, filePaths: filePaths, all: all);

  @override
  Future<GitMutationResultView> gitRevert({
    required String path,
    required String filePath,
  }) => _transport.gitRevert(path: path, filePath: filePath);

  @override
  Future<GitMutationResultView> gitCommit({
    required String path,
    required String message,
    bool stageAll = false,
  }) => _transport.gitCommit(path: path, message: message, stageAll: stageAll);

  @override
  Future<GitMutationResultView> gitPush({
    required String path,
    String? remote,
    String? branch,
    bool setUpstream = true,
  }) => _transport.gitPush(
    path: path,
    remote: remote,
    branch: branch,
    setUpstream: setUpstream,
  );

  @override
  Future<PrStatusView> prStatus({required String path}) =>
      _transport.prStatus(path: path);

  @override
  Future<PrCreateResultView> prCreate({
    required String path,
    required String title,
    String body = '',
    String? baseRef,
    bool draft = false,
  }) => _transport.prCreate(
    path: path,
    title: title,
    body: body,
    baseRef: baseRef,
    draft: draft,
  );

  @override
  Future<PrMergeResultView> prMerge({
    required String path,
    int? prNumber,
    String method = 'squash',
    bool deleteBranch = false,
    String? ticketId,
  }) => _transport.prMerge(
    path: path,
    prNumber: prNumber,
    method: method,
    deleteBranch: deleteBranch,
    ticketId: ticketId,
  );

  @override
  Future<PrReviewThreadsView> prReviewThreads({
    required String path,
    int? prNumber,
  }) => _transport.prReviewThreads(path: path, prNumber: prNumber);

  @override
  Future<PrReviewReplyResultView> prReviewReply({
    required String path,
    required String threadId,
    required String body,
  }) => _transport.prReviewReply(path: path, threadId: threadId, body: body);

  @override
  Future<PrReviewResolveResultView> prReviewResolve({
    required String path,
    required String threadId,
    required bool resolved,
  }) => _transport.prReviewResolve(
    path: path,
    threadId: threadId,
    resolved: resolved,
  );

  @override
  Future<GithubRepoListView> listGithubRepos({String? query, int limit = 30}) =>
      _transport.listGithubRepos(query: query, limit: limit);
}
