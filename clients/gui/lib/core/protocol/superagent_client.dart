import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';

import '../config/app_defaults.dart';
import '../models/hub_models.dart';
import '../network/hub_rpc_channel.dart';

export '../models/hub_error.dart';
export '../network/hub_rpc_channel.dart';

abstract class SuperAgentTransport implements HubRpcChannel {
  @override
  String get clientSessionId;
  @override
  bool get isWebSocketConnected;
  @override
  WebSocketConnectionState get webSocketState;
  @override
  Stream<WebSocketConnectionState> get webSocketStates;
  @override
  Stream<bool> get webSocketConnectedChanges;
  @override
  Stream<UiActionEvent> get uiActions;
  @override
  Stream<HubChangeEvent> get hubChanges;
  @override
  Stream<PreviewLogStreamEvent> get previewLogStream;

  @override
  Future<void> connectWebSocket();

  @override
  Future<Map<String, dynamic>> call(
    String op, [
    Map<String, dynamic> body = const {},
  ]);

  @override
  Future<HubUser> whoami();
  @override
  Future<HubStatus> status();

  /// The Hub's build identity; needs no token, so the connect page can read it
  /// before authenticating.
  @override
  Future<HubBuildInfo> health();
  Future<List<TicketSummary>> tickets({
    bool includeArchived = false,
    List<String>? ticketIds,
  });
  Future<TicketConversation> messages(String ticketId);
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  });
  Future<AskResult> ask({
    required String text,
    required String requestId,
    String? scope,
  });
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
  });
  Future<AskResult> createTaskFromIssue({
    required String text,
    required String requestId,
    required ExternalIssueRef externalIssue,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
  });
  Future<ExternalIssueListResult> listExternalIssues({
    String source = 'all',
    String? project,
    String? query,
    int? limit,
    bool refresh = false,
  });
  Future<ExternalIssueItem> getExternalIssue({
    required String ref,
    String? source,
    String? project,
    bool refresh = false,
  });
  Future<TicketSummary?> updateTicketDeps({
    required String ticketId,
    required List<String> dependsOn,
  });
  Future<TicketSummary?> startTicket(String ticketId);
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    int? limit,
    String? to,
    int waitMs = 0,
  });
  Future<
    ({
      List<RoleView> roles,
      String? defaultRole,
      List<FleetProfileView> profiles,
      ModelCatalogView? models,
    })
  >
  roles();
  Future<({List<RoleView> roles, List<FleetProfileView> profiles})> saveRole(
    RoleView role, {
    String? renameFrom,
  });
  Future<
    ({
      List<RoleView> roles,
      List<FleetProfileView> profiles,
      List<String> clearedProjectOwners,
    })
  >
  deleteRole(String name, {bool force = false});
  Future<({List<FleetProfileView> profiles, List<RoleView>? roles})>
  saveProfile(FleetProfileView profile, {String? renameFrom});
  Future<({List<FleetProfileView> profiles, List<RoleView>? roles})>
  deleteProfile(String id);
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  mainSession();
  Future<({MainSessionModelView? model, bool configurable})>
  saveMainSessionModel(MainSessionModelView model);
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  activateMainSession({
    required String provider,
    required String modelId,
    String? apiKey,
    String? baseUrl,
    String? api,
    String? thinkingLevel,
  });
  Future<List<ProjectView>> projects();
  Future<List<ProjectView>> saveProject(
    ProjectView project, {
    String? renameFrom,
  });
  Future<List<ProjectView>> deleteProject(String name, {String? projectId});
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

  @override
  Future<TerminalSessionView> createTerminalSession({
    String? cwd,
    int cols = 80,
    int rows = 24,
    String? shell,
  });

  @override
  Future<List<TerminalSessionView>> listTerminalSessions();

  @override
  Future<void> deleteTerminalSession(String sessionId);

  @override
  WebSocketChannel connectTerminalWs(String sessionId);
  Future<AskResult> reply({
    required String ticketId,
    required String text,
    required String requestId,
    int? replyToId,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
    bool clearPermissionMode = false,
    bool clearSandboxPolicy = false,
    bool clearEffort = false,
  });
  Future<AskResult> reopen({
    required String ticketId,
    required String text,
    required String requestId,
    int? replyToId,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
    bool clearPermissionMode = false,
    bool clearSandboxPolicy = false,
    bool clearEffort = false,
  });
  Future<void> stopTicket({required String ticketId, String? reason});
  Future<List<TicketInput>> updateQueuedInput({
    required String ticketId,
    required String inputId,
    required String text,
  });
  Future<List<TicketInput>> cancelQueuedInput({
    required String ticketId,
    required String inputId,
  });
  Future<List<TicketInput>> interruptAndRedirectTicket({
    required String ticketId,
    String? reason,
  });
  Future<void> retryTicket({
    required String ticketId,
    bool fresh = false,
    String? profile,
  });
  Future<void> closeTicket({required String ticketId, String? reason});
  Future<void> archiveTicket({required String ticketId, String? reason});
  Future<void> unarchiveTicket({required String ticketId});
  Future<TicketCheckpointsSnapshot> ticketCheckpoints(String ticketId);
  Future<TicketCheckpointDiff> ticketCheckpointDiff({
    required String ticketId,
    required String checkpointId,
  });
  Future<TicketRewindResult> rewindTicket({
    required String ticketId,
    String? checkpointId,
  });
  Future<TicketBranchResult> branchTicket({
    required String ticketId,
    String? checkpointId,
    String? name,
    String? prompt,
  });
  Future<TicketTodosSnapshot> ticketTodos(String ticketId);
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> createTicketTodo({
    required String ticketId,
    required String content,
    String? status,
  });
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> updateTicketTodo({
    required String ticketId,
    required String id,
    String? content,
    String? status,
  });
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> toggleTicketTodo({
    required String ticketId,
    required String id,
  });
  Future<List<TicketTodoItem>> deleteTicketTodo({
    required String ticketId,
    required String id,
  });
  Future<void> addFeedback({
    required String ref,
    required String label,
    String? note,
  });
  Future<List<TraceEntryView>> trace(String ref, {int? sinceSeq});
  Future<WhyExplanation> why(String ref);
  Future<TraceEntryView> runArchive(String assignmentId);
  Future<RunStreamChunk> runStream(
    String assignmentId, {
    int offset = 0,
    int stderrOffset = 0,
    int? maxBytes,
    int? maxLines,
  });
  Future<SessionContextView> fetchContext({String target = 'main'});
  Future<SessionContextView?> compactMainSession({String? instructions});
  Future<void> setSnooze({
    required String targetKind,
    required String targetId,
    int? snoozedUntil,
  });
  Future<List<DeliverableView>> deliverables({
    String? ticketId,
    int? planId,
    String? project,
    String? query,
    int? limit,
    bool? includeBody,
    int? reportId,
  });
  Future<({int autoArchiveDays, String controlConfirmMode, bool configurable})>
  hubSettings();
  Future<({int autoArchiveDays, String controlConfirmMode})> saveHubSettings({
    int? autoArchiveDays,
    String? controlConfirmMode,
  });
  Future<ControlProposalCardMeta> confirmProposal(String proposalId);
  Future<ControlProposalCardMeta> cancelProposal(String proposalId);
  Future<QuestionCardMeta> answerQuestion({
    required String questionId,
    required List<QuestionAnswerMeta> answers,
    QuestionRememberOption? remember,
  });
  Future<QuestionCardMeta> dismissQuestion(String questionId);
  Future<List<QuestionCardMeta>> questions({String status = 'pending'});
  Future<({List<CronJobView> jobs, bool configurable})> cronJobs();
  Future<GovernanceSummaryView> governanceSummary();
  Future<List<CronJobView>> saveCronJob(CronJobView job, {String? renameFrom});
  Future<List<CronJobView>> deleteCronJob(String job);
  Future<({String triggerId, String job})> runCronJobNow(String job);
  Future<({List<HookConfigView> hooks, bool configurable})> hooks({
    String? projectId,
    String? project,
  });
  Future<List<HookConfigView>> saveHook(
    HookConfigView hook, {
    String? renameFrom,
  });
  Future<List<HookConfigView>> deleteHook(String id);
  Future<List<HookRunView>> hookRuns({
    int? planId,
    String? hookId,
    String? projectId,
    String? status,
    int? limit,
  });
  Future<HookRunLogView> hookRunLog(String runId, {int? tailBytes});
  Future<HookRunView> retryHookRun(String runId);
  Future<HookTestResultView> testHook({
    String? id,
    HookConfigView? hook,
    String? event,
  });
  Future<({List<ResolvedPlanHookView> hooks})> savePlanHook({
    required Object planRef,
    required String hookId,
    required String kind,
    String? baseHookId,
    String? name,
    bool? enabled,
    List<String>? on,
    int? priority,
    String? command,
    String? cwd,
    int? timeoutMs,
    String? visibility,
    Map<String, String>? vars,
  });
  Future<({bool deleted, List<ResolvedPlanHookView> hooks})> deletePlanHook({
    required Object planRef,
    required String hookId,
  });
  Future<({PlanTargetView target, List<PlanTargetView> targets})>
  savePlanTarget({
    required Object planRef,
    required String key,
    required String path,
    String kind = 'workspace',
    String? note,
  });
  Future<({bool removed, List<PlanTargetView> targets})> deletePlanTarget({
    required Object planRef,
    required String key,
  });
  Future<
    ({
      List<IntegrationView> integrations,
      List<IntegrationDriverView> drivers,
      List<InstalledPluginView> plugins,
      bool configurable,
    })
  >
  integrations();
  Future<({IntegrationView integration, List<IntegrationView> integrations})>
  saveIntegration(
    IntegrationView integration, {
    String? renameFrom,
    List<String>? clearSecrets,
  });
  Future<McpJsonImportResultView> importMcpJson({
    required String json,
    bool dryRun = false,
    String conflictMode = 'skip',
    List<String>? selectedIds,
  });
  Future<List<IntegrationView>> deleteIntegration(
    String id, {
    bool force = false,
  });
  Future<IntegrationTestResultView> testIntegration({
    String? id,
    IntegrationView? integration,
    List<String>? clearSecrets,
  });
  Future<Map<String, dynamic>> syncIntegrations({String? id});
  Future<Map<String, dynamic>> previewPluginInstall({
    required String source,
    String? mode,
    String? ref,
  });
  Future<Map<String, dynamic>> installPlugin({
    required String source,
    String? mode,
    String? ref,
    bool force = false,
    bool runPrerequisites = false,
    bool runSetup = true,
  });
  Future<Map<String, dynamic>> setupPlugin({
    required String id,
    bool runPrerequisites = false,
    bool runSetup = true,
  });
  Future<Map<String, dynamic>> updatePlugin({
    required String id,
    String? source,
    String? ref,
    bool runPrerequisites = false,
    bool runSetup = true,
  });
  Future<Map<String, dynamic>> removePlugin({
    required String id,
    bool force = false,
  });
  Future<Map<String, dynamic>> reloadPlugin({required String id});
  Future<Map<String, dynamic>> pluginLogs({required String id, int? tailBytes});
  Future<Map<String, dynamic>> beginIntegrationAuth({
    required String id,
    String? mode,
  });
  Future<Map<String, dynamic>> pollIntegrationAuth({
    required String id,
    required String sessionId,
  });
  Future<Map<String, dynamic>> completeIntegrationAuth({
    required String id,
    required String sessionId,
    String? code,
    String? state,
    Map<String, String>? params,
  });
  Future<Map<String, dynamic>> logoutIntegrationAuth({required String id});
  Future<({List<ExternalWatchView> watches, List<ScheduledWakeupView> wakeups})>
  watches({int? planId, String? integrationId});
  Future<bool> cancelWatch({required String id, String kind = 'watch'});
  Future<({List<LocalSkillSummaryView> skills, bool reloadable})> skills();
  Future<SkillFileView> readSkillFile({
    required String name,
    required String path,
  });
  Future<List<LocalSkillSummaryView>> reloadSkills();
  Future<List<RuntimeProbeView>> probeRuntimes();
  Future<List<FleetProfileView>> profiles({String? nodeId});
  Future<List<DecisionLogEntryView>> decisionLog({
    String? scope,
    String? topic,
  });
  Future<DecisionLogEntryView> addDecisionLog({
    required String kind,
    required String topic,
    required String quote,
    String? scope,
    String? ticketId,
  });
  Future<DecisionLogEntryView> updateDecisionLog({
    required int id,
    String? kind,
    String? topic,
    String? quote,
    String? scope,
  });
  Future<void> deleteDecisionLog(int id);
  Future<MemoriesResponse> memories({
    String? scopeKind,
    String? scopeId,
    String? horizon,
    String? trust,
    String? status,
    String? keyPrefix,
    String? query,
    bool pendingPromotionOnly = false,
    bool includeArchived = false,
    bool includeContent = true,
    int? limit,
  });
  Future<MemoryEntryView> memoryDetail(int id);
  Future<MemoryEntryView> saveMemory({
    int? id,
    String? horizon,
    required String scopeKind,
    String? scopeId,
    String? trust,
    required String key,
    required String abstractText,
    String? content,
  });
  Future<void> deleteMemory(int id);
  Future<({MemoryEntryView source, MemoryEntryView promoted})> promoteMemory({
    required int id,
    String? scopeKind,
    String? scopeId,
    String? key,
    String? abstractText,
    String? content,
  });
  Future<MemoryEntryView> dismissMemoryPromotion(int id);
  Future<void> retryHealthItem({required String kind, required int id});
  Future<void> dismissHealthItem({required String kind, required int id});
  Future<UsageSummaryView> usage({String? ticketId});
  Future<DebugDoctorView> debugDoctor();
  Future<DebugQueuesView> debugQueues({
    String queue = 'all',
    String state = 'all',
    int limit = 30,
  });
  Future<DebugJournalView> debugJournal({
    String? kindPrefix,
    String? ticketId,
    int limit = 40,
  });
  Future<DebugBundleView> debugBundle({
    String scope = 'hub',
    String? ref,
    String format = 'markdown',
  });
  @override
  Future<void> setPaused({required bool pause, String? reason});
  Future<List<PlanSummary>> plans({
    String? project,
    String? status,
    bool includeArchived = false,
  });
  Future<PlanDetailView> planDetail(
    Object planRef, {
    bool includeArtifactBodies = false,
  });
  Future<PlanDetailView> createPlan({
    required String title,
    String? slug,
    String? summary,
    String? bodyMarkdown,
    String? project,
    String? orchestratorRoleId,
    String? orchestratorRole,
    bool syncToProjectFile = false,
    List<PlanStepInput>? steps,
  });
  Future<PlanDetailView> updatePlan(
    Object planRef, {
    String? title,
    String? slug,
    String? summary,
    String? bodyMarkdown,
    String? project,
    bool clearProject = false,
    String? orchestratorRoleId,
    String? orchestratorRole,
    bool clearOrchestratorRole = false,
    bool? syncToProjectFile,
    List<PlanStepInput>? steps,
  });
  Future<PlanExecuteResult> executePlan(
    Object planRef, {
    String mode = 'auto',
    List<String>? stepKeys,
    Map<String, String>? roleOverrides,
  });
  Future<({PlanDetailView plan, List<String> startedTicketIds})>
  startPlanBacklog(Object planRef, {List<String>? ticketIds});
  Future<PlanDetailView> acceptPlan(
    Object planRef, {
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  });
  Future<PlanDetailView> cancelPlan(
    Object planRef, {
    bool stopRunningTickets = false,
    String? reason,
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  });
  Future<PlanDetailView> archivePlan(Object planRef);
  Future<PlanDetailView> unarchivePlan(Object planRef);
  Future<void> deletePlan(Object planRef);
  Future<PlanExportResult> exportPlan(
    Object planRef, {
    bool writeToProject = false,
  });
  Future<TranscriptExportResult> exportConversation({
    String? to,
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  });
  Future<TranscriptExportResult> exportTicket(
    String ticketId, {
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  });
  Future<({int planId, String sessionId, int messageId})> sendPlanMessage({
    required Object planRef,
    required String text,
    String? requestId,
    int? replyToId,
    List<ImageAttachmentView> images = const [],
  });
  Future<List<PlanActivityEntry>> listPlanActivity(
    Object planRef, {
    int after = 0,
  });
  Future<WorkspacePreviewStateView> previewState({
    String? project,
    String? path,
  });
  Future<PreviewDetectResultView> previewDetect({
    String? project,
    String? path,
  });
  Future<WorkspacePreviewStateView> previewSaveConfig({
    String? project,
    String? path,
    required LaunchConfigView config,
    required bool confirmed,
  });
  Future<WorkspacePreviewStateView> previewSetAutoVerify({
    String? project,
    String? path,
    required bool enabled,
  });
  Future<WorkspacePreviewStateView> previewStartServer({
    String? project,
    String? path,
    required String server,
    bool confirmed = false,
  });
  Future<WorkspacePreviewStateView> previewStopServer({
    String? project,
    String? path,
    required String server,
  });
  Future<WorkspacePreviewStateView> previewRestartServer({
    String? project,
    String? path,
    required String server,
    bool confirmed = false,
  });
  Future<PreviewLogsResultView> previewLogs({
    String? project,
    String? path,
    String? server,
    int? afterSeq,
    int? limit,
  });
  Future<bool> previewSubscribeLogs({
    String? project,
    String? path,
    String? token,
  });
  Future<void> previewUnsubscribeLogs({String? token});
  Future<PreviewVerifyResultView> previewVerify({
    String? project,
    String? path,
    String mode = 'screenshot',
    String? server,
    String? url,
    int? viewportWidth,
    int? viewportHeight,
  });
  @override
  Future<void> close();
}

