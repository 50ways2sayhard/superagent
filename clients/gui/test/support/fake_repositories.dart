import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/storage/router_history_storage.dart';
import 'package:superagent_gui/data/repositories/hub_repositories.dart';
import 'package:superagent_gui/data/sync/connection_session_port.dart';

/// Shared in-memory `fs/write` simulation used by both [FakeWorkspaceFsRepository]
/// and `FakeTransport`.
FsFileWriteResultView simulateFakeWriteFile({
  required Map<String, FsFilePreviewView> filePreviews,
  required String path,
  required String content,
  required int expectedMtimeMs,
  bool force = false,
}) {
  final existing = filePreviews[path];
  if (existing != null && !force && existing.mtimeMs != expectedMtimeMs) {
    throw SuperAgentApiException(
      409,
      'file has been modified on disk since last read',
      {
        'code': 'FILE_CONFLICT',
        'currentMtimeMs': existing.mtimeMs,
        'currentSizeBytes': existing.sizeBytes,
      },
    );
  }
  final nextMtime = (existing?.mtimeMs ?? expectedMtimeMs) + 1000;
  final nextSize = utf8.encode(content).length;
  final name = existing?.name ?? path.split('/').last;
  filePreviews[path] = FsFilePreviewView(
    path: path,
    name: name,
    sizeBytes: nextSize,
    mtimeMs: nextMtime,
    kind: 'text',
    encoding: 'utf8',
    content: content,
    truncated: false,
  );
  return FsFileWriteResultView(
    path: path,
    name: name,
    sizeBytes: nextSize,
    mtimeMs: nextMtime,
  );
}

/// Lightweight fake [WorkspaceFsRepository] for focused unit tests without
/// pulling in the full `FakeTransport`.
class FakeWorkspaceFsRepository implements WorkspaceFsRepository {
  final Map<String, DirectoryListingView> directoryListings = {};
  final Map<String, FsListingView> fsListings = {};
  final Map<String, FsFilePreviewView> filePreviews = {};
  List<FileSearchMatchView> searchMatches = const [];
  Object? nextError;

  final List<({String? path, bool showHidden})> listFsEntriesCalls = [];
  final List<({String path, int? maxBytes})> readFileCalls = [];
  Future<FsFilePreviewView> Function(String path, {int? maxBytes})? onReadFile;
  final List<({String path, String content, int expectedMtimeMs, bool force})>
  writeFileCalls = [];
  Future<FsFileWriteResultView> Function(
    String path,
    String content,
    int expectedMtimeMs,
    bool force,
  )?
  onWriteFile;
  final List<({String? project, String? path, String? query, int limit})>
  searchFilesCalls = [];

  @override
  Future<DirectoryListingView> listDirectories({
    String? path,
    bool showHidden = false,
  }) async {
    if (nextError != null) throw nextError!;
    return directoryListings[path ?? ''] ??
        DirectoryListingView(
          path: path ?? '/',
          home: '/',
          parent: null,
          entries: const [],
        );
  }

  @override
  Future<FsListingView> listFsEntries({
    String? path,
    bool showHidden = false,
  }) async {
    listFsEntriesCalls.add((path: path, showHidden: showHidden));
    if (nextError != null) throw nextError!;
    return fsListings[path ?? ''] ??
        FsListingView(
          path: path ?? '/',
          home: '/',
          parent: null,
          entries: const [],
        );
  }

  @override
  Future<List<FileSearchMatchView>> searchFiles({
    String? project,
    String? path,
    String? query,
    int limit = 20,
  }) async {
    searchFilesCalls.add((
      project: project,
      path: path,
      query: query,
      limit: limit,
    ));
    if (nextError != null) throw nextError!;
    final q = (query ?? '').trim().toLowerCase();
    if (q.isEmpty) return searchMatches.take(limit).toList();
    return searchMatches
        .where(
          (m) =>
              m.relativePath.toLowerCase().contains(q) ||
              m.path.toLowerCase().contains(q),
        )
        .take(limit)
        .toList();
  }

  @override
  Future<FsFilePreviewView> readFile({
    required String path,
    int? maxBytes,
  }) async {
    readFileCalls.add((path: path, maxBytes: maxBytes));
    if (nextError != null) throw nextError!;
    if (onReadFile != null) {
      return onReadFile!(path, maxBytes: maxBytes);
    }
    final found = filePreviews[path];
    if (found == null) {
      throw const SuperAgentApiException(404, 'file not found');
    }
    return found;
  }

  @override
  Future<FsFileWriteResultView> writeFile({
    required String path,
    required String content,
    required int expectedMtimeMs,
    bool force = false,
  }) async {
    writeFileCalls.add((
      path: path,
      content: content,
      expectedMtimeMs: expectedMtimeMs,
      force: force,
    ));
    if (nextError != null) throw nextError!;
    if (onWriteFile != null) {
      return onWriteFile!(path, content, expectedMtimeMs, force);
    }
    return simulateFakeWriteFile(
      filePreviews: filePreviews,
      path: path,
      content: content,
      expectedMtimeMs: expectedMtimeMs,
      force: force,
    );
  }

  final Map<String, GitStatusView> gitStatuses = {};
  final Map<String, GitFileDiffView> gitDiffs = {};
  final Map<String, GitRefsView> gitRefsMap = {};
  Object? Function(String? path, String scope)? onGitStatusError;

  @override
  Future<GitRefsView> gitRefs({
    required String path,
    String? query,
    int? limit,
    int? planId,
    String? ticketId,
  }) async {
    if (nextError != null) throw nextError!;
    return gitRefsMap[path] ??
        GitRefsView(
          isGitRepo: true,
          repoRoot: path,
          currentBranch: 'main',
          defaultBaseRef: 'origin/main',
          localBranches: const ['main'],
          remoteBranches: const ['origin/main'],
        );
  }

  Map<String, GitCommitsView> gitCommitsMap = {};