/// Talks to the SuperAgent Hub over `/api/v1/<op>` (HTTP POST) and `/api/v1/ws` (WebSocket RPC).
class SuperAgentClient implements SuperAgentTransport {
  final String baseUrl;
  final String token;
  final http.Client _http;
  final WebSocketConnector _wsConnector;
  final Duration requestTimeout;
  final Duration healthTimeout;
  final Duration wsReconnectBaseDelay;
  final Duration wsReconnectMaxDelay;
  final math.Random _random;
  @override
  final String clientSessionId;
  final StreamController<UiActionEvent> _uiActionsController =
      StreamController<UiActionEvent>.broadcast();
  final StreamController<HubChangeEvent> _hubChangesController =
      StreamController<HubChangeEvent>.broadcast();
  final StreamController<PreviewLogStreamEvent> _previewLogsController =
      StreamController<PreviewLogStreamEvent>.broadcast();
  final StreamController<WebSocketConnectionState> _wsStateController =
      StreamController<WebSocketConnectionState>.broadcast();
  final StreamController<bool> _wsConnectedController =
      StreamController<bool>.broadcast();

  @override
  Stream<UiActionEvent> get uiActions => _uiActionsController.stream;

  @override
  Stream<HubChangeEvent> get hubChanges => _hubChangesController.stream;

  @override
  Stream<PreviewLogStreamEvent> get previewLogStream =>
      _previewLogsController.stream;

  @override
  WebSocketConnectionState get webSocketState => _wsState;

  @override
  Stream<WebSocketConnectionState> get webSocketStates =>
      _wsStateController.stream;

  @override
  Stream<bool> get webSocketConnectedChanges => _wsConnectedController.stream;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _wsSubscription;
  WebSocketConnectionState _wsState = WebSocketConnectionState.disconnected;
  bool _wsReady = false;
  int _wsConnectEpoch = 0;
  int _wsReconnectAttempts = 0;
  Timer? _wsReconnectTimer;
  bool _closed = false;
  bool _lastReportedWsConnected = false;
  int _nextId = 1;
  final Map<String, Completer<Map<String, dynamic>>> _pending = {};

  @override
  bool get isWebSocketConnected =>
      !_closed &&
      _channel != null &&
      _wsReady &&
      _wsState == WebSocketConnectionState.connected;

  void _notifyWsConnectedChanged() {
    final current = isWebSocketConnected;
    if (current == _lastReportedWsConnected) return;
    _lastReportedWsConnected = current;
    if (!_wsConnectedController.isClosed) {
      _wsConnectedController.add(current);
    }
  }

  SuperAgentClient({
    required String baseUrl,
    required this.token,
    String? clientSessionId,
    http.Client? httpClient,
    WebSocketConnector? wsConnector,
    this.requestTimeout = AppDefaults.defaultRequestTimeout,
    this.healthTimeout = AppDefaults.defaultHealthTimeout,
    this.wsReconnectBaseDelay = AppDefaults.defaultWsReconnectBaseDelay,
    this.wsReconnectMaxDelay = AppDefaults.defaultWsReconnectMaxDelay,
    math.Random? random,
  }) : baseUrl = _normalizeBaseUrl(baseUrl),
       clientSessionId =
           clientSessionId ??
           'gui-${DateTime.now().microsecondsSinceEpoch}-${math.Random().nextInt(999999)}',
       _http = httpClient ?? http.Client(),
       _wsConnector = wsConnector ?? WebSocketChannel.connect,
       _random = random ?? math.Random();