  @override
  Future<GitCommitsView> gitCommits({
    required String path,
    String scope = 'working',
    String? baseRef,
    String? sourceRef,
    String? targetRef,
    int? limit,
    String? query,
    int? planId,
    String? ticketId,
  }) async {
    if (nextError != null) throw nextError!;
    return gitCommitsMap['$path:$scope:$sourceRef:$targetRef'] ??
        gitCommitsMap['$path:$baseRef:$sourceRef'] ??
        gitCommitsMap[path] ??
        GitCommitsView(
          isGitRepo: true,
          repoRoot: path,
          baseRef: baseRef ?? targetRef,
          sourceRef: sourceRef,
          commits: const [],
        );
  }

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
  }) async {
    if (nextError != null) throw nextError!;
    final perRepoErr = onGitStatusError?.call(path, scope);
    if (perRepoErr != null) throw perRepoErr;
    return gitStatuses['${path ?? ''}:$scope:$commitSha'] ??
        gitStatuses['${path ?? ''}:$scope:$sourceRef:$targetRef:$compareMode'] ??
        gitStatuses['${path ?? ''}:$scope'] ??
        gitStatuses[path ?? ''] ??
        GitStatusView(
          isGitRepo: true,
          repoRoot: path ?? '',
          branch: 'main',
          checkedOutBranch: 'main',
          scope: scope,
          sourceRef: sourceRef,
          targetRef: targetRef ?? baseRef,
          compareMode: compareMode,
          commitSha: commitSha,
        );
  }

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
  }) async {
    if (nextError != null) throw nextError!;
    return gitDiffs['$path:$filePath:$scope:$commitSha'] ??
        gitDiffs['$path:$filePath:$scope'] ??
        gitDiffs['$path:$filePath'] ??
        gitDiffs['$filePath:$scope'] ??
        gitDiffs[filePath] ??
        GitFileDiffView(
          repoRoot: path,
          filePath: filePath,
          absolutePath: '$path/$filePath',
          scope: scope,
          sourceRef: sourceRef,
          targetRef: targetRef ?? baseRef,
          compareMode: compareMode,
          commitSha: commitSha,
          oldPath: oldPath,
        );
  }

  final Map<String, PrStatusView> prStatuses = {};

  @override
  Future<GitMutationResultView> gitStage({
    required String path,
    List<String>? filePaths,
    bool all = false,
  }) async {
    if (nextError != null) throw nextError!;
    return GitMutationResultView(repoRoot: path, summary: 'Staged changes');
  }

  @override
  Future<GitMutationResultView> gitUnstage({
    required String path,
    List<String>? filePaths,
    bool all = false,
  }) async {
    if (nextError != null) throw nextError!;
    return GitMutationResultView(repoRoot: path, summary: 'Unstaged changes');
  }

  @override
  Future<GitMutationResultView> gitRevert({
    required String path,
    required String filePath,
  }) async {
    if (nextError != null) throw nextError!;
    return GitMutationResultView(repoRoot: path, summary: 'Reverted $filePath');
  }

  @override
  Future<GitMutationResultView> gitCommit({
    required String path,
    required String message,
    bool stageAll = false,
  }) async {
    if (nextError != null) throw nextError!;
    return GitMutationResultView(
      repoRoot: path,
      commitSha: 'abc1234',
      summary: 'Committed changes',
    );
  }

  @override
  Future<GitMutationResultView> gitPush({
    required String path,
    String? remote,
    String? branch,
    bool setUpstream = true,
  }) async {
    if (nextError != null) throw nextError!;
    return GitMutationResultView(repoRoot: path, summary: 'Pushed branch');
  }

  @override
  Future<PrStatusView> prStatus({required String path}) async {
    if (nextError != null) throw nextError!;
    return prStatuses[path] ??
        PrStatusView(
          isGitRepo: true,
          repoRoot: path,
          branch: 'main',
          ghAvailable: true,
          ghAuthenticated: true,
        );
  }

  @override
  Future<PrCreateResultView> prCreate({
    required String path,
    required String title,
    String body = '',
    String? baseRef,
    bool draft = false,
  }) async {
    if (nextError != null) throw nextError!;
    return PrCreateResultView(
      repoRoot: path,
      url: 'https://github.com/50ways2sayhard/superagent/pull/418',
      number: 418,
    );
  }

  @override
  Future<PrMergeResultView> prMerge({
    required String path,
    int? prNumber,
    String method = 'squash',
    bool deleteBranch = false,
    String? ticketId,
  }) async {
    if (nextError != null) throw nextError!;
    return PrMergeResultView(
      repoRoot: path,
      merged: true,
      message: 'Merged pull request',
    );
  }

  final Map<String, PrReviewThreadsView> prReviewThreadsByPath = {};
  Future<PrReviewThreadsView> Function({required String path, int? prNumber})?
  onPrReviewThreads;
  Future<PrReviewReplyResultView> Function({
    required String path,
    required String threadId,
    required String body,
  })?
  onPrReviewReply;
  Future<PrReviewResolveResultView> Function({
    required String path,
    required String threadId,
    required bool resolved,
  })?
  onPrReviewResolve;

  @override
  Future<PrReviewThreadsView> prReviewThreads({
    required String path,
    int? prNumber,
  }) async {
    if (nextError != null) throw nextError!;
    if (onPrReviewThreads != null) {
      return onPrReviewThreads!(path: path, prNumber: prNumber);
    }
    return prReviewThreadsByPath[path] ??
        PrReviewThreadsView(
          isGitRepo: true,
          repoRoot: path,
          prNumber: prNumber ?? prStatuses[path]?.pr?.number,
          threads: const [],
        );
  }

  @override
  Future<PrReviewReplyResultView> prReviewReply({
    required String path,
    required String threadId,
    required String body,
  }) async {
    if (nextError != null) throw nextError!;
    if (onPrReviewReply != null) {
      return onPrReviewReply!(path: path, threadId: threadId, body: body);
    }
    return PrReviewReplyResultView(
      repoRoot: path,
      threadId: threadId,
      comment: PrReviewCommentView(
        id: 'PRRC_fake_reply',
        author: 'alice',
        body: body,
        createdAt: '2026-04-12T12:00:00Z',
      ),
    );
  }

  @override
  Future<PrReviewResolveResultView> prReviewResolve({
    required String path,
    required String threadId,
    required bool resolved,
  }) async {
    if (nextError != null) throw nextError!;
    if (onPrReviewResolve != null) {
      return onPrReviewResolve!(
        path: path,
        threadId: threadId,
        resolved: resolved,
      );
    }
    return PrReviewResolveResultView(
      repoRoot: path,
      threadId: threadId,
      isResolved: resolved,
    );
  }

  GithubRepoListView githubReposResult = const GithubRepoListView(
    ghAvailable: true,
    ghAuthenticated: true,
    repos: [],
  );
  Future<GithubRepoListView> Function({String? query, int limit})?
  onListGithubRepos;
  final List<({String? query, int limit})> listGithubReposCalls = [];

  @override
  Future<GithubRepoListView> listGithubRepos({
    String? query,
    int limit = 30,
  }) async {
    listGithubReposCalls.add((query: query, limit: limit));
    if (nextError != null) throw nextError!;
    if (onListGithubRepos != null) {
      return onListGithubRepos!(query: query, limit: limit);
    }
    final q = (query ?? '').trim().toLowerCase();
    if (q.isEmpty || !githubReposResult.ghReady) {
      return GithubRepoListView(
        ghAvailable: githubReposResult.ghAvailable,
        ghAuthenticated: githubReposResult.ghAuthenticated,
        ghNotice: githubReposResult.ghNotice,
        truncated: githubReposResult.truncated,
        repos: githubReposResult.repos.take(limit).toList(),
      );
    }
    final filtered = githubReposResult.repos
        .where(
          (r) =>
              r.nameWithOwner.toLowerCase().contains(q) ||
              r.name.toLowerCase().contains(q) ||
              (r.description?.toLowerCase().contains(q) ?? false),
        )
        .take(limit)
        .toList();
    return GithubRepoListView(
      ghAvailable: githubReposResult.ghAvailable,
      ghAuthenticated: githubReposResult.ghAuthenticated,
      ghNotice: githubReposResult.ghNotice,
      truncated: githubReposResult.truncated,
      repos: filtered,
    );
  }
}

/// Lightweight fake [TerminalRepository] for isolated terminal registry tests.
class FakeTerminalRepository implements TerminalRepository {
  int createCount = 0;
  final List<String> deletedSessionIds = [];
  WebSocketChannel Function(String sessionId)? wsBuilder;

  @override
  Future<TerminalSessionView> createTerminalSession({
    String? cwd,
    int cols = 80,
    int rows = 24,
    String? shell,
  }) async {
    createCount += 1;
    return TerminalSessionView(
      sessionId: 'term-$createCount',
      cwd: cwd ?? '~',
      cols: cols,
      rows: rows,
      shell: shell ?? '/bin/zsh',
    );
  }

  @override
  Future<List<TerminalSessionView>> listTerminalSessions() async => const [];

  @override
  Future<void> deleteTerminalSession(String sessionId) async {
    deletedSessionIds.add(sessionId);
  }

  @override
  WebSocketChannel connectTerminalWs(String sessionId) {
    if (wsBuilder != null) return wsBuilder!(sessionId);
    throw UnimplementedError('No wsBuilder configured');
  }
}

/// Lightweight fake [ConnectionSessionPort] for testing [HubSyncCoordinator]
/// and domain cubits without constructing [ConnectionBloc].
class FakeConnectionSessionPort implements ConnectionSessionPort {
  HubConnectionSession _session;
  final StreamController<HubConnectionSession> _sessionController =
      StreamController<HubConnectionSession>.broadcast();
  final StreamController<HubChangeEvent> _remoteChangesController =
      StreamController<HubChangeEvent>.broadcast();
  final StreamController<HubChangeEvent> _localChangesController =
      StreamController<HubChangeEvent>.broadcast();
  final StreamController<UiActionEvent> _uiActionsController =
      StreamController<UiActionEvent>.broadcast();

  final List<String> reportedErrors = [];
  int clearErrorCount = 0;
  int healthRefreshCount = 0;

  FakeConnectionSessionPort({
    bool connected = false,
    bool isWebSocketConnected = false,
    bool isForeground = true,
    int syncGeneration = 0,
    String hubUrl = 'http://127.0.0.1:8787',
    bool isAdmin = true,
    String? userLogin = 'alice',
    HubRepositories? repositories,
    RouterHistoryStorage? routerHistoryStorage,
  }) : _session = HubConnectionSession(
         isConnected: connected,
         isWebSocketConnected: connected && isWebSocketConnected,
         isForeground: isForeground,
         syncGeneration: syncGeneration,
         hubUrl: hubUrl,
         isAdmin: isAdmin,
         userLogin: userLogin,
         repositories: repositories,
         routerHistoryStorage: routerHistoryStorage,
       ) {
    if (connected) {
      _session = HubConnectionSession(
        isConnected: true,
        isWebSocketConnected: isWebSocketConnected,
        isForeground: isForeground,
        syncGeneration: syncGeneration,
        hubUrl: hubUrl,
        isAdmin: isAdmin,
        userLogin: userLogin,
        repositories: repositories,
        hubChanges: _remoteChangesController.stream,
        uiActions: _uiActionsController.stream,
        routerHistoryStorage: routerHistoryStorage,
      );
    }
  }

  @override
  HubConnectionSession get currentSession => _session;