  static String _normalizeBaseUrl(String raw) {
    final trimmed = raw.trim();
    if (trimmed.endsWith('/')) {
      return trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  Uri httpUri(String op) => Uri.parse('$baseUrl/api/v1/$op');

  Uri wsUri() {
    final parsed = Uri.parse(baseUrl);
    final scheme = parsed.scheme == 'https' ? 'wss' : 'ws';
    return parsed.replace(
      scheme: scheme,
      path: '${parsed.path}/api/v1/ws',
      queryParameters: {'token': token, 'clientSessionId': clientSessionId},
    );
  }

  void _setWsState(WebSocketConnectionState next) {
    if (_wsState == next) {
      _notifyWsConnectedChanged();
      return;
    }
    _wsState = next;
    if (!_wsStateController.isClosed) {
      _wsStateController.add(next);
    }
    _notifyWsConnectedChanged();
  }

  void _cancelWsReconnectTimer() {
    _wsReconnectTimer?.cancel();
    _wsReconnectTimer = null;
  }

  Duration _nextWsReconnectDelay(int attempt) {
    final exponent = math.min(attempt - 1, 10);
    final rawMs = wsReconnectBaseDelay.inMilliseconds * (1 << exponent);
    final maxMs = math.max(1, wsReconnectMaxDelay.inMilliseconds);
    final cappedMs = math.min(rawMs, maxMs);
    final jitterFactor = 0.8 + (_random.nextDouble() * 0.4);
    final jitteredMs = (cappedMs * jitterFactor).round().clamp(1, maxMs);
    return Duration(milliseconds: jitteredMs);
  }

  void _scheduleWsReconnect() {
    if (_closed || _wsReconnectTimer != null) return;
    _wsReconnectAttempts += 1;
    final delay = _nextWsReconnectDelay(_wsReconnectAttempts);
    _wsReconnectTimer = Timer(delay, () {
      _wsReconnectTimer = null;
      if (!_closed) {
        unawaited(_attemptWebSocketConnect());
      }
    });
  }

  /// Minimum RPC timeout for `hooks/test`, comfortably above Hub's 30s
  /// interactive dry-run cap plus 1.5s process-group SIGKILL grace period.
  static const Duration hookTestRequestTimeout = Duration(seconds: 45);

  Duration _resolveRequestTimeout(String op, Map<String, dynamic> body) {
    var resolved = requestTimeout;
    if (op == 'hooks/test' && hookTestRequestTimeout > resolved) {
      resolved = hookTestRequestTimeout;
    }
    final rawWaitMs = body['waitMs'];
    if (rawWaitMs is num && rawWaitMs > 0) {
      final waitBound =
          Duration(milliseconds: rawWaitMs.toInt()) +
          AppDefaults.defaultLongPollTimeoutBuffer;
      if (waitBound > resolved) {
        resolved = waitBound;
      }
    }
    return resolved;
  }

  @override
  Future<void> connectWebSocket() async {
    if (_closed || _channel != null || _wsReconnectTimer != null) return;
    await _attemptWebSocketConnect();
  }

  Future<void> _attemptWebSocketConnect() async {
    if (_closed || _channel != null) return;
    _cancelWsReconnectTimer();
    final epoch = ++_wsConnectEpoch;
    _wsReady = false;
    _setWsState(WebSocketConnectionState.connecting);
    try {
      final channel = _wsConnector(wsUri());
      _channel = channel;
      _wsSubscription = channel.stream.listen(
        _onWsFrame,
        onError: (_) {
          if (!_closed && epoch == _wsConnectEpoch) {
            _resetWs(scheduleReconnect: true, degraded: true);
          }
        },
        onDone: () {
          if (!_closed && epoch == _wsConnectEpoch) {
            _resetWs(
              scheduleReconnect: true,
              degraded: !_wsReady || _wsReconnectAttempts > 0,
            );
          }
        },
      );
      await channel.ready.timeout(requestTimeout);
      if (_closed ||
          epoch != _wsConnectEpoch ||
          !identical(_channel, channel)) {
        return;
      }
      _wsReady = true;
      _wsReconnectAttempts = 0;
      _setWsState(WebSocketConnectionState.connected);
    } catch (_) {
      if (!_closed && epoch == _wsConnectEpoch) {
        _resetWs(scheduleReconnect: true, degraded: true);
      }
    }
  }

  void _onWsFrame(dynamic raw) {
    if (raw is! String) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return;
    }
    if (decoded is! Map<String, dynamic>) return;
    if (decoded['event'] == 'ui.action') {
      if (!_uiActionsController.isClosed) {
        _uiActionsController.add(UiActionEvent.fromJson(decoded));
      }
      return;
    }
    if (decoded['event'] == 'hub.changed') {
      if (!_hubChangesController.isClosed) {
        _hubChangesController.add(HubChangeEvent.fromJson(decoded));
      }
      return;
    }
    if (decoded['event'] == 'preview.log') {
      if (!_previewLogsController.isClosed) {
        _previewLogsController.add(PreviewLogStreamEvent.fromJson(decoded));
      }
      return;
    }
    final id = decoded['id']?.toString();
    if (id == null) return;
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;
    if (decoded['ok'] == true) {
      final data = decoded['data'];
      completer.complete(
        data is Map<String, dynamic> ? data : <String, dynamic>{'value': data},
      );
    } else {
      completer.completeError(
        SuperAgentApiException(
          (decoded['status'] as num?)?.toInt() ?? 500,
          decoded['error']?.toString() ?? 'request failed',
          decoded,
        ),
      );
    }
  }

  void _resetWs({bool scheduleReconnect = false, bool degraded = false}) {
    _wsConnectEpoch += 1;
    _wsReady = false;
    _wsSubscription?.cancel();
    _wsSubscription = null;
    final ch = _channel;
    _channel = null;
    _notifyWsConnectedChanged();
    ch?.sink.close();
    for (final c in _pending.values) {
      if (!c.isCompleted) {
        c.completeError(
          const SuperAgentApiException(503, 'WebSocket disconnected', {
            'code': 'WS_DISCONNECTED',
          }),
        );
      }
    }
    _pending.clear();
    if (_closed) {
      _cancelWsReconnectTimer();
      _setWsState(WebSocketConnectionState.disconnected);
      return;
    }
    _setWsState(
      degraded
          ? WebSocketConnectionState.degraded
          : WebSocketConnectionState.disconnected,
    );
    if (scheduleReconnect) {
      _scheduleWsReconnect();
    }
  }

  @override
  Future<Map<String, dynamic>> call(
    String op, [
    Map<String, dynamic> body = const {},
  ]) async {
    if (isWebSocketConnected) {
      try {
        return await _callWs(op, body);
      } catch (e) {
        if (e is SuperAgentApiException && e.status != 503) rethrow;
      }
    }
    return _callHttp(op, body);
  }

  Future<Map<String, dynamic>> _callWs(
    String op,
    Map<String, dynamic> body,
  ) async {
    final channel = _channel;
    if (channel == null || !isWebSocketConnected) {
      throw const SuperAgentApiException(503, 'WebSocket not connected', {
        'code': 'WS_NOT_CONNECTED',
      });
    }
    final id = 'req-${_nextId++}';
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;
    channel.sink.add(jsonEncode({'id': id, 'op': op, 'body': body}));
    return completer.future.timeout(
      _resolveRequestTimeout(op, body),
      onTimeout: () {
        _pending.remove(id);
        throw const SuperAgentApiException(408, 'WebSocket request timed out');
      },
    );
  }

  Future<Map<String, dynamic>> _callHttp(
    String op,
    Map<String, dynamic> body,
  ) async {
    final timeout = _resolveRequestTimeout(op, body);
    final http.Response response;
    try {
      response = await _http
          .post(
            httpUri(op),
            headers: {
              'authorization': 'Bearer $token',
              'content-type': 'application/json',
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw const SuperAgentApiException(408, 'HTTP request timed out');
    } catch (e) {
      throw SuperAgentApiException(503, 'network error: $e');
    }
    Map<String, dynamic> decoded = const {};
    if (response.bodyBytes.isNotEmpty) {
      try {
        final raw = jsonDecode(
          utf8.decode(response.bodyBytes, allowMalformed: true),
        );
        if (raw is Map<String, dynamic>) {
          decoded = raw;
        }
      } catch (_) {
        if (response.statusCode < 400) {
          throw const SuperAgentApiException(502, 'invalid JSON response', {
            'code': 'INVALID_JSON_RESPONSE',
          });
        }
      }
    }
    if (response.statusCode >= 400) {
      throw SuperAgentApiException(
        response.statusCode,
        decoded['error']?.toString() ?? 'HTTP ${response.statusCode}',
        decoded.isEmpty ? null : decoded,
      );
    }
    return decoded;
  }

  @override
  Future<HubUser> whoami() async {
    final data = await call('whoami');
    return HubUser.fromJson(data);
  }

  @override
  Future<HubStatus> status() async {
    final data = await call('status');
    return HubStatus.fromJson(data);
  }

  @override
  Future<HubBuildInfo> health() async {
    final http.Response response;
    try {
      response = await _http.get(httpUri('health')).timeout(healthTimeout);
    } on TimeoutException {
      throw const SuperAgentApiException(408, 'Health check timed out');
    } catch (e) {
      throw SuperAgentApiException(503, 'network error: $e');
    }
    if (response.statusCode >= 400) {
      throw SuperAgentApiException(
        response.statusCode,
        'HTTP ${response.statusCode}',
      );
    }
    final raw = jsonDecode(
      utf8.decode(response.bodyBytes, allowMalformed: true),
    );
    return HubBuildInfo.fromJson(raw is Map<String, dynamic> ? raw : const {});
  }

  @override
  Future<List<TicketSummary>> tickets({
    bool includeArchived = false,
    List<String>? ticketIds,
  }) async {
    final body = <String, dynamic>{
      if (includeArchived) 'includeArchived': true,
      'ticketIds': ?ticketIds,
    };
    final data = await call('tickets', body);
    final list = data['tickets'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(TicketSummary.fromJson)
        .toList();
  }

  @override
  Future<TicketConversation> messages(String ticketId) async {
    final data = await call('messages', {'ticketId': ticketId});
    return TicketConversation.fromJson(data);
  }

  @override
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  }) async {
    final data = await call('updates', {
      'ref': ref,
      'after': after,
      'activityAfter': ?activityAfter,
      'waitMs': waitMs,
      if (includeInputs) 'includeInputs': true,
      if (!includeMessages) 'includeMessages': false,
      'inputsAfter': ?inputsAfter,
    });
    return TicketUpdatesSnapshot.fromJson(data);
  }

  @override
  Future<AskResult> ask({
    required String text,
    required String requestId,
    String? scope,
  }) async {
    final data = await call('ask', {
      'text': text,
      'requestId': requestId,
      if (scope != null && scope.trim().isNotEmpty) 'scope': scope.trim(),
    });
    return AskResult.fromJson(data);
  }

  @override
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
  }) async {
    final data = await call('instruct', {
      'text': text,
      'requestId': requestId,
      if (scope != null && scope.trim().isNotEmpty) 'scope': scope.trim(),
      if (role != null && role.trim().isNotEmpty) 'role': role.trim(),
      if (dependsOn != null && dependsOn.isNotEmpty) 'dependsOn': dependsOn,
      if (startMode != null && startMode.trim().isNotEmpty)
        'startMode': startMode.trim(),
      'replyToId': ?replyToId,
      if (fork) 'fork': true,
      if (to != null && to.trim().isNotEmpty) 'to': to.trim(),
      'clientSessionId': clientSessionId,
      if (images != null && images.isNotEmpty)
        'images': images.map((img) => img.toJson()).toList(),
      if (permissionMode != null && permissionMode.trim().isNotEmpty)
        'permissionMode': permissionMode.trim(),
      if (sandboxPolicy != null && sandboxPolicy.trim().isNotEmpty)
        'sandboxPolicy': sandboxPolicy.trim(),
      if (effort != null && effort.trim().isNotEmpty) 'effort': effort.trim(),
    });
    return AskResult.fromJson(data);
  }

  @override
  Future<AskResult> createTaskFromIssue({
    required String text,
    required String requestId,
    required ExternalIssueRef externalIssue,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
  }) async {
    final data = await call('instruct', {
      'text': text,
      'requestId': requestId,
      if (scope != null && scope.trim().isNotEmpty) 'scope': scope.trim(),
      if (role != null && role.trim().isNotEmpty) 'role': role.trim(),
      if (dependsOn != null && dependsOn.isNotEmpty) 'dependsOn': dependsOn,
      if (startMode != null && startMode.trim().isNotEmpty)
        'startMode': startMode.trim(),
      'clientSessionId': clientSessionId,
      'externalIssue': externalIssue.toJson(),
    });
    return AskResult.fromJson(data);
  }

  @override
  Future<ExternalIssueListResult> listExternalIssues({
    String source = 'all',
    String? project,
    String? query,
    int? limit,
    bool refresh = false,
  }) async {
    final data = await call('issues/list', {
      'source': source,
      if (project != null && project.trim().isNotEmpty)
        'project': project.trim(),
      if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
      'limit': ?limit,
      if (refresh) 'refresh': true,
    });
    return ExternalIssueListResult.fromJson(data);
  }

  @override
  Future<ExternalIssueItem> getExternalIssue({
    required String ref,
    String? source,
    String? project,
    bool refresh = false,
  }) async {
    final data = await call('issues/detail', {
      'ref': ref.trim(),
      if (source != null && source.trim().isNotEmpty) 'source': source.trim(),
      if (project != null && project.trim().isNotEmpty)
        'project': project.trim(),
      if (refresh) 'refresh': true,
    });
    final raw = data['issue'];
    if (raw is! Map<String, dynamic>) {
      throw const SuperAgentApiException(
        502,
        'External issue detail missing in response',
      );
    }
    return ExternalIssueItem.fromJson(raw);
  }

  @override
  Future<TicketSummary?> updateTicketDeps({
    required String ticketId,
    required List<String> dependsOn,
  }) async {
    final data = await call('tickets/deps', {
      'ticketId': ticketId,
      'dependsOn': dependsOn,
    });
    final raw = data['ticket'];
    return raw is Map<String, dynamic> ? TicketSummary.fromJson(raw) : null;
  }

  @override
  Future<TicketSummary?> startTicket(String ticketId) async {
    final data = await call('tickets/start', {'ticketId': ticketId});
    final raw = data['ticket'];
    return raw is Map<String, dynamic> ? TicketSummary.fromJson(raw) : null;
  }