  @override
  Stream<HubConnectionSession> get sessionStream => _sessionController.stream;

  @override
  Stream<HubChangeEvent> get localChanges => _localChangesController.stream;

  void emitSession(HubConnectionSession next) {
    _session = next;
    if (!_sessionController.isClosed) {
      _sessionController.add(next);
    }
  }

  void connect({
    int? syncGeneration,
    bool? isWebSocketConnected,
    bool? isForeground,
    bool isAdmin = true,
    String hubUrl = 'http://127.0.0.1:8787',
    HubRepositories? repositories,
  }) {
    emitSession(
      HubConnectionSession(
        isConnected: true,
        isWebSocketConnected:
            isWebSocketConnected ?? _session.isWebSocketConnected,
        isForeground: isForeground ?? _session.isForeground,
        syncGeneration: syncGeneration ?? (_session.syncGeneration + 1),
        hubUrl: hubUrl,
        isAdmin: isAdmin,
        userLogin: 'alice',
        repositories: repositories ?? _session.repositories,
        hubChanges: _remoteChangesController.stream,
        uiActions: _uiActionsController.stream,
        routerHistoryStorage: _session.routerHistoryStorage,
      ),
    );
  }

  void setAdmin(bool isAdmin) {
    if (!_session.isConnected) return;
    emitSession(
      HubConnectionSession(
        isConnected: true,
        isWebSocketConnected: _session.isWebSocketConnected,
        isForeground: _session.isForeground,
        syncGeneration: _session.syncGeneration,
        hubUrl: _session.hubUrl,
        isAdmin: isAdmin,
        userLogin: _session.userLogin,
        clientSessionId: _session.clientSessionId,
        repositories: _session.repositories,
        hubChanges: _session.hubChanges,
        uiActions: _session.uiActions,
        routerHistoryStorage: _session.routerHistoryStorage,
      ),
    );
  }

  void setWebSocketConnected(bool connected) {
    if (!_session.isConnected) return;
    emitSession(
      HubConnectionSession(
        isConnected: true,
        isWebSocketConnected: connected,
        isForeground: _session.isForeground,
        syncGeneration: _session.syncGeneration,
        hubUrl: _session.hubUrl,
        isAdmin: _session.isAdmin,
        userLogin: _session.userLogin,
        clientSessionId: _session.clientSessionId,
        repositories: _session.repositories,
        hubChanges: _session.hubChanges,
        uiActions: _session.uiActions,
        routerHistoryStorage: _session.routerHistoryStorage,
      ),
    );
  }

  void setForeground(bool foreground) {
    if (_session.isConnected) {
      emitSession(
        HubConnectionSession(
          isConnected: true,
          isWebSocketConnected: _session.isWebSocketConnected,
          isForeground: foreground,
          syncGeneration: _session.syncGeneration,
          hubUrl: _session.hubUrl,
          isAdmin: _session.isAdmin,
          userLogin: _session.userLogin,
          clientSessionId: _session.clientSessionId,
          repositories: _session.repositories,
          hubChanges: _session.hubChanges,
          uiActions: _session.uiActions,
          routerHistoryStorage: _session.routerHistoryStorage,
        ),
      );
    } else {
      emitSession(
        HubConnectionSession.disconnected(
          hubUrl: _session.hubUrl,
          syncGeneration: _session.syncGeneration,
          isForeground: foreground,
          routerHistoryStorage: _session.routerHistoryStorage,
        ),
      );
    }
  }

  void disconnect() {
    emitSession(
      HubConnectionSession.disconnected(
        hubUrl: _session.hubUrl,
        syncGeneration: _session.syncGeneration,
        isForeground: _session.isForeground,
        routerHistoryStorage: _session.routerHistoryStorage,
      ),
    );
  }

  void emitRemoteChange(HubChangeEvent event) {
    if (!_remoteChangesController.isClosed) {
      _remoteChangesController.add(event);
    }
  }

  @override
  void emitLocalChange(HubChangeEvent event) {
    if (!_localChangesController.isClosed) {
      _localChangesController.add(event);
    }
  }

  @override
  void reportError(String message) => reportedErrors.add(message);

  @override
  void clearError() => clearErrorCount += 1;

  @override
  void requestHealthRefresh() => healthRefreshCount += 1;

  Future<void> dispose() async {
    await _sessionController.close();
    await _remoteChangesController.close();
    await _localChangesController.close();
    await _uiActionsController.close();
  }
}