  @override
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    int? limit,
    String? to,
    int waitMs = 0,
  }) async {
    final data = await call('conversation', {
      if (before == null) 'after': after,
      'before': ?before,
      'limit': ?limit,
      'to': ?to,
      'waitMs': waitMs,
    });
    return ConversationSnapshot.fromJson(data);
  }

  ({
    List<RoleView> roles,
    String? defaultRole,
    List<FleetProfileView> profiles,
    ModelCatalogView? models,
  })
  _parseRolesPayload(Map<String, dynamic> data) {
    final rawRoles = data['roles'] as List<dynamic>? ?? const [];
    final rawProfiles = data['profiles'] as List<dynamic>? ?? const [];
    final rawModels = data['models'] is Map<String, dynamic>
        ? ModelCatalogView.fromJson(data['models'] as Map<String, dynamic>)
        : null;
    final defaultRole = (data['defaultRole'] as String?)?.trim();
    return (
      roles: rawRoles
          .whereType<Map<String, dynamic>>()
          .map(RoleView.fromJson)
          .toList(),
      defaultRole: (defaultRole != null && defaultRole.isNotEmpty)
          ? defaultRole
          : null,
      profiles: rawProfiles
          .whereType<Map<String, dynamic>>()
          .map(FleetProfileView.fromJson)
          .toList(),
      models: rawModels,
    );
  }

  @override
  Future<
    ({
      List<RoleView> roles,
      String? defaultRole,
      List<FleetProfileView> profiles,
      ModelCatalogView? models,
    })
  >
  roles() async {
    return _parseRolesPayload(await call('roles'));
  }

  @override
  Future<({List<RoleView> roles, List<FleetProfileView> profiles})> saveRole(
    RoleView role, {
    String? renameFrom,
  }) async {
    final parsed = _parseRolesPayload(
      await call('roles/save', {
        'role': role.toJson(),
        if (renameFrom != null && renameFrom.trim().isNotEmpty)
          'renameFrom': renameFrom.trim(),
      }),
    );
    return (roles: parsed.roles, profiles: parsed.profiles);
  }

  @override
  Future<
    ({
      List<RoleView> roles,
      List<FleetProfileView> profiles,
      List<String> clearedProjectOwners,
    })
  >
  deleteRole(String name, {bool force = false}) async {
    final data = await call('roles/save', {
      'delete': name,
      if (force) 'force': true,
    });
    final parsed = _parseRolesPayload(data);
    final rawCleared =
        data['clearedProjectOwners'] as List<dynamic>? ?? const [];
    return (
      roles: parsed.roles,
      profiles: parsed.profiles,
      clearedProjectOwners: rawCleared.whereType<String>().toList(),
    );
  }

  ({List<FleetProfileView> profiles, List<RoleView>? roles})
  _parseProfilesSavePayload(Map<String, dynamic> data) {
    final rawProfiles = data['profiles'] as List<dynamic>? ?? const [];
    final rawRoles = data['roles'];
    return (
      profiles: rawProfiles
          .whereType<Map<String, dynamic>>()
          .map(FleetProfileView.fromJson)
          .toList(),
      roles: rawRoles is List<dynamic>
          ? rawRoles
                .whereType<Map<String, dynamic>>()
                .map(RoleView.fromJson)
                .toList()
          : null,
    );
  }

  @override
  Future<({List<FleetProfileView> profiles, List<RoleView>? roles})>
  saveProfile(FleetProfileView profile, {String? renameFrom}) async {
    return _parseProfilesSavePayload(
      await call('profiles/save', {
        'profile': profile.toJson(),
        if (renameFrom != null && renameFrom.trim().isNotEmpty)
          'renameFrom': renameFrom.trim(),
      }),
    );
  }

  @override
  Future<({List<FleetProfileView> profiles, List<RoleView>? roles})>
  deleteProfile(String id) async {
    return _parseProfilesSavePayload(
      await call('profiles/save', {'delete': id}),
    );
  }

  ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  _parseMainSessionPayload(Map<String, dynamic> data) {
    final rawModel = data['model'];
    final parsedModel = rawModel is Map<String, dynamic>
        ? MainSessionModelView.fromJson(rawModel)
        : null;
    final validModel =
        parsedModel != null &&
            parsedModel.provider.isNotEmpty &&
            parsedModel.modelId.isNotEmpty
        ? parsedModel
        : null;
    final rawModels = data['models'] is Map<String, dynamic>
        ? ModelCatalogView.fromJson(data['models'] as Map<String, dynamic>)
        : null;
    return (
      model: validModel,
      configurable: data['configurable'] as bool? ?? false,
      models: rawModels,
    );
  }

  @override
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  mainSession() async {
    return _parseMainSessionPayload(await call('main-session'));
  }

  @override
  Future<({MainSessionModelView? model, bool configurable})>
  saveMainSessionModel(MainSessionModelView model) async {
    final parsed = _parseMainSessionPayload(
      await call('main-session/save', {'model': model.toJson()}),
    );
    return (model: parsed.model, configurable: parsed.configurable);
  }

  @override
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  activateMainSession({
    required String provider,
    required String modelId,
    String? apiKey,
    String? baseUrl,
    String? api,
    String? thinkingLevel,
  }) async {
    final body = <String, dynamic>{
      'provider': provider,
      'modelId': modelId,
      if (apiKey != null && apiKey.trim().isNotEmpty) 'apiKey': apiKey.trim(),
      if (baseUrl != null && baseUrl.trim().isNotEmpty)
        'baseUrl': baseUrl.trim(),
      if (api != null && api.trim().isNotEmpty) 'api': api.trim(),
      if (thinkingLevel != null && thinkingLevel.trim().isNotEmpty)
        'thinkingLevel': thinkingLevel.trim(),
    };
    return _parseMainSessionPayload(await call('main-session/activate', body));
  }

  List<ProjectView> _parseProjectsPayload(Map<String, dynamic> data) {
    final raw = data['projects'] as List<dynamic>? ?? const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(ProjectView.fromJson)
        .toList();
  }

  @override
  Future<List<ProjectView>> projects() async {
    return _parseProjectsPayload(await call('projects'));
  }

  @override
  Future<List<ProjectView>> saveProject(
    ProjectView project, {
    String? renameFrom,
  }) async {
    return _parseProjectsPayload(
      await call('projects/save', {
        'project': project.toJson(),
        if (renameFrom != null && renameFrom.trim().isNotEmpty)
          'renameFrom': renameFrom.trim(),
      }),
    );
  }

  @override
  Future<List<ProjectView>> deleteProject(
    String name, {
    String? projectId,
  }) async {
    return _parseProjectsPayload(
      await call('projects/save', {
        'delete': name,
        if (projectId != null && projectId.trim().isNotEmpty)
          'deleteId': projectId.trim(),
      }),
    );
  }

  @override
  Future<DirectoryListingView> listDirectories({
    String? path,
    bool showHidden = false,
  }) async {
    final data = await call('fs/dirs', {
      if (path != null && path.trim().isNotEmpty) 'path': path.trim(),
      if (showHidden) 'showHidden': true,
    });
    return DirectoryListingView.fromJson(data);
  }

  @override
  Future<FsListingView> listFsEntries({
    String? path,
    bool showHidden = false,
  }) async {
    final data = await call('fs/entries', {
      if (path != null && path.trim().isNotEmpty) 'path': path.trim(),
      if (showHidden) 'showHidden': true,
    });
    return FsListingView.fromJson(data);
  }

  @override
  Future<TerminalSessionView> createTerminalSession({
    String? cwd,
    int cols = 80,
    int rows = 24,
    String? shell,
  }) async {
    final data = await call('terminal/sessions/create', {
      if (cwd != null && cwd.trim().isNotEmpty) 'cwd': cwd.trim(),
      'cols': cols,
      'rows': rows,
      if (shell != null && shell.trim().isNotEmpty) 'shell': shell.trim(),
    });
    return TerminalSessionView.fromJson(data);
  }

  @override
  Future<List<TerminalSessionView>> listTerminalSessions() async {
    final data = await call('terminal/sessions/list', {});
    final raw = data['sessions'] as List<dynamic>? ?? const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(TerminalSessionView.fromJson)
        .toList();
  }

  @override
  Future<void> deleteTerminalSession(String sessionId) async {
    await call('terminal/sessions/delete', {'sessionId': sessionId});
  }

  Uri terminalWsUri(String sessionId) {
    final parsed = Uri.parse(baseUrl);
    final scheme = parsed.scheme == 'https' ? 'wss' : 'ws';
    return parsed.replace(
      scheme: scheme,
      path: '${parsed.path}/api/v1/terminal/ws',
      queryParameters: {'token': token, 'sessionId': sessionId},
    );
  }

  @override
  WebSocketChannel connectTerminalWs(String sessionId) {
    return _wsConnector(terminalWsUri(sessionId));
  }

  @override
  Future<FsFilePreviewView> readFile({
    required String path,
    int? maxBytes,
  }) async {
    final data = await call('fs/read', {
      'path': path.trim(),
      // ignore: use_null_aware_elements
      if (maxBytes != null) 'maxBytes': maxBytes,
    });
    return FsFilePreviewView.fromJson(data);
  }

  @override
  Future<FsFileWriteResultView> writeFile({
    required String path,
    required String content,
    required int expectedMtimeMs,
    bool force = false,
  }) async {
    final data = await call('fs/write', {
      'path': path.trim(),
      'content': content,
      'expectedMtimeMs': expectedMtimeMs,
      if (force) 'force': true,
    });
    return FsFileWriteResultView.fromJson(data);
  }

  @override
  Future<GitRefsView> gitRefs({
    required String path,
    String? query,
    int? limit,
    int? planId,
    String? ticketId,
  }) async {
    final data = await call('fs/git-refs', {
      'path': path.trim(),
      if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
      'limit': ?limit,
      'planId': ?planId,
      if (ticketId != null && ticketId.trim().isNotEmpty)
        'ticketId': ticketId.trim(),
    });
    return GitRefsView.fromJson(data);
  }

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
  }) async {
    final data = await call('fs/git-commits', {
      'path': path.trim(),
      'scope': scope,
      if (baseRef != null && baseRef.trim().isNotEmpty)
        'baseRef': baseRef.trim(),
      if (sourceRef != null && sourceRef.trim().isNotEmpty)
        'sourceRef': sourceRef.trim(),
      if (targetRef != null && targetRef.trim().isNotEmpty)
        'targetRef': targetRef.trim(),
      if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
      'limit': ?limit,
      'planId': ?planId,
      if (ticketId != null && ticketId.trim().isNotEmpty)
        'ticketId': ticketId.trim(),
    });
    return GitCommitsView.fromJson(data);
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
    final data = await call('fs/git-status', {
      if (path != null && path.trim().isNotEmpty) 'path': path.trim(),
      'scope': scope,
      if (baseRef != null && baseRef.trim().isNotEmpty)
        'baseRef': baseRef.trim(),
      if (sourceRef != null && sourceRef.trim().isNotEmpty)
        'sourceRef': sourceRef.trim(),
      if (targetRef != null && targetRef.trim().isNotEmpty)
        'targetRef': targetRef.trim(),
      if (compareMode != null && compareMode.trim().isNotEmpty)
        'compareMode': compareMode.trim(),
      if (commitSha != null && commitSha.trim().isNotEmpty)
        'commitSha': commitSha.trim(),
      'planId': ?planId,
      if (ticketId != null && ticketId.trim().isNotEmpty)
        'ticketId': ticketId.trim(),
    });
    return GitStatusView.fromJson(data);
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
    final data = await call('fs/diff', {
      'path': path.trim(),
      'filePath': filePath.trim(),
      if (oldPath != null && oldPath.trim().isNotEmpty)
        'oldPath': oldPath.trim(),
      'scope': scope,
      if (baseRef != null && baseRef.trim().isNotEmpty)
        'baseRef': baseRef.trim(),
      if (sourceRef != null && sourceRef.trim().isNotEmpty)
        'sourceRef': sourceRef.trim(),
      if (targetRef != null && targetRef.trim().isNotEmpty)
        'targetRef': targetRef.trim(),
      if (compareMode != null && compareMode.trim().isNotEmpty)
        'compareMode': compareMode.trim(),
      if (commitSha != null && commitSha.trim().isNotEmpty)
        'commitSha': commitSha.trim(),
      'planId': ?planId,
      if (ticketId != null && ticketId.trim().isNotEmpty)
        'ticketId': ticketId.trim(),
    });
    return GitFileDiffView.fromJson(data);
  }

  @override
  Future<GitMutationResultView> gitStage({
    required String path,
    List<String>? filePaths,
    bool all = false,
  }) async {
    final data = await call('fs/git-stage', {
      'path': path.trim(),
      'filePaths': ?filePaths,
      'all': all,
    });
    return GitMutationResultView.fromJson(data);
  }

  @override
  Future<GitMutationResultView> gitUnstage({
    required String path,
    List<String>? filePaths,
    bool all = false,
  }) async {
    final data = await call('fs/git-unstage', {
      'path': path.trim(),
      'filePaths': ?filePaths,
      'all': all,
    });
    return GitMutationResultView.fromJson(data);
  }

  @override
  Future<GitMutationResultView> gitRevert({
    required String path,
    required String filePath,
  }) async {
    final data = await call('fs/git-revert', {
      'path': path.trim(),
      'filePath': filePath.trim(),
    });
    return GitMutationResultView.fromJson(data);
  }

  @override
  Future<GitMutationResultView> gitCommit({
    required String path,
    required String message,
    bool stageAll = false,
  }) async {
    final data = await call('fs/git-commit', {
      'path': path.trim(),
      'message': message,
      'stageAll': stageAll,
    });
    return GitMutationResultView.fromJson(data);
  }

  @override
  Future<GitMutationResultView> gitPush({
    required String path,
    String? remote,
    String? branch,
    bool setUpstream = true,
  }) async {
    final data = await call('fs/git-push', {
      'path': path.trim(),
      if (remote != null && remote.trim().isNotEmpty) 'remote': remote.trim(),
      if (branch != null && branch.trim().isNotEmpty) 'branch': branch.trim(),
      'setUpstream': setUpstream,
    });
    return GitMutationResultView.fromJson(data);
  }

  @override
  Future<PrStatusView> prStatus({required String path}) async {
    final data = await call('fs/pr-status', {'path': path.trim()});
    return PrStatusView.fromJson(data);
  }

  @override
  Future<PrCreateResultView> prCreate({
    required String path,
    required String title,
    String body = '',
    String? baseRef,
    bool draft = false,
  }) async {
    final data = await call('fs/pr-create', {
      'path': path.trim(),
      'title': title.trim(),
      'body': body,
      if (baseRef != null && baseRef.trim().isNotEmpty)
        'baseRef': baseRef.trim(),
      'draft': draft,
    });
    return PrCreateResultView.fromJson(data);
  }

  @override
  Future<PrMergeResultView> prMerge({
    required String path,
    int? prNumber,
    String method = 'squash',
    bool deleteBranch = false,
    String? ticketId,
  }) async {
    final data = await call('fs/pr-merge', {
      'path': path.trim(),
      'prNumber': ?prNumber,
      'method': method,
      'deleteBranch': deleteBranch,
      if (ticketId != null && ticketId.trim().isNotEmpty)
        'ticketId': ticketId.trim(),
    });
    return PrMergeResultView.fromJson(data);
  }

  @override
  Future<PrReviewThreadsView> prReviewThreads({
    required String path,
    int? prNumber,
  }) async {
    final data = await call('fs/pr-review-threads', {
      'path': path.trim(),
      'prNumber': ?prNumber,
    });
    return PrReviewThreadsView.fromJson(data);
  }

  @override
  Future<PrReviewReplyResultView> prReviewReply({
    required String path,
    required String threadId,
    required String body,
  }) async {
    final data = await call('fs/pr-review-reply', {
      'path': path.trim(),
      'threadId': threadId.trim(),
      'body': body,
    });
    return PrReviewReplyResultView.fromJson(data);
  }

  @override
  Future<PrReviewResolveResultView> prReviewResolve({
    required String path,
    required String threadId,
    required bool resolved,
  }) async {
    final data = await call('fs/pr-review-resolve', {
      'path': path.trim(),
      'threadId': threadId.trim(),
      'resolved': resolved,
    });
    return PrReviewResolveResultView.fromJson(data);
  }

  @override
  Future<GithubRepoListView> listGithubRepos({
    String? query,
    int limit = 30,
  }) async {
    final trimmedQuery = query?.trim();
    final data = await call('workspace/github-repos', {
      if (trimmedQuery != null && trimmedQuery.isNotEmpty)
        'query': trimmedQuery,
      'limit': limit,
    });
    return GithubRepoListView.fromJson(data);
  }

  @override
  Future<List<FileSearchMatchView>> searchFiles({
    String? project,
    String? path,
    String? query,
    int limit = 20,
  }) async {
    final data = await call('fs/search', {
      if (project != null && project.trim().isNotEmpty)
        'project': project.trim(),
      if (path != null && path.trim().isNotEmpty) 'path': path.trim(),
      if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
      'limit': limit,
    });
    final raw = data['matches'] as List<dynamic>? ?? const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(FileSearchMatchView.fromJson)
        .toList();
  }

  @override
  Future<AskResult> reply({
    required String ticketId,
    required String text,
    required String requestId,
    int? replyToId,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
    bool clearPermissionMode = false,
    bool clearSandboxPolicy = false,
    bool clearEffort = false,
  }) async {
    final data = await call('reply', {
      'ticketId': ticketId,
      'text': text,
      'requestId': requestId,
      'replyToId': ?replyToId,
      'to': ?to,
      if (images != null && images.isNotEmpty)
        'images': images.map((img) => img.toJson()).toList(),
      if (clearPermissionMode)
        'permissionMode': null
      else if (permissionMode != null && permissionMode.trim().isNotEmpty)
        'permissionMode': permissionMode.trim(),
      if (clearSandboxPolicy)
        'sandboxPolicy': null
      else if (sandboxPolicy != null && sandboxPolicy.trim().isNotEmpty)
        'sandboxPolicy': sandboxPolicy.trim(),
      if (clearEffort)
        'effort': null
      else if (effort != null && effort.trim().isNotEmpty)
        'effort': effort.trim(),
    });
    return AskResult.fromJson(data);
  }

  @override
  Future<AskResult> reopen({
    required String ticketId,
    required String text,
    required String requestId,
    int? replyToId,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
    bool clearPermissionMode = false,
    bool clearSandboxPolicy = false,
    bool clearEffort = false,
  }) async {
    final data = await call('reopen', {
      'ticketId': ticketId,
      'text': text,
      'requestId': requestId,
      'replyToId': ?replyToId,
      'to': ?to,
      if (images != null && images.isNotEmpty)
        'images': images.map((img) => img.toJson()).toList(),
      if (clearPermissionMode)
        'permissionMode': null
      else if (permissionMode != null && permissionMode.trim().isNotEmpty)
        'permissionMode': permissionMode.trim(),
      if (clearSandboxPolicy)
        'sandboxPolicy': null
      else if (sandboxPolicy != null && sandboxPolicy.trim().isNotEmpty)
        'sandboxPolicy': sandboxPolicy.trim(),
      if (clearEffort)
        'effort': null
      else if (effort != null && effort.trim().isNotEmpty)
        'effort': effort.trim(),
    });
    return AskResult.fromJson(data);
  }

  @override
  Future<void> stopTicket({required String ticketId, String? reason}) async {
    await call('stop', {
      'ticketId': ticketId,
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
    });
  }

  @override
  Future<List<TicketInput>> updateQueuedInput({
    required String ticketId,
    required String inputId,
    required String text,
  }) async {
    final data = await call('inputs/update', {
      'ticketId': ticketId,
      'inputId': inputId,
      'text': text,
    });
    return (data['inputs'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(TicketInput.fromJson)
        .toList();
  }

  @override
  Future<List<TicketInput>> cancelQueuedInput({
    required String ticketId,
    required String inputId,
  }) async {
    final data = await call('inputs/cancel', {
      'ticketId': ticketId,
      'inputId': inputId,
    });
    return (data['inputs'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(TicketInput.fromJson)
        .toList();
  }

  @override
  Future<List<TicketInput>> interruptAndRedirectTicket({
    required String ticketId,
    String? reason,
  }) async {
    final data = await call('inputs/redirect', {
      'ticketId': ticketId,
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
    });
    return (data['inputs'] as List<dynamic>? ?? const [])
        .whereType<Map<String, dynamic>>()
        .map(TicketInput.fromJson)
        .toList();
  }

  @override
  Future<void> retryTicket({
    required String ticketId,
    bool fresh = false,
    String? profile,
  }) async {
    await call('retry', {
      'ticketId': ticketId,
      if (fresh) 'fresh': true,
      if (profile != null && profile.trim().isNotEmpty)
        'profile': profile.trim(),
    });
  }

  @override
  Future<void> closeTicket({required String ticketId, String? reason}) async {
    await call('close', {
      'ticketId': ticketId,
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
    });
  }

  @override
  Future<void> archiveTicket({required String ticketId, String? reason}) async {
    await call('archive', {
      'ticketId': ticketId,
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
    });
  }

  @override
  Future<void> unarchiveTicket({required String ticketId}) async {
    await call('unarchive', {'ticketId': ticketId});
  }

  @override
  Future<TicketCheckpointsSnapshot> ticketCheckpoints(String ticketId) async {
    final json = await call('tickets/checkpoints', {'ticketId': ticketId});
    return TicketCheckpointsSnapshot.fromJson(json);
  }

  @override
  Future<TicketCheckpointDiff> ticketCheckpointDiff({
    required String ticketId,
    required String checkpointId,
  }) async {
    final json = await call('tickets/checkpoint-diff', {
      'ticketId': ticketId,
      'checkpointId': checkpointId,
    });
    return TicketCheckpointDiff.fromJson(json);
  }

  @override
  Future<TicketRewindResult> rewindTicket({
    required String ticketId,
    String? checkpointId,
  }) async {
    final json = await call('tickets/rewind', {
      'ticketId': ticketId,
      if (checkpointId != null && checkpointId.trim().isNotEmpty)
        'checkpointId': checkpointId.trim(),
    });
    return TicketRewindResult.fromJson(json);
  }

  @override
  Future<TicketBranchResult> branchTicket({
    required String ticketId,
    String? checkpointId,
    String? name,
    String? prompt,
  }) async {
    final json = await call('tickets/branch', {
      'ticketId': ticketId,
      if (checkpointId != null && checkpointId.trim().isNotEmpty)
        'checkpointId': checkpointId.trim(),
      if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      if (prompt != null && prompt.trim().isNotEmpty) 'prompt': prompt.trim(),
    });
    return TicketBranchResult.fromJson(json);
  }

  @override
  Future<TicketTodosSnapshot> ticketTodos(String ticketId) async {
    final json = await call('tickets/todos', {'ticketId': ticketId});
    return TicketTodosSnapshot.fromJson(json);
  }

  @override
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> createTicketTodo({
    required String ticketId,
    required String content,
    String? status,
  }) async {
    final json = await call('tickets/todos/create', {
      'ticketId': ticketId,
      'content': content,
      if (status != null && status.trim().isNotEmpty) 'status': status.trim(),
    });
    final list = json['todos'] as List<dynamic>? ?? const [];
    return (
      item: TicketTodoItem.fromJson(
        json['todo'] as Map<String, dynamic>? ?? const {},
      ),
      todos: list
          .whereType<Map<String, dynamic>>()
          .map(TicketTodoItem.fromJson)
          .toList(),
    );
  }

  @override
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> updateTicketTodo({
    required String ticketId,
    required String id,
    String? content,
    String? status,
  }) async {
    final json = await call('tickets/todos/update', {
      'ticketId': ticketId,
      'id': id,
      'content': ?content,
      if (status != null && status.trim().isNotEmpty) 'status': status.trim(),
    });
    final list = json['todos'] as List<dynamic>? ?? const [];
    return (
      item: TicketTodoItem.fromJson(
        json['todo'] as Map<String, dynamic>? ?? const {},
      ),
      todos: list
          .whereType<Map<String, dynamic>>()
          .map(TicketTodoItem.fromJson)
          .toList(),
    );
  }

  @override
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> toggleTicketTodo({
    required String ticketId,
    required String id,
  }) async {
    final json = await call('tickets/todos/toggle', {
      'ticketId': ticketId,
      'id': id,
    });
    final list = json['todos'] as List<dynamic>? ?? const [];
    return (
      item: TicketTodoItem.fromJson(
        json['todo'] as Map<String, dynamic>? ?? const {},
      ),
      todos: list
          .whereType<Map<String, dynamic>>()
          .map(TicketTodoItem.fromJson)
          .toList(),
    );
  }

  @override
  Future<List<TicketTodoItem>> deleteTicketTodo({
    required String ticketId,
    required String id,
  }) async {
    final json = await call('tickets/todos/delete', {
      'ticketId': ticketId,
      'id': id,
    });
    final list = json['todos'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(TicketTodoItem.fromJson)
        .toList();
  }

  @override
  Future<void> addFeedback({
    required String ref,
    required String label,
    String? note,
  }) async {
    await call('feedback', {
      'ref': ref,
      'label': label,
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
    });
  }

  @override
  Future<List<TraceEntryView>> trace(String ref, {int? sinceSeq}) async {
    final data = await call('trace', {'ref': ref, 'sinceSeq': ?sinceSeq});
    final list = data['entries'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(TraceEntryView.fromJson)
        .toList();
  }

  @override
  Future<WhyExplanation> why(String ref) async {
    final data = await call('why', {'ref': ref});
    return WhyExplanation.fromJson(data);
  }

  @override
  Future<TraceEntryView> runArchive(String assignmentId) async {
    final data = await call('run', {'assignmentId': assignmentId});
    return TraceEntryView.fromJson(data);
  }

  @override
  Future<RunStreamChunk> runStream(
    String assignmentId, {
    int offset = 0,
    int stderrOffset = 0,
    int? maxBytes,
    int? maxLines,
  }) async {
    final data = await call('run/stream', {
      'assignmentId': assignmentId,
      'offset': offset,
      'stderrOffset': stderrOffset,
      'maxBytes': ?maxBytes,
      'maxLines': ?maxLines,
    });
    return RunStreamChunk.fromJson(data);
  }

  @override
  Future<SessionContextView> fetchContext({String target = 'main'}) async {
    final data = await call('context', {'target': target});
    final ctx = data['context'];
    if (ctx is Map<String, dynamic>) {
      return SessionContextView.fromJson(ctx);
    }
    return SessionContextView.fromJson(data);
  }

  @override
  Future<SessionContextView?> compactMainSession({String? instructions}) async {
    final trimmed = instructions?.trim();
    final data = await call('main-session/compact', {
      if (trimmed != null && trimmed.isNotEmpty) 'instructions': trimmed,
    });
    final ctx = data['context'];
    if (ctx is Map<String, dynamic>) {
      return SessionContextView.fromJson(ctx);
    }
    return null;
  }

  @override
  Future<void> setSnooze({
    required String targetKind,
    required String targetId,
    int? snoozedUntil,
  }) async {
    await call('snooze', {
      'targetKind': targetKind,
      'targetId': targetId,
      'snoozedUntil': snoozedUntil,
    });
  }

  @override
  Future<List<DeliverableView>> deliverables({
    String? ticketId,
    int? planId,
    String? project,
    String? query,
    int? limit,
    bool? includeBody,
    int? reportId,
  }) async {
    final trimmedProject = project?.trim();
    final trimmedQuery = query?.trim();
    final data = await call('deliverables', {
      if (ticketId != null && ticketId.trim().isNotEmpty) 'ticketId': ticketId,
      'planId': ?planId,
      if (trimmedProject != null && trimmedProject.isNotEmpty)
        'project': trimmedProject,
      if (trimmedQuery != null && trimmedQuery.isNotEmpty)
        'query': trimmedQuery,
      'limit': ?limit,
      'includeBody': ?includeBody,
      'reportId': ?reportId,
    });
    final list = data['deliverables'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(DeliverableView.fromJson)
        .toList();
  }

  @override
  Future<({int autoArchiveDays, String controlConfirmMode, bool configurable})>
  hubSettings() async {
    final data = await call('settings');
    return (
      autoArchiveDays: (data['autoArchiveDays'] as num?)?.toInt() ?? 7,
      controlConfirmMode: data['controlConfirmMode'] as String? ?? 'tiered',
      configurable: data['configurable'] as bool? ?? false,
    );
  }

  @override
  Future<({int autoArchiveDays, String controlConfirmMode})> saveHubSettings({
    int? autoArchiveDays,
    String? controlConfirmMode,
  }) async {
    final data = await call('settings/save', {
      'autoArchiveDays': ?autoArchiveDays,
      'controlConfirmMode': ?controlConfirmMode,
    });
    return (
      autoArchiveDays:
          (data['autoArchiveDays'] as num?)?.toInt() ?? autoArchiveDays ?? 7,
      controlConfirmMode:
          data['controlConfirmMode'] as String? ??
          controlConfirmMode ??
          'tiered',
    );
  }

  @override
  Future<ControlProposalCardMeta> confirmProposal(String proposalId) async {
    final data = await call('proposals/confirm', {'proposalId': proposalId});
    final raw = data['proposal'];
    if (raw is Map<String, dynamic>) {
      return ControlProposalCardMeta.fromJson(raw);
    }
    return ControlProposalCardMeta(
      proposalId: proposalId,
      domain: '',
      action: '',
      riskLevel: 'L2',
      status: 'applied',
      summary: '',
    );
  }

  @override
  Future<ControlProposalCardMeta> cancelProposal(String proposalId) async {
    final data = await call('proposals/cancel', {'proposalId': proposalId});
    final raw = data['proposal'];
    if (raw is Map<String, dynamic>) {
      return ControlProposalCardMeta.fromJson(raw);
    }
    return ControlProposalCardMeta(
      proposalId: proposalId,
      domain: '',
      action: '',
      riskLevel: 'L2',
      status: 'rejected',
      summary: '',
    );
  }

  @override
  Future<QuestionCardMeta> answerQuestion({
    required String questionId,
    required List<QuestionAnswerMeta> answers,
    QuestionRememberOption? remember,
  }) async {
    final data = await call('questions/answer', {
      'questionId': questionId,
      'answers': [for (final a in answers) a.toJson()],
      if (remember != null) 'remember': remember.toJson(),
    });
    final raw = data['question'];
    if (raw is Map<String, dynamic>) {
      return QuestionCardMeta.fromJson(raw);
    }
    return QuestionCardMeta(
      questionId: questionId,
      callerKind: 'router',
      questions: const [],
      status: 'answered',
      answers: answers,
    );
  }

  @override
  Future<QuestionCardMeta> dismissQuestion(String questionId) async {
    final data = await call('questions/dismiss', {'questionId': questionId});
    final raw = data['question'];
    if (raw is Map<String, dynamic>) {
      return QuestionCardMeta.fromJson(raw);
    }
    return QuestionCardMeta(
      questionId: questionId,
      callerKind: 'router',
      questions: const [],
      status: 'dismissed',
    );
  }

  @override
  Future<List<QuestionCardMeta>> questions({String status = 'pending'}) async {
    final data = await call('questions', {'status': status});
    final list = data['questions'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(QuestionCardMeta.fromJson)
        .toList();
  }

  @override
  Future<({List<CronJobView> jobs, bool configurable})> cronJobs() async {
    final data = await call('cron');
    final list = data['jobs'] as List<dynamic>? ?? const [];
    return (
      jobs: list
          .whereType<Map<String, dynamic>>()
          .map(CronJobView.fromJson)
          .toList(),
      configurable: data['configurable'] as bool? ?? false,
    );
  }

  @override
  Future<GovernanceSummaryView> governanceSummary() async {
    final data = await call('governance/summary');
    return GovernanceSummaryView.fromJson(data);
  }

  @override
  Future<List<CronJobView>> saveCronJob(
    CronJobView job, {
    String? renameFrom,
  }) async {
    final data = await call('cron/save', {
      'job': job.toJson(),
      if (renameFrom != null && renameFrom.trim().isNotEmpty)
        'renameFrom': renameFrom.trim(),
    });
    final list = data['jobs'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(CronJobView.fromJson)
        .toList();
  }

  @override
  Future<List<CronJobView>> deleteCronJob(String job) async {
    final data = await call('cron/delete', {'job': job});
    final list = data['jobs'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(CronJobView.fromJson)
        .toList();
  }

  @override
  Future<({String triggerId, String job})> runCronJobNow(String job) async {
    final data = await call('cron/run-now', {'job': job});
    return (
      triggerId: data['triggerId'] as String? ?? '',
      job: data['job'] as String? ?? job,
    );
  }

  @override
  Future<({List<HookConfigView> hooks, bool configurable})> hooks({
    String? projectId,
    String? project,
  }) async {
    final data = await call('hooks', {
      if (projectId != null && projectId.trim().isNotEmpty)
        'projectId': projectId.trim(),
      if (project != null && project.trim().isNotEmpty)
        'project': project.trim(),
    });
    final list = data['hooks'] as List<dynamic>? ?? const [];
    return (
      hooks: list
          .whereType<Map<String, dynamic>>()
          .map(HookConfigView.fromJson)
          .toList(),
      configurable: data['configurable'] as bool? ?? false,
    );
  }

  @override
  Future<List<HookConfigView>> saveHook(
    HookConfigView hook, {
    String? renameFrom,
  }) async {
    final data = await call('hooks/save', {
      'hook': hook.toJson(),
      if (renameFrom != null && renameFrom.trim().isNotEmpty)
        'renameFrom': renameFrom.trim(),
    });
    final list = data['hooks'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(HookConfigView.fromJson)
        .toList();
  }

  @override
  Future<List<HookConfigView>> deleteHook(String id) async {
    final data = await call('hooks/delete', {'id': id});
    final list = data['hooks'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(HookConfigView.fromJson)
        .toList();
  }

  @override
  Future<List<HookRunView>> hookRuns({
    int? planId,
    String? hookId,
    String? projectId,
    String? status,
    int? limit,
  }) async {
    final data = await call('hooks/runs', {
      'planId': ?planId,
      if (hookId != null && hookId.trim().isNotEmpty) 'hookId': hookId.trim(),
      if (projectId != null && projectId.trim().isNotEmpty)
        'projectId': projectId.trim(),
      if (status != null && status.trim().isNotEmpty) 'status': status.trim(),
      'limit': ?limit,
    });
    final list = data['runs'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(HookRunView.fromJson)
        .toList();
  }

  @override
  Future<HookRunLogView> hookRunLog(String runId, {int? tailBytes}) async {
    final data = await call('hooks/run-log', {
      'runId': runId,
      'tailBytes': ?tailBytes,
    });
    return HookRunLogView.fromJson(data);
  }

  @override
  Future<HookRunView> retryHookRun(String runId) async {
    final data = await call('hooks/retry', {'runId': runId});
    return HookRunView.fromJson(
      data['run'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<HookTestResultView> testHook({
    String? id,
    HookConfigView? hook,
    String? event,
  }) async {
    final data = await call('hooks/test', {
      if (id != null && id.trim().isNotEmpty) 'id': id.trim(),
      if (hook != null) 'hook': hook.toJson(),
      if (event != null && event.trim().isNotEmpty) 'event': event.trim(),
    });
    final raw = data['result'];
    return HookTestResultView.fromJson(
      raw is Map<String, dynamic> ? raw : data,
    );
  }

  @override
  Future<({List<ResolvedPlanHookView> hooks})> savePlanHook({
    required Object planRef,
    required String hookId,
    required String kind,
    String? baseHookId,
    String? name,
    bool? enabled,
    List<String>? on,
    int? priority,
    String? command,
    String? cwd,
    int? timeoutMs,
    String? visibility,
    Map<String, String>? vars,
  }) async {
    final data = await call('plans/hooks/save', {
      ..._planRefBody(planRef),
      'hookId': hookId,
      'kind': kind,
      'baseHookId': ?baseHookId,
      'name': ?name,
      'enabled': ?enabled,
      'on': ?on,
      'priority': ?priority,
      'command': ?command,
      'cwd': ?cwd,
      'timeoutMs': ?timeoutMs,
      'visibility': ?visibility,
      'vars': ?vars,
    });
    final list = data['hooks'] as List<dynamic>? ?? const [];
    return (
      hooks: list
          .whereType<Map<String, dynamic>>()
          .map(ResolvedPlanHookView.fromJson)
          .toList(),
    );
  }

  @override
  Future<({bool deleted, List<ResolvedPlanHookView> hooks})> deletePlanHook({
    required Object planRef,
    required String hookId,
  }) async {
    final data = await call('plans/hooks/delete', {
      ..._planRefBody(planRef),
      'hookId': hookId,
    });
    final list = data['hooks'] as List<dynamic>? ?? const [];
    return (
      deleted: data['deleted'] as bool? ?? false,
      hooks: list
          .whereType<Map<String, dynamic>>()
          .map(ResolvedPlanHookView.fromJson)
          .toList(),
    );
  }

  @override
  Future<({PlanTargetView target, List<PlanTargetView> targets})>
  savePlanTarget({
    required Object planRef,
    required String key,
    required String path,
    String kind = 'workspace',
    String? note,
  }) async {
    final data = await call('plans/targets/save', {
      ..._planRefBody(planRef),
      'key': key,
      'path': path,
      'kind': kind,
      if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
    });
    final list = data['targets'] as List<dynamic>? ?? const [];
    return (
      target: PlanTargetView.fromJson(
        data['target'] as Map<String, dynamic>? ?? const {},
      ),
      targets: list
          .whereType<Map<String, dynamic>>()
          .map(PlanTargetView.fromJson)
          .toList(),
    );
  }

  @override
  Future<({bool removed, List<PlanTargetView> targets})> deletePlanTarget({
    required Object planRef,
    required String key,
  }) async {
    final data = await call('plans/targets/delete', {
      ..._planRefBody(planRef),
      'key': key,
    });
    final list = data['targets'] as List<dynamic>? ?? const [];
    return (
      removed: data['removed'] as bool? ?? false,
      targets: list
          .whereType<Map<String, dynamic>>()
          .map(PlanTargetView.fromJson)
          .toList(),
    );
  }

  @override
  Future<({List<LocalSkillSummaryView> skills, bool reloadable})>
  skills() async {
    final data = await call('skills');
    final list = data['skills'] as List<dynamic>? ?? const [];
    return (
      skills: list
          .whereType<Map<String, dynamic>>()
          .map(LocalSkillSummaryView.fromJson)
          .toList(),
      reloadable: data['reloadable'] as bool? ?? false,
    );
  }

  @override
  Future<SkillFileView> readSkillFile({
    required String name,
    required String path,
  }) async {
    final data = await call('skills/file', {'name': name, 'path': path});
    final file = data['file'];
    if (file is Map<String, dynamic>) return SkillFileView.fromJson(file);
    return SkillFileView(name: name, path: path, content: '');
  }

  @override
  Future<List<LocalSkillSummaryView>> reloadSkills() async {
    final data = await call('skills/reload', const {});
    final list = data['skills'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(LocalSkillSummaryView.fromJson)
        .toList();
  }

  @override
  Future<List<RuntimeProbeView>> probeRuntimes() async {
    final data = await call('runtimes/probe');
    final list = data['runtimes'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(RuntimeProbeView.fromJson)
        .toList();
  }

  @override
  Future<List<FleetProfileView>> profiles({String? nodeId}) async {
    final data = await call('profiles', {'nodeId': ?nodeId});
    final list = data['profiles'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(FleetProfileView.fromJson)
        .toList();
  }

  @override
  Future<List<DecisionLogEntryView>> decisionLog({
    String? scope,
    String? topic,
  }) async {
    final data = await call('decision-log', {
      if (scope != null && scope.trim().isNotEmpty) 'scope': scope.trim(),
      if (topic != null && topic.trim().isNotEmpty) 'topic': topic.trim(),
    });
    final list = data['entries'] as List<dynamic>? ?? const [];
    return list
        .whereType<Map<String, dynamic>>()
        .map(DecisionLogEntryView.fromJson)
        .toList();
  }

  @override
  Future<DecisionLogEntryView> addDecisionLog({
    required String kind,
    required String topic,
    required String quote,
    String? scope,
    String? ticketId,
  }) async {
    final data = await call('decision-log/add', {
      'kind': kind,
      'topic': topic.trim(),
      'quote': quote.trim(),
      if (scope != null && scope.trim().isNotEmpty) 'scope': scope.trim(),
      if (ticketId != null && ticketId.trim().isNotEmpty)
        'ticketId': ticketId.trim(),
    });
    return DecisionLogEntryView.fromJson(
      data['entry'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<DecisionLogEntryView> updateDecisionLog({
    required int id,
    String? kind,
    String? topic,
    String? quote,
    String? scope,
  }) async {
    final data = await call('decision-log/update', {
      'id': id,
      if (kind != null && kind.trim().isNotEmpty) 'kind': kind.trim(),
      if (topic != null && topic.trim().isNotEmpty) 'topic': topic.trim(),
      if (quote != null && quote.trim().isNotEmpty) 'quote': quote.trim(),
      if (scope != null) 'scope': scope.trim(),
    });
    return DecisionLogEntryView.fromJson(
      data['entry'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<void> deleteDecisionLog(int id) async {
    await call('decision-log/delete', {'id': id});
  }

  @override
  Future<MemoriesResponse> memories({
    String? scopeKind,
    String? scopeId,
    String? horizon,
    String? trust,
    String? status,
    String? keyPrefix,
    String? query,
    bool pendingPromotionOnly = false,
    bool includeArchived = false,
    bool includeContent = true,
    int? limit,
  }) async {
    final data = await call('memories', {
      if (scopeKind != null && scopeKind.trim().isNotEmpty)
        'scopeKind': scopeKind.trim(),
      if (scopeId != null && scopeId.trim().isNotEmpty)
        'scopeId': scopeId.trim(),
      if (horizon != null && horizon.trim().isNotEmpty)
        'horizon': horizon.trim(),
      if (trust != null && trust.trim().isNotEmpty) 'trust': trust.trim(),
      if (status != null && status.trim().isNotEmpty) 'status': status.trim(),
      if (keyPrefix != null && keyPrefix.trim().isNotEmpty)
        'keyPrefix': keyPrefix.trim(),
      if (query != null && query.trim().isNotEmpty) 'query': query.trim(),
      if (pendingPromotionOnly) 'pendingPromotionOnly': true,
      if (includeArchived) 'includeArchived': true,
      if (!includeContent) 'includeContent': false,
      'limit': ?limit,
    });
    final rawMemories = data['memories'] as List<dynamic>? ?? const [];
    final rawKeys = data['standardKeys'] as List<dynamic>? ?? const [];
    return MemoriesResponse(
      memories: rawMemories
          .whereType<Map<String, dynamic>>()
          .map(MemoryEntryView.fromJson)
          .toList(),
      standardKeys: rawKeys
          .whereType<Map<String, dynamic>>()
          .map(MemoryStandardKeyInfo.fromJson)
          .toList(),
    );
  }

  @override
  Future<MemoryEntryView> memoryDetail(int id) async {
    final data = await call('memories/detail', {'id': id});
    final raw = data['memory'];
    if (raw is! Map<String, dynamic>) {
      throw const SuperAgentApiException(
        500,
        'invalid memories/detail response',
      );
    }
    return MemoryEntryView.fromJson(raw);
  }

  @override
  Future<MemoryEntryView> saveMemory({
    int? id,
    String? horizon,
    required String scopeKind,
    String? scopeId,
    String? trust,
    required String key,
    required String abstractText,
    String? content,
  }) async {
    final data = await call('memories/save', {
      'id': ?id,
      if (horizon != null && horizon.trim().isNotEmpty)
        'horizon': horizon.trim(),
      'scopeKind': scopeKind.trim(),
      if (scopeId != null) 'scopeId': scopeId.trim(),
      if (trust != null && trust.trim().isNotEmpty) 'trust': trust.trim(),
      'key': key.trim(),
      'abstract': abstractText.trim(),
      'content': ?content,
    });
    return MemoryEntryView.fromJson(
      data['memory'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<void> deleteMemory(int id) async {
    await call('memories/delete', {'id': id});
  }

  @override
  Future<({MemoryEntryView source, MemoryEntryView promoted})> promoteMemory({
    required int id,
    String? scopeKind,
    String? scopeId,
    String? key,
    String? abstractText,
    String? content,
  }) async {
    final data = await call('memories/promote', {
      'id': id,
      if (scopeKind != null && scopeKind.trim().isNotEmpty)
        'scopeKind': scopeKind.trim(),
      if (scopeId != null) 'scopeId': scopeId.trim(),
      if (key != null && key.trim().isNotEmpty) 'key': key.trim(),
      if (abstractText != null && abstractText.trim().isNotEmpty)
        'abstract': abstractText.trim(),
      'content': ?content,
    });
    return (
      source: MemoryEntryView.fromJson(
        data['source'] as Map<String, dynamic>? ?? const {},
      ),
      promoted: MemoryEntryView.fromJson(
        data['promoted'] as Map<String, dynamic>? ?? const {},
      ),
    );
  }

  @override
  Future<MemoryEntryView> dismissMemoryPromotion(int id) async {
    final data = await call('memories/dismiss-promotion', {'id': id});
    return MemoryEntryView.fromJson(
      data['memory'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<void> retryHealthItem({required String kind, required int id}) async {
    await call('health/retry', {'kind': kind, 'id': id});
  }

  @override
  Future<void> dismissHealthItem({
    required String kind,
    required int id,
  }) async {
    await call('health/dismiss', {'kind': kind, 'id': id});
  }

  @override
  Future<UsageSummaryView> usage({String? ticketId}) async {
    final data = await call('usage', {
      if (ticketId != null && ticketId.trim().isNotEmpty)
        'ticketId': ticketId.trim(),
    });
    return UsageSummaryView.fromJson(data);
  }

  @override
  Future<DebugDoctorView> debugDoctor() async {
    final data = await call('debug/doctor');
    return DebugDoctorView.fromJson(data);
  }

  @override
  Future<DebugQueuesView> debugQueues({
    String queue = 'all',
    String state = 'all',
    int limit = 30,
  }) async {
    final data = await call('debug/queues', {
      'queue': queue,
      'state': state,
      'limit': limit,
    });
    return DebugQueuesView.fromJson(data);
  }

  @override
  Future<DebugJournalView> debugJournal({
    String? kindPrefix,
    String? ticketId,
    int limit = 40,
  }) async {
    final data = await call('debug/journal', {
      if (kindPrefix != null && kindPrefix.trim().isNotEmpty)
        'kindPrefix': kindPrefix.trim(),
      if (ticketId != null && ticketId.trim().isNotEmpty)
        'ticketId': ticketId.trim(),
      'limit': limit,
    });
    return DebugJournalView.fromJson(data);
  }

  @override
  Future<DebugBundleView> debugBundle({
    String scope = 'hub',
    String? ref,
    String format = 'markdown',
  }) async {
    final data = await call('debug/bundle', {
      'scope': scope,
      if (ref != null && ref.trim().isNotEmpty) 'ref': ref.trim(),
      'format': format,
    });
    return DebugBundleView.fromJson(data);
  }

  @override
  Future<void> setPaused({required bool pause, String? reason}) async {
    await call(
      pause ? 'pause' : 'resume',
      pause && reason != null && reason.trim().isNotEmpty
          ? {'reason': reason.trim()}
          : const {},
    );
  }

  Map<String, dynamic> _planRefBody(Object planRef) =>
      planRef is int ? {'planId': planRef} : {'slug': planRef.toString()};

  @override
  Future<List<PlanSummary>> plans({
    String? project,
    String? status,
    bool includeArchived = false,
  }) async {
    final data = await call('plans', {
      if (project != null && project.trim().isNotEmpty)
        'project': project.trim(),
      if (status != null && status.trim().isNotEmpty) 'status': status.trim(),
      if (includeArchived) 'includeArchived': true,
    });
    final raw = data['plans'] as List<dynamic>? ?? const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(PlanSummary.fromJson)
        .toList();
  }

  @override
  Future<PlanDetailView> planDetail(
    Object planRef, {
    bool includeArtifactBodies = false,
  }) async {
    final data = await call('plans/detail', {
      ..._planRefBody(planRef),
      'includeArtifactBodies': includeArtifactBodies,
    });
    return PlanDetailView.fromJson(
      data['plan'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<PlanDetailView> createPlan({
    required String title,
    String? slug,
    String? summary,
    String? bodyMarkdown,
    String? project,
    String? orchestratorRoleId,
    String? orchestratorRole,
    bool syncToProjectFile = false,
    List<PlanStepInput>? steps,
  }) async {
    final data = await call('plans/create', {
      'title': title.trim(),
      if (slug != null && slug.trim().isNotEmpty) 'slug': slug.trim(),
      'summary': ?summary,
      'bodyMarkdown': ?bodyMarkdown,
      if (project != null && project.trim().isNotEmpty)
        'project': project.trim(),
      if (orchestratorRoleId != null && orchestratorRoleId.trim().isNotEmpty)
        'orchestratorRoleId': orchestratorRoleId.trim(),
      if (orchestratorRole != null && orchestratorRole.trim().isNotEmpty)
        'orchestratorRole': orchestratorRole.trim(),
      if (syncToProjectFile) 'syncToProjectFile': true,
      if (steps != null) 'steps': steps.map((s) => s.toJson()).toList(),
    });
    return PlanDetailView.fromJson(
      data['plan'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<PlanDetailView> updatePlan(
    Object planRef, {
    String? title,
    String? slug,
    String? summary,
    String? bodyMarkdown,
    String? project,
    bool clearProject = false,
    String? orchestratorRoleId,
    String? orchestratorRole,
    bool clearOrchestratorRole = false,
    bool? syncToProjectFile,
    List<PlanStepInput>? steps,
  }) async {
    final data = await call('plans/update', {
      ..._planRefBody(planRef),
      'title': ?title,
      'slug': ?slug,
      'summary': ?summary,
      'bodyMarkdown': ?bodyMarkdown,
      if (clearProject) 'project': null else 'project': ?project,
      if (clearOrchestratorRole) ...{
        'orchestratorRoleId': null,
        'orchestratorRole': null,
      } else ...{
        if (orchestratorRoleId != null && orchestratorRoleId.trim().isNotEmpty)
          'orchestratorRoleId': orchestratorRoleId.trim(),
        if (orchestratorRole != null && orchestratorRole.trim().isNotEmpty)
          'orchestratorRole': orchestratorRole.trim(),
      },
      'syncToProjectFile': ?syncToProjectFile,
      if (steps != null) 'steps': steps.map((s) => s.toJson()).toList(),
    });
    return PlanDetailView.fromJson(
      data['plan'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<PlanExecuteResult> executePlan(
    Object planRef, {
    String mode = 'auto',
    List<String>? stepKeys,
    Map<String, String>? roleOverrides,
  }) async {
    final data = await call('plans/execute', {
      ..._planRefBody(planRef),
      'mode': mode,
      if (stepKeys != null && stepKeys.isNotEmpty) 'stepKeys': stepKeys,
      if (roleOverrides != null && roleOverrides.isNotEmpty)
        'roleOverrides': roleOverrides,
    });
    return PlanExecuteResult.fromJson(data);
  }

  @override
  Future<({PlanDetailView plan, List<String> startedTicketIds})>
  startPlanBacklog(Object planRef, {List<String>? ticketIds}) async {
    final data = await call('plans/start-backlog', {
      ..._planRefBody(planRef),
      if (ticketIds != null && ticketIds.isNotEmpty) 'ticketIds': ticketIds,
    });
    return (
      plan: PlanDetailView.fromJson(
        data['plan'] as Map<String, dynamic>? ?? const {},
      ),
      startedTicketIds: (data['startedTicketIds'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }

  @override
  Future<PlanDetailView> acceptPlan(
    Object planRef, {
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  }) async {
    final data = await call('plans/accept', {
      ..._planRefBody(planRef),
      if (skipHookIds != null && skipHookIds.isNotEmpty)
        'skipHookIds': skipHookIds,
      if (approvedPlanHookIds != null && approvedPlanHookIds.isNotEmpty)
        'approvedPlanHookIds': approvedPlanHookIds,
    });
    return PlanDetailView.fromJson(
      data['plan'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<PlanDetailView> cancelPlan(
    Object planRef, {
    bool stopRunningTickets = false,
    String? reason,
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  }) async {
    final data = await call('plans/cancel', {
      ..._planRefBody(planRef),
      if (stopRunningTickets) 'stopRunningTickets': true,
      if (reason != null && reason.trim().isNotEmpty) 'reason': reason.trim(),
      if (skipHookIds != null && skipHookIds.isNotEmpty)
        'skipHookIds': skipHookIds,
      if (approvedPlanHookIds != null && approvedPlanHookIds.isNotEmpty)
        'approvedPlanHookIds': approvedPlanHookIds,
    });
    return PlanDetailView.fromJson(
      data['plan'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<PlanDetailView> archivePlan(Object planRef) async {
    final data = await call('plans/archive', _planRefBody(planRef));
    return PlanDetailView.fromJson(
      data['plan'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<PlanDetailView> unarchivePlan(Object planRef) async {
    final data = await call('plans/unarchive', _planRefBody(planRef));
    return PlanDetailView.fromJson(
      data['plan'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<void> deletePlan(Object planRef) async {
    await call('plans/delete', _planRefBody(planRef));
  }

  @override
  Future<PlanExportResult> exportPlan(
    Object planRef, {
    bool writeToProject = false,
  }) async {
    final data = await call('plans/export', {
      ..._planRefBody(planRef),
      if (writeToProject) 'writeToProject': true,
    });
    return PlanExportResult.fromJson(
      data['export'] as Map<String, dynamic>? ?? const {},
    );
  }

  @override
  Future<TranscriptExportResult> exportConversation({
    String? to,
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  }) async {
    final data = await call('conversation/export', {
      if (to != null && to.trim().isNotEmpty) 'to': to.trim(),
      'includeTimestamps': includeTimestamps,
      'includeToolSummaries': includeToolSummaries,
    });
    return TranscriptExportResult.fromJson(data);
  }

  @override
  Future<TranscriptExportResult> exportTicket(
    String ticketId, {
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  }) async {
    final data = await call('tickets/export', {
      'ticketId': ticketId,
      'includeTimestamps': includeTimestamps,
      'includeToolSummaries': includeToolSummaries,
    });
    return TranscriptExportResult.fromJson(data);
  }

  @override
  Future<({int planId, String sessionId, int messageId})> sendPlanMessage({
    required Object planRef,
    required String text,
    String? requestId,
    int? replyToId,
    List<ImageAttachmentView> images = const [],
  }) async {
    final data = await call('plans/message', {
      ..._planRefBody(planRef),
      'text': text,
      if (requestId != null && requestId.trim().isNotEmpty)
        'requestId': requestId.trim(),
      if (replyToId != null && replyToId > 0) 'replyToId': replyToId,
      if (images.isNotEmpty) 'images': images.map((i) => i.toJson()).toList(),
    });
    return (
      planId: (data['planId'] as num?)?.toInt() ?? 0,
      sessionId: data['sessionId'] as String? ?? '',
      messageId: (data['messageId'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<List<PlanActivityEntry>> listPlanActivity(
    Object planRef, {
    int after = 0,
  }) async {
    final data = await call('plans/activity', {
      ..._planRefBody(planRef),
      if (after > 0) 'after': after,
    });
    final raw = data['items'] as List<dynamic>? ?? const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(PlanActivityEntry.fromJson)
        .toList();
  }

  @override
  Future<
    ({
      List<IntegrationView> integrations,
      List<IntegrationDriverView> drivers,
      List<InstalledPluginView> plugins,
      bool configurable,
    })
  >
  integrations() async {
    final data = await call('integrations');
    final rawList = data['integrations'] as List<dynamic>? ?? const [];
    final rawDrivers = data['drivers'] as List<dynamic>? ?? const [];
    final rawPlugins = data['plugins'] as List<dynamic>? ?? const [];
    return (
      integrations: rawList
          .whereType<Map<String, dynamic>>()
          .map(IntegrationView.fromJson)
          .toList(),
      drivers: rawDrivers
          .whereType<Map<String, dynamic>>()
          .map(IntegrationDriverView.fromJson)
          .toList(),
      plugins: rawPlugins
          .whereType<Map<String, dynamic>>()
          .map(InstalledPluginView.fromJson)
          .toList(),
      configurable: data['configurable'] as bool? ?? false,
    );
  }

  @override
  Future<({IntegrationView integration, List<IntegrationView> integrations})>
  saveIntegration(
    IntegrationView integration, {
    String? renameFrom,
    List<String>? clearSecrets,
  }) async {
    final data = await call('integrations/save', {
      'integration': integration.toSaveJson(),
      if (renameFrom != null && renameFrom.trim().isNotEmpty)
        'renameFrom': renameFrom.trim(),
      if (clearSecrets != null && clearSecrets.isNotEmpty)
        'clearSecrets': clearSecrets,
    });
    final rawList = data['integrations'] as List<dynamic>? ?? const [];
    return (
      integration: IntegrationView.fromJson(
        data['integration'] as Map<String, dynamic>? ?? const {},
      ),
      integrations: rawList
          .whereType<Map<String, dynamic>>()
          .map(IntegrationView.fromJson)
          .toList(),
    );
  }

  @override
  Future<McpJsonImportResultView> importMcpJson({
    required String json,
    bool dryRun = false,
    String conflictMode = 'skip',
    List<String>? selectedIds,
  }) async {
    final data = await call('integrations/import-json', {
      'json': json,
      'dryRun': dryRun,
      'conflictMode': conflictMode,
      'selectedIds': ?selectedIds,
    });
    return McpJsonImportResultView.fromJson(data);
  }

  @override
  Future<List<IntegrationView>> deleteIntegration(
    String id, {
    bool force = false,
  }) async {
    final data = await call('integrations/delete', {
      'id': id,
      if (force) 'force': true,
    });
    final rawList = data['integrations'] as List<dynamic>? ?? const [];
    return rawList
        .whereType<Map<String, dynamic>>()
        .map(IntegrationView.fromJson)
        .toList();
  }

  @override
  Future<IntegrationTestResultView> testIntegration({
    String? id,
    IntegrationView? integration,
    List<String>? clearSecrets,
  }) async {
    final data = await call('integrations/test', {
      if (id != null && id.trim().isNotEmpty) 'id': id.trim(),
      if (integration != null) 'integration': integration.toSaveJson(),
      if (clearSecrets != null && clearSecrets.isNotEmpty)
        'clearSecrets': clearSecrets,
    });
    return IntegrationTestResultView.fromJson(data);
  }

  @override
  Future<Map<String, dynamic>> syncIntegrations({String? id}) async {
    return call('integrations/sync', {
      if (id != null && id.trim().isNotEmpty) 'id': id.trim(),
    });
  }

  @override
  Future<Map<String, dynamic>> previewPluginInstall({
    required String source,
    String? mode,
    String? ref,
  }) {
    return call('plugins/preview', {
      'source': source,
      if (mode != null && mode.trim().isNotEmpty) 'mode': mode.trim(),
      if (ref != null && ref.trim().isNotEmpty) 'ref': ref.trim(),
    });
  }

  @override
  Future<Map<String, dynamic>> installPlugin({
    required String source,
    String? mode,
    String? ref,
    bool force = false,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) {
    return call('plugins/install', {
      'source': source,
      if (mode != null && mode.trim().isNotEmpty) 'mode': mode.trim(),
      if (ref != null && ref.trim().isNotEmpty) 'ref': ref.trim(),
      if (force) 'force': true,
      if (runPrerequisites) 'runPrerequisites': true,
      if (!runSetup) 'runSetup': false,
    });
  }

  @override
  Future<Map<String, dynamic>> setupPlugin({
    required String id,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) {
    return call('plugins/setup', {
      'id': id,
      if (runPrerequisites) 'runPrerequisites': true,
      if (!runSetup) 'runSetup': false,
    });
  }

  @override
  Future<Map<String, dynamic>> updatePlugin({
    required String id,
    String? source,
    String? ref,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) {
    return call('plugins/update', {
      'id': id,
      if (source != null && source.trim().isNotEmpty) 'source': source.trim(),
      if (ref != null && ref.trim().isNotEmpty) 'ref': ref.trim(),
      if (runPrerequisites) 'runPrerequisites': true,
      if (!runSetup) 'runSetup': false,
    });
  }

  @override
  Future<Map<String, dynamic>> removePlugin({
    required String id,
    bool force = false,
  }) {
    return call('plugins/remove', {'id': id, if (force) 'force': true});
  }

  @override
  Future<Map<String, dynamic>> reloadPlugin({required String id}) {
    return call('plugins/reload', {'id': id});
  }

  @override
  Future<Map<String, dynamic>> pluginLogs({
    required String id,
    int? tailBytes,
  }) {
    return call('plugins/logs', {'id': id, 'tailBytes': ?tailBytes});
  }

  @override
  Future<Map<String, dynamic>> beginIntegrationAuth({
    required String id,
    String? mode,
  }) {
    return call('integrations/auth/begin', {
      'id': id,
      if (mode != null && mode.trim().isNotEmpty) 'mode': mode.trim(),
    });
  }

  @override
  Future<Map<String, dynamic>> pollIntegrationAuth({
    required String id,
    required String sessionId,
  }) {
    return call('integrations/auth/poll', {'id': id, 'sessionId': sessionId});
  }

  @override
  Future<Map<String, dynamic>> completeIntegrationAuth({
    required String id,
    required String sessionId,
    String? code,
    String? state,
    Map<String, String>? params,
  }) {
    return call('integrations/auth/complete', {
      'id': id,
      'sessionId': sessionId,
      if (code != null && code.trim().isNotEmpty) 'code': code.trim(),
      if (state != null && state.trim().isNotEmpty) 'state': state.trim(),
      if (params != null && params.isNotEmpty) 'params': params,
    });
  }

  @override
  Future<Map<String, dynamic>> logoutIntegrationAuth({required String id}) {
    return call('integrations/auth/logout', {'id': id});
  }

  @override
  Future<({List<ExternalWatchView> watches, List<ScheduledWakeupView> wakeups})>
  watches({int? planId, String? integrationId}) async {
    final data = await call('watches', {
      'planId': ?planId,
      if (integrationId != null && integrationId.trim().isNotEmpty)
        'integrationId': integrationId.trim(),
    });
    final rawWatches = data['watches'] as List<dynamic>? ?? const [];
    final rawWakeups = data['wakeups'] as List<dynamic>? ?? const [];
    return (
      watches: rawWatches
          .whereType<Map<String, dynamic>>()
          .map(ExternalWatchView.fromJson)
          .toList(),
      wakeups: rawWakeups
          .whereType<Map<String, dynamic>>()
          .map(ScheduledWakeupView.fromJson)
          .toList(),
    );
  }

  @override
  Future<bool> cancelWatch({required String id, String kind = 'watch'}) async {
    final data = await call('watches/cancel', {'id': id, 'kind': kind});
    return data['cancelled'] as bool? ?? false;
  }

  Map<String, dynamic> _previewWorkspaceArgs({
    String? project,
    String? path,
  }) => {
    if (project != null && project.trim().isNotEmpty) 'project': project.trim(),
    if (path != null && path.trim().isNotEmpty) 'path': path.trim(),
  };

  @override
  Future<WorkspacePreviewStateView> previewState({
    String? project,
    String? path,
  }) async {
    final data = await call(
      'preview/state',
      _previewWorkspaceArgs(project: project, path: path),
    );
    return WorkspacePreviewStateView.fromJson(data);
  }

  @override
  Future<PreviewDetectResultView> previewDetect({
    String? project,
    String? path,
  }) async {
    final data = await call(
      'preview/detect',
      _previewWorkspaceArgs(project: project, path: path),
    );
    return PreviewDetectResultView.fromJson(data);
  }

  @override
  Future<WorkspacePreviewStateView> previewSaveConfig({
    String? project,
    String? path,
    required LaunchConfigView config,
    required bool confirmed,
  }) async {
    final data = await call('preview/save-config', {
      ..._previewWorkspaceArgs(project: project, path: path),
      'config': config.toJson(),
      'confirmed': confirmed,
    });
    return WorkspacePreviewStateView.fromJson(data);
  }

  @override
  Future<WorkspacePreviewStateView> previewSetAutoVerify({
    String? project,
    String? path,
    required bool enabled,
  }) async {
    final data = await call('preview/auto-verify', {
      ..._previewWorkspaceArgs(project: project, path: path),
      'enabled': enabled,
    });
    return WorkspacePreviewStateView.fromJson(data);
  }

  @override
  Future<WorkspacePreviewStateView> previewStartServer({
    String? project,
    String? path,
    required String server,
    bool confirmed = false,
  }) async {
    final data = await call('preview/start', {
      ..._previewWorkspaceArgs(project: project, path: path),
      'server': server,
      'confirmed': confirmed,
    });
    return WorkspacePreviewStateView.fromJson(data);
  }

  @override
  Future<WorkspacePreviewStateView> previewStopServer({
    String? project,
    String? path,
    required String server,
  }) async {
    final data = await call('preview/stop', {
      ..._previewWorkspaceArgs(project: project, path: path),
      'server': server,
    });
    return WorkspacePreviewStateView.fromJson(data);
  }

  @override
  Future<WorkspacePreviewStateView> previewRestartServer({
    String? project,
    String? path,
    required String server,
    bool confirmed = false,
  }) async {
    final data = await call('preview/restart', {
      ..._previewWorkspaceArgs(project: project, path: path),
      'server': server,
      'confirmed': confirmed,
    });
    return WorkspacePreviewStateView.fromJson(data);
  }

  @override
  Future<PreviewLogsResultView> previewLogs({
    String? project,
    String? path,
    String? server,
    int? afterSeq,
    int? limit,
  }) async {
    final data = await call('preview/logs', {
      ..._previewWorkspaceArgs(project: project, path: path),
      if (server != null && server.trim().isNotEmpty) 'server': server.trim(),
      'afterSeq': ?afterSeq,
      'limit': ?limit,
    });
    return PreviewLogsResultView.fromJson(data);
  }

  @override
  Future<bool> previewSubscribeLogs({
    String? project,
    String? path,
    String? token,
  }) async {
    if (!isWebSocketConnected) return false;
    try {
      final trimmedToken = token?.trim();
      final data = await _callWs('preview/logs/subscribe', {
        ..._previewWorkspaceArgs(project: project, path: path),
        if (trimmedToken != null && trimmedToken.isNotEmpty)
          'token': trimmedToken,
      });
      return data['subscribed'] == true;
    } on SuperAgentApiException catch (e) {
      if (e.status == 404 || e.status == 501 || e.status == 503) {
        return false;
      }
      rethrow;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> previewUnsubscribeLogs({String? token}) async {
    if (!isWebSocketConnected) return;
    try {
      final trimmedToken = token?.trim();
      await _callWs(
        'preview/logs/unsubscribe',
        trimmedToken != null && trimmedToken.isNotEmpty
            ? {'token': trimmedToken}
            : const {},
      );
    } catch (_) {
      // Non-fatal cleanup.
    }
  }

  @override
  Future<PreviewVerifyResultView> previewVerify({
    String? project,
    String? path,
    String mode = 'screenshot',
    String? server,
    String? url,
    int? viewportWidth,
    int? viewportHeight,
  }) async {
    final data = await call('preview/verify', {
      ..._previewWorkspaceArgs(project: project, path: path),
      'mode': mode,
      if (server != null && server.trim().isNotEmpty) 'server': server.trim(),
      if (url != null && url.trim().isNotEmpty) 'url': url.trim(),
      'viewportWidth': ?viewportWidth,
      'viewportHeight': ?viewportHeight,
    });
    return PreviewVerifyResultView.fromJson(data);
  }

  @override
  Future<void> close() async {
    _closed = true;
    _cancelWsReconnectTimer();
    _resetWs();
    if (!_wsStateController.isClosed) {
      await _wsStateController.close();
    }
    if (!_uiActionsController.isClosed) {
      await _uiActionsController.close();
    }
    if (!_hubChangesController.isClosed) {
      await _hubChangesController.close();
    }
    if (!_previewLogsController.isClosed) {
      await _previewLogsController.close();
    }
    if (!_wsConnectedController.isClosed) {
      await _wsConnectedController.close();
    }
    _http.close();
  }
}
