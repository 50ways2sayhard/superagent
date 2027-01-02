import 'dart:async';
import 'dart:convert';

import 'package:stream_channel/stream_channel.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/protocol/superagent_client.dart';

import 'fake_repositories.dart';

class FakeTransport implements SuperAgentTransport {
  @override
  final String clientSessionId = 'fake-gui-session';
  WebSocketConnectionState _webSocketState = WebSocketConnectionState.connected;
  final StreamController<WebSocketConnectionState> webSocketStatesController =
      StreamController<WebSocketConnectionState>.broadcast();
  final StreamController<bool> webSocketConnectedController =
      StreamController<bool>.broadcast();
  bool shouldFailWebSocketConnect = false;
  int wsConnectCount = 0;

  @override
  bool get isWebSocketConnected =>
      _webSocketState == WebSocketConnectionState.connected;

  set isWebSocketConnected(bool value) {
    setWebSocketState(
      value
          ? WebSocketConnectionState.connected
          : WebSocketConnectionState.disconnected,
    );
  }

  @override
  WebSocketConnectionState get webSocketState => _webSocketState;

  @override
  Stream<WebSocketConnectionState> get webSocketStates =>
      webSocketStatesController.stream;

  @override
  Stream<bool> get webSocketConnectedChanges =>
      webSocketConnectedController.stream;

  void setWebSocketState(WebSocketConnectionState next) {
    if (_webSocketState == next) return;
    final wasConnected = isWebSocketConnected;
    _webSocketState = next;
    if (!webSocketStatesController.isClosed) {
      webSocketStatesController.add(next);
    }
    final nowConnected = isWebSocketConnected;
    if (nowConnected != wasConnected &&
        !webSocketConnectedController.isClosed) {
      webSocketConnectedController.add(nowConnected);
    }
  }

  @override
  Future<void> connectWebSocket() async {
    wsConnectCount += 1;
    if (shouldFailWebSocketConnect) {
      setWebSocketState(WebSocketConnectionState.degraded);
      return;
    }
    setWebSocketState(WebSocketConnectionState.connected);
  }

  final StreamController<UiActionEvent> uiActionsController =
      StreamController<UiActionEvent>.broadcast();
  final StreamController<HubChangeEvent> hubChangesController =
      StreamController<HubChangeEvent>.broadcast();
  final StreamController<PreviewLogStreamEvent> previewLogsController =
      StreamController<PreviewLogStreamEvent>.broadcast();
  bool previewLogStreamingSupported = true;
  Future<bool> Function({String? project, String? path})?
  onPreviewSubscribeLogs;
  String? activePreviewLogSubToken;
  int _previewSubEpoch = 0;
  final List<String?> previewSubscribeTokens = [];
  final List<String?> previewUnsubscribeTokens = [];
  final List<int?> previewLogsAfterSeqs = [];
  Object? previewStateError;
  Object? previewStartError;
  Object? previewDetectError;
  Completer<WorkspacePreviewStateView>? pendingPreviewStateCompleter;

  @override
  Stream<UiActionEvent> get uiActions => uiActionsController.stream;

  @override
  Stream<HubChangeEvent> get hubChanges => hubChangesController.stream;

  @override
  Stream<PreviewLogStreamEvent> get previewLogStream =>
      previewLogsController.stream;

  void emitPreviewLog(String workspaceRoot, PreviewLogEntryView entry) {
    if (!previewLogsController.isClosed) {
      previewLogsController.add(
        PreviewLogStreamEvent(workspaceRoot: workspaceRoot, entry: entry),
      );
    }
  }

  void emitUiAction(UiActionEvent event) {
    if (!uiActionsController.isClosed) {
      uiActionsController.add(event);
    }
  }

  void emitHubChange(
    String kind, {
    String? ticketId,
    int? planId,
    int? memoryId,
    String? questionId,
    String? to,
    TicketActivity? activity,
  }) {
    if (!hubChangesController.isClosed) {
      hubChangesController.add(
        HubChangeEvent(
          kind: kind,
          ticketId: ticketId,
          planId: planId,
          memoryId: memoryId,
          questionId: questionId,
          to: to,
          activity: activity,
        ),
      );
    }
  }

  HubUser user;
  HubStatus currentStatus;
  List<TicketSummary> currentTickets;
  final Map<String, List<TicketMessage>> ticketMessages;
  final Map<String, List<TicketInput>> ticketInputs;
  final Map<String, List<TicketActivity>> ticketActivity;
  final Map<int, List<PlanActivityEntry>> currentPlanActivities = {};
  List<FleetProfileView> currentProfiles;
  List<RoleView> currentRoles;
  String? currentDefaultRole;
  final Map<String, TraceEntryView> runArchives = {};
  final Map<String, RunStreamChunk> runStreams = {};
  RunStreamChunk Function(String assignmentId, int offset, int stderrOffset)?
  onRunStream;
  final Map<String, List<TraceEntryView>> ticketTraces = {};
  final Map<String, SessionContextView> contextSnapshots = {};
  List<DeliverableView> currentDeliverables = [];
  List<ExternalIssueItem> currentExternalIssues = [];
  Map<String, ExternalIssueItem> externalIssueDetails = {};
  List<ExternalIssueProviderStatus> currentExternalIssueProviders = const [];
  Object? nextListExternalIssuesError;
  Object? nextGetExternalIssueError;
  ExternalIssueRef? lastInstructExternalIssue;
  int externalIssuesListCalls = 0;
  bool lastExternalIssuesRefresh = false;
  int currentAutoArchiveDays = 7;
  String currentControlConfirmMode = 'tiered';
  final List<String> confirmedProposalIds = [];
  final List<String> cancelledProposalIds = [];
  final List<
    ({
      String questionId,
      List<QuestionAnswerMeta> answers,
      QuestionRememberOption? remember,
    })
  >
  answeredQuestions = [];
  final List<String> dismissedQuestionIds = [];
  Object? answerQuestionError;
  Object? dismissQuestionError;
  final List<String> savedControlConfirmModes = [];
  bool autoArchiveConfigurable = true;
  List<CronJobView> currentCronJobs = [];
  bool cronConfigurable = true;
  List<IntegrationView> currentIntegrations = [];
  List<InstalledPluginView> currentInstalledPlugins = [];
  List<IntegrationDriverView> currentIntegrationDrivers = const [
    IntegrationDriverView(
      kind: 'mcp',
      displayName: 'MCP Server',
      description: '通过 stdio / Streamable HTTP 接入外部 MCP Server',
      modes: ['stdio', 'http'],
      supportsToolCall: true,
    ),
    IntegrationDriverView(
      kind: 'plugin',
      displayName: '外置扩展插件 (sa-ext/v1)',
      description: '通过标准 stdio JSON-RPC 2.0 协议运行外置渠道、事件流或 Webhook 转换插件',
      modes: ['stream', 'webhook'],
      supportsWebhook: true,
      secretFields: ['env.*', 'secrets.*'],
    ),
  ];
  bool integrationsConfigurable = true;
  List<ExternalWatchView> currentWatches = [];
  List<ScheduledWakeupView> currentWakeups = [];
  WorkspacePreviewStateView? currentPreviewState;
  PreviewDetectResultView? nextPreviewDetectResult;
  LaunchConfigView? lastSavedPreviewConfig;
  List<PreviewLogEntryView> currentPreviewLogs = [];
  PreviewVerifyResultView? nextPreviewVerifyResult;
  IntegrationTestResultView? nextIntegrationTestResult;
  HookTestResultView? nextHookTestResult;
  Future<HookTestResultView> Function({
    String? id,
    HookConfigView? hook,
    String? event,
  })?
  onTestHook;
  Map<String, dynamic>? nextPluginPreview;
  Map<String, dynamic>? nextPluginInstallResult;
  Map<String, dynamic>? nextPluginSetupResult;
  Map<String, dynamic>? nextPluginUpdateResult;
  Map<String, dynamic>? nextPluginLogs;
  Map<String, dynamic>? nextAuthBegin;
  Map<String, dynamic>? nextAuthPoll;
  Map<String, dynamic>? nextAuthComplete;
  SuperAgentApiException? nextRemovePluginError;
  List<LocalSkillSummaryView> currentSkills = [];
  bool skillsReloadable = true;
  final Map<String, String> skillFiles = {};
  List<RuntimeProbeView> currentRuntimeProbes = const [
    RuntimeProbeView(
      agent: 'claude_code',
      bin: 'claude',
      available: true,
      version: '2.1.0',
      authStatus: 'authenticated',
    ),
    RuntimeProbeView(
      agent: 'codex',
      bin: 'codex',
      available: false,
      error: 'not found',
    ),
    RuntimeProbeView(
      agent: 'pi',
      bin: 'pi',
      available: true,
      version: '0.9.5',
      authStatus: 'unknown',
    ),
  ];
  List<ProjectView> currentProjects;
  List<PlanDetailView> currentPlans = [];
  List<ConversationItemView> currentConversation;
  List<DecisionLogEntryView> currentDecisions;
  List<MemoryEntryView> currentMemories = [];
  List<MemoryStandardKeyInfo> currentStandardKeys = const [
    MemoryStandardKeyInfo(
      key: 'git.push_policy',
      domain: 'git',
      label: '推送策略',
      description: '默认仅本地 commit，未获明确指令前不 push',
    ),
    MemoryStandardKeyInfo(
      key: 'git.commit_style',
      domain: 'git',
      label: 'Commit 规范',
      description: '提交信息格式或语言约定',
    ),
    MemoryStandardKeyInfo(
      key: 'verify.device',
      domain: 'verify',
      label: '验证设备',
      description: '首选真机或模拟器策略',
    ),
  ];
  int _nextMemoryId = 1;
  UsageSummaryView currentUsage;
  ModelCatalogView? currentModelCatalog;
  MainSessionModelView? currentMainSessionModel;
  bool mainSessionConfigurable;
  final List<String> calls = [];
  final List<String?> conversationToFilters = [];
  final List<String?> replyTargets = [];
  List<ImageAttachmentView>? lastInstructImages;
  List<ImageAttachmentView>? lastPlanMessageImages;
  int? lastPlanMessageReplyToId;
  bool shouldFailAuth;
  Object? statusError;
  HubBuildInfo currentHealth = const HubBuildInfo();
  Object? healthError;
  Object? deliverablesError;
  Object? hubSettingsError;
  Future<({int autoArchiveDays, String controlConfirmMode, bool configurable})>
  Function()?
  onHubSettings;
  Object? instructError;
  Object? replyError;
  Object? planMessageError;
  Object? saveRoleError;
  Object? saveProfileError;
  Object? deleteProfileError;
  Object? saveMainSessionError;
  Object? saveProjectError;
  Object? addDecisionError;
  Object? saveMemoryError;
  Object? deleteMemoryError;
  Object? promoteMemoryError;
  Map<String, List<String>> activeTicketsByRole = {};
  Set<String> closeForbiddenTicketIds = const {};
  List<String> nextFileWarnings = const [];
  final bool echoRepliesToConversation;

  FakeTransport({
    this.user = const HubUser(login: 'alice', admin: true),
    this.currentStatus = const HubStatus(code: 0, items: []),
    List<TicketSummary>? initialTickets,
    Map<String, List<TicketMessage>>? initialMessages,
    Map<String, List<TicketInput>>? initialInputs,
    Map<String, List<TicketActivity>>? initialActivity,
    List<FleetProfileView>? initialProfiles,
    List<RoleView>? initialRoles,
    List<ProjectView>? initialProjects,
    List<ConversationItemView>? initialConversation,
    List<DecisionLogEntryView>? initialDecisions,
    UsageSummaryView? initialUsage,
    MainSessionModelView? initialMainSessionModel = const MainSessionModelView(
      provider: 'anthropic',
      modelId: 'claude-sonnet-5-5',
    ),
    this.mainSessionConfigurable = true,
    this.shouldFailAuth = false,
    this.echoRepliesToConversation = false,
  }) : currentMainSessionModel = initialMainSessionModel,
       currentTickets =
           initialTickets ??
           [
             const TicketSummary(
               id: 'T-101',
               shortName: 't-101',
               title: 'Fix Claude cumulative token usage',
               scope: 'acme/app',
               role: 'coder',
               phase: TicketPhase.personReview,
               follows: [
                 FollowedLink(
                   url: 'https://github.com/acme/app/pull/45',
                   closed: false,
                 ),
               ],
             ),
             const TicketSummary(
               id: 'T-102',
               shortName: 't-102',
               title: 'Add LobeHub GUI shell',
               scope: 'acme/gui',
               role: 'coder',
               phase: TicketPhase.working,
             ),
             const TicketSummary(
               id: 'T-100',
               shortName: 't-100',
               title: 'Initial repository bootstrap',
               scope: 'acme/app',
               phase: TicketPhase.ended,
               endedReason: 'merged',
             ),
           ],
       ticketMessages =
           initialMessages ??
           {
             'T-101': const [
               TicketMessage(id: 1, body: 'On it (T-101)', at: 1000),
               TicketMessage(
                 id: 2,
                 body: 'Ready for review: fixed cumulative usage.',
                 at: 2000,
               ),
             ],
             'T-102': const [
               TicketMessage(id: 3, body: 'Working on GUI shell...', at: 3000),
             ],
             'T-100': const [
               TicketMessage(id: 4, body: 'Bootstrap complete.', at: 500),
             ],
           },
       ticketInputs =
           initialInputs ??
           {
             'T-101': const [
               TicketInput(
                 id: 'trigger:cli:ask:r-101',
                 author: 'alice',
                 source: 'cli',
                 text: 'Fix the cumulative usage accounting',
                 at: 500,
               ),
               TicketInput(
                 id: 'input:1',
                 author: 'alice',
                 source: 'cli',
                 text: 'also cover the fallback path',
                 at: 1500,
               ),
             ],
             'T-102': const [
               TicketInput(
                 id: 'trigger:cli:ask:r-102',
                 author: 'alice',
                 source: 'cli',
                 text: 'Build the LobeHub GUI shell',
                 at: 2500,
               ),
             ],
             'T-100': const [
               TicketInput(
                 id: 'trigger:cli:ask:r-100',
                 author: 'alice',
                 source: 'cli',
                 text: 'Bootstrap the repository',
                 at: 100,
               ),
             ],
           },
       ticketActivity = initialActivity ?? {},
       currentProfiles =
           initialProfiles ??
           [
             const FleetProfileView(
               nodeId: 'N-mac01',
               id: 'claude-high',
               agent: 'claude_code',
               providerKind: 'approved_saas',
               providerName: 'anthropic',
               satisfies: ['coder.high'],
               approved: false,
               probeOk: true,
             ),
           ],
       currentRoles =
           initialRoles ??
           [
             const RoleView(
               name: 'coder',
               prompt:
                   'Split ticket into tasks, spawn workers, verify and report.',
               providerKind: 'approved_saas',
               providerName: 'anthropic',
               modelId: 'claude-opus-4',
               workers: ['claude-high'],
               collaboration: 'review',
               maxRework: 3,
             ),
             const RoleView(
               name: 'reviewer',
               prompt: 'Spawn one read-only review worker and report verdict.',
               providerKind: 'approved_saas',
               providerName: 'openai',
               modelId: 'gpt-5',
               workers: ['codex-review'],
               collaboration: 'solo',
             ),
           ],
       currentProjects = initialProjects ?? const [],
       currentConversation = initialConversation ?? [],
       currentDecisions =
           initialDecisions ??
           [
             const DecisionLogEntryView(
               id: 1,
               kind: 'decided',
               topic: 'GUI 框架',
               quote: '使用 Flutter 3.47.9 + Forui + BLoC',
               by: 'alice',
               at: 1000,
             ),
           ],
       currentUsage =
           initialUsage ??
           const UsageSummaryView(
             runs: 3,
             durationMs: 12000,
             inputTokens: 4500,
             outputTokens: 1200,
             costUsd: 0.0825,
           );

  @override
  Future<Map<String, dynamic>> call(
    String op, [
    Map<String, dynamic> body = const {},
  ]) async {
    calls.add(op);
    return {};
  }

  @override
  Future<HubUser> whoami() async {
    calls.add('whoami');
    if (shouldFailAuth) {
      throw const SuperAgentApiException(401, 'unknown or missing token');
    }
    return user;
  }

  @override
  Future<HubStatus> status() async {
    calls.add('status');
    final error = statusError;
    if (error != null) throw error;
    return currentStatus;
  }

  @override
  Future<HubBuildInfo> health() async {
    calls.add('health');
    final error = healthError;
    if (error != null) throw error;
    return currentHealth;
  }

  final List<({bool includeArchived, List<String>? ticketIds})> ticketQueryLog =
      [];

  @override
  Future<List<TicketSummary>> tickets({
    bool includeArchived = false,
    List<String>? ticketIds,
  }) async {
    calls.add('tickets');
    ticketQueryLog.add((
      includeArchived: includeArchived,
      ticketIds: ticketIds == null
          ? null
          : List<String>.unmodifiable(ticketIds),
    ));
    if (ticketIds != null) {
      final wanted = ticketIds.toSet();
      return List.unmodifiable(
        currentTickets.where((t) => wanted.contains(t.id)),
      );
    }
    if (!includeArchived) {
      return List.unmodifiable(
        currentTickets.where((t) => !t.phase.isArchived),
      );
    }
    return List.unmodifiable(currentTickets);
  }

  @override
  Future<TicketConversation> messages(String ticketId) async {
    calls.add('messages:$ticketId');
    return TicketConversation(
      messages: List.unmodifiable(ticketMessages[ticketId] ?? const []),
      inputs: List.unmodifiable(ticketInputs[ticketId] ?? const []),
      activity: List.unmodifiable(ticketActivity[ticketId] ?? const []),
      assignee: const {'agent': 'claude_code', 'profile': 'claude'},
    );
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
    calls.add('updates:$ref');
    String? targetId;
    if (ref.startsWith('cli:ask:') || ref.startsWith('gui:instruct:')) {
      final reqId = ref.startsWith('cli:ask:')
          ? ref.substring('cli:ask:'.length)
          : ref.substring('gui:instruct:'.length);
      for (final entry in ticketInputs.entries) {
        final hasTrigger = entry.value.any(
          (i) =>
              i.id == 'trigger:cli:ask:$reqId' ||
              i.id == 'trigger:gui:instruct:$reqId',
        );
        if (hasTrigger && currentTickets.any((t) => t.id == entry.key)) {
          targetId = entry.key;
          break;
        }
      }
    } else if (currentTickets.any((t) => t.id == ref)) {
      targetId = ref;
    }
    if (targetId == null) {
      return TicketUpdatesSnapshot(
        outcome: 'unknown',
        inputs: (inputsAfter != null || includeInputs) ? const [] : null,
        inputsCursor: inputsAfter ?? (includeInputs ? 0 : null),
        settled: true,
      );
    }
    final all = ticketMessages[targetId] ?? const [];
    final newer = includeMessages
        ? all.where((m) => m.id > after).toList()
        : const <TicketMessage>[];
    final allActivity = ticketActivity[targetId] ?? const [];
    final newerActivity = activityAfter == null
        ? const <TicketActivity>[]
        : allActivity.where((a) => a.id > activityAfter).toList();
    final allInputs = ticketInputs[targetId] ?? const [];
    List<TicketInput>? resolvedInputs;
    int? resolvedInputsCursor;
    if (inputsAfter != null) {
      final filtered = <TicketInput>[];
      var maxId = inputsAfter;
      for (final input in allInputs) {
        if (!input.id.startsWith('input:')) continue;
        final id = int.tryParse(input.id.substring('input:'.length));
        if (id != null && id > inputsAfter) {
          filtered.add(input);
          if (id > maxId) maxId = id;
        }
      }
      resolvedInputs = List.unmodifiable(filtered);
      resolvedInputsCursor = maxId;
    } else if (includeInputs) {
      var maxId = 0;
      for (final input in allInputs) {
        if (!input.id.startsWith('input:')) continue;
        final id = int.tryParse(input.id.substring('input:'.length));
        if (id != null && id > maxId) maxId = id;
      }
      resolvedInputs = List.unmodifiable(allInputs);
      resolvedInputsCursor = maxId;
    }
    final ticket = currentTickets.where((t) => t.id == targetId).firstOrNull;
    return TicketUpdatesSnapshot(
      ticketId: targetId,
      phase: ticket?.phase,
      endedReason: ticket?.endedReason,
      archivedReason: ticket?.archivedReason,
      statusReason: ticket?.statusReason,
      retryAt: ticket?.retryAt,
      assignee: const {'agent': 'claude_code', 'profile': 'claude'},
      messages: newer,
      inputs: resolvedInputs,
      inputsCursor: resolvedInputsCursor,
      cursor: newer.isEmpty ? after : newer.last.id,
      activity: newerActivity,
      activityCursor: activityAfter == null
          ? null
          : (allActivity.isEmpty ? activityAfter : allActivity.last.id),
      settled: true,
    );
  }

  @override
  Future<AskResult> ask({
    required String text,
    required String requestId,
    String? scope,
  }) async {
    calls.add('ask:$text${scope != null ? "@$scope" : ""}');
    final newId = !currentTickets.any((t) => t.id == 'T-103')
        ? 'T-103'
        : 'T-${101 + currentTickets.length}';
    currentTickets = [
      ...currentTickets,
      TicketSummary(
        id: newId,
        shortName: newId.toLowerCase(),
        title: text,
        scope: scope ?? 'acme/gui',
        role: 'coder',
        phase: TicketPhase.workingQueued,
      ),
    ];
    ticketMessages[newId] = [
      TicketMessage(id: 10, body: 'On it: $text', at: 4000),
    ];
    ticketInputs[newId] = [
      TicketInput(
        id: 'trigger:cli:ask:$requestId',
        author: user.login,
        source: 'cli',
        text: text,
        at: 3500,
      ),
    ];
    return AskResult(
      disposition: 'queued',
      triggerId: 'cli:ask:$requestId',
      ticketId: newId,
    );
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
    lastInstructImages = images;
    calls.add('instruct:$text${scope != null ? "@$scope" : ""}');
    if (permissionMode != null && permissionMode.isNotEmpty) {
      calls.add('instruct-permission:$permissionMode');
    }
    if (sandboxPolicy != null && sandboxPolicy.isNotEmpty) {
      calls.add('instruct-sandbox:$sandboxPolicy');
    }
    if (effort != null && effort.isNotEmpty) {
      calls.add('instruct-effort:$effort');
    }
    if (to != null && to.trim().isNotEmpty) {
      calls.add('instruct-to:${to.trim()}');
    }
    if (role != null && role.isNotEmpty) {
      calls.add('instruct-role:$role');
    }
    if (dependsOn != null && dependsOn.isNotEmpty) {
      calls.add('instruct-deps:${dependsOn.join(",")}');
    }
    if (startMode != null && startMode.isNotEmpty) {
      if (startMode != 'immediate' && startMode != 'backlog') {
        throw SuperAgentApiException(
          400,
          'startMode must be immediate or backlog',
        );
      }
      calls.add('instruct-start:$startMode');
    }
    if (instructError != null) {
      throw instructError!;
    }
    if (fork || replyToId != null) {
      calls.add(
        'instruct-meta:${fork ? "fork" : "direct"}:${replyToId ?? 0}:$text',
      );
    }
    final nextId = currentConversation.isEmpty
        ? 1
        : currentConversation.last.id + 1;
    currentConversation = [
      ...currentConversation,
      ConversationItemView(
        id: nextId,
        speaker: 'person',
        author: user.login,
        source: 'gui',
        text: text,
        at: 4000 + nextId,
        replyToId: replyToId,
        to: to,
        images: images ?? const [],
      ),
    ];
    final warnings = nextFileWarnings;
    nextFileWarnings = const [];
    final asked = await ask(text: text, requestId: requestId, scope: scope);
    if (asked.ticketId != null &&
        (role != null ||
            (dependsOn != null && dependsOn.isNotEmpty) ||
            startMode == 'backlog')) {
      final tid = asked.ticketId!;
      final deps = dependsOn ?? const <String>[];
      final isBacklog = startMode == 'backlog';
      currentTickets = [
        for (final t in currentTickets)
          if (t.id == tid)
            t.copyWith(
              role: role ?? t.role,
              phase: (isBacklog || deps.isNotEmpty)
                  ? TicketPhase.idle
                  : t.phase,
              statusReason: isBacklog
                  ? 'backlog'
                  : (deps.isNotEmpty ? 'waiting_deps' : t.statusReason),
              dependsOn: deps,
            )
          else if (deps.contains(t.id))
            t.copyWith(blocks: [...t.blocks, tid])
          else
            t,
      ];
    }
    return AskResult(
      disposition: asked.disposition,
      triggerId: 'gui:instruct:$requestId',
      ticketId: asked.ticketId,
      cursor: asked.cursor,
      fileWarnings: warnings,
    );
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
    lastInstructExternalIssue = externalIssue;
    calls.add(
      'instruct-issue:${externalIssue.provider}:${externalIssue.identifier}',
    );
    final res = await instruct(
      text: text,
      requestId: requestId,
      scope: scope,
      role: role,
      dependsOn: dependsOn,
      startMode: startMode,
    );
    if (res.ticketId != null) {
      currentTickets = [
        for (final t in currentTickets)
          if (t.id == res.ticketId)
            TicketSummary(
              id: t.id,
              shortName: t.shortName,
              title: t.title,
              scope: t.scope,
              projectId: t.projectId,
              project: t.project,
              source: t.source,
              role: t.role,
              worker: t.worker,
              phase: t.phase,
              follows: t.follows,
              endedReason: t.endedReason,
              archivedBy: t.archivedBy,
              archivedAt: t.archivedAt,
              archivedReason: t.archivedReason,
              statusReason: t.statusReason,
              statusDetail: t.statusDetail,
              canRetry: t.canRetry,
              retryAt: t.retryAt,
              retryAttempt: t.retryAttempt,
              dependsOn: t.dependsOn,
              blocks: t.blocks,
              usageSummary: t.usageSummary,
              latestActivity: t.latestActivity,
              activityCount: t.activityCount,
              planId: t.planId,
              planStepId: t.planStepId,
              createdAt: t.createdAt,
              updatedAt: t.updatedAt,
              snoozedUntil: t.snoozedUntil,
              externalIssue: externalIssue,
            )
          else
            t,
      ];
    }
    return res;
  }

  @override
  Future<ExternalIssueListResult> listExternalIssues({
    String source = 'all',
    String? project,
    String? query,
    int? limit,
    bool refresh = false,
  }) async {
    externalIssuesListCalls += 1;
    lastExternalIssuesRefresh = refresh;
    calls.add(
      'issues/list:$source:${query ?? ""}:${refresh ? "refresh" : "cache"}',
    );
    final injectedError = nextListExternalIssuesError;
    if (injectedError != null) {
      nextListExternalIssuesError = null;
      throw injectedError;
    }
    var items = currentExternalIssues.where((item) {
      if (source != 'all' && item.provider != source) return false;
      if (project != null && project.trim().isNotEmpty) {
        final target = currentProjects
            .where((p) => p.name == project.trim())
            .firstOrNull;
        if (target != null) {
          final targetRepo = (target.resolvedGithubRepo ?? target.githubRepo)
              ?.toLowerCase();
          final targetTeam = target.linearTeamKey?.toUpperCase();
          final repoMatch =
              item.isGithub &&
              targetRepo != null &&
              item.repo?.toLowerCase() == targetRepo;
          final teamMatch =
              item.isLinear &&
              targetTeam != null &&
              item.teamKey?.toUpperCase() == targetTeam;
          if (!repoMatch && !teamMatch) return false;
        }
      }
      if (query != null && query.trim().isNotEmpty) {
        final q = query.trim().toLowerCase();
        final matches =
            item.identifier.toLowerCase().contains(q) ||
            item.title.toLowerCase().contains(q) ||
            item.body.toLowerCase().contains(q) ||
            item.labels.any((l) => l.toLowerCase().contains(q));
        if (!matches) return false;
      }
      return true;
    }).toList();
    if (limit != null && items.length > limit) {
      items = items.sublist(0, limit);
    }
    final enriched = items.map((item) {
      final linked = <ExternalIssueLinkedTicket>[
        ...item.linkedTickets,
        for (final t in currentTickets)
          if (t.externalIssue != null &&
              t.externalIssue!.provider == item.provider &&
              t.externalIssue!.identifier.toLowerCase() ==
                  item.identifier.toLowerCase() &&
              !item.linkedTickets.any((l) => l.ticketId == t.id))
            ExternalIssueLinkedTicket(
              ticketId: t.id,
              shortName: t.shortName,
              phase: t.phase.wire,
              title: t.title,
            ),
      ];
      return ExternalIssueItem(
        provider: item.provider,
        identifier: item.identifier,
        title: item.title,
        body: item.body,
        url: item.url,
        state: item.state,
        labels: item.labels,
        priority: item.priority,
        teamKey: item.teamKey,
        teamName: item.teamName,
        repo: item.repo,
        author: item.author,
        assignee: item.assignee,
        updatedAt: item.updatedAt,
        linkedTickets: linked,
      );
    }).toList();
    return ExternalIssueListResult(
      issues: enriched,
      providers: currentExternalIssueProviders,
      cachedAt: 1_700_000_000_000,
      fromCache: !refresh && externalIssuesListCalls > 1,
    );
  }

  @override
  Future<ExternalIssueItem> getExternalIssue({
    required String ref,
    String? source,
    String? project,
    bool refresh = false,
  }) async {
    calls.add('issues/detail:$ref');
    final injectedError = nextGetExternalIssueError;
    if (injectedError != null) {
      nextGetExternalIssueError = null;
      throw injectedError;
    }
    final override = externalIssueDetails[ref];
    if (override != null) return override;
    for (final item in currentExternalIssues) {
      if (item.identifier.toLowerCase() == ref.toLowerCase() ||
          '${item.repo ?? ''}${item.identifier}'.toLowerCase() ==
              ref.toLowerCase()) {
        return item;
      }
    }
    throw const SuperAgentApiException(404, 'Issue not found');
  }

  @override
  Future<TicketSummary?> updateTicketDeps({
    required String ticketId,
    required List<String> dependsOn,
  }) async {
    calls.add('tickets/deps:$ticketId:${dependsOn.join(",")}');
    if (dependsOn.contains(ticketId)) {
      throw const SuperAgentApiException(400, 'circular dependency detected');
    }
    TicketSummary? updated;
    currentTickets = [
      for (final t in currentTickets)
        if (t.id == ticketId) updated = t.copyWith(dependsOn: dependsOn) else t,
    ];
    return updated;
  }

  @override
  Future<TicketSummary?> startTicket(String ticketId) async {
    calls.add('tickets/start:$ticketId');
    TicketSummary? updated;
    currentTickets = [
      for (final t in currentTickets)
        if (t.id == ticketId)
          updated = t.copyWith(
            phase: TicketPhase.working,
            clearStatusReason: true,
          )
        else
          t,
    ];
    return updated;
  }

  @override
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    int? limit,
    String? to,
    int waitMs = 0,
  }) async {
    calls.add(
      before != null
          ? 'conversation:before=$before${limit != null ? ':limit=$limit' : ''}'
          : 'conversation:$after${limit != null ? ':limit=$limit' : ''}',
    );
    conversationToFilters.add(to);
    final scoped = to == null
        ? currentConversation
        : to == 'main'
        ? currentConversation
              .where((c) => c.to == null || c.to == 'main')
              .toList()
        : currentConversation.where((c) => c.to == to).toList();
    if (before != null) {
      if (before <= 1) {
        return const ConversationSnapshot(
          items: [],
          cursor: 0,
          hasMore: false,
          remainingOlder: 0,
        );
      }
      final olderAll = scoped.where((c) => c.id < before).toList();
      if (limit != null && limit > 0 && olderAll.length > limit) {
        final page = olderAll.sublist(olderAll.length - limit);
        return ConversationSnapshot(
          items: page,
          cursor: page.isEmpty ? 0 : page.last.id,
          hasMore: true,
          remainingOlder: olderAll.length - page.length,
        );
      }
      return ConversationSnapshot(
        items: olderAll,
        cursor: olderAll.isEmpty ? 0 : olderAll.last.id,
        hasMore: false,
        remainingOlder: 0,
      );
    }
    if (limit != null && limit > 0 && after <= 0) {
      final hasMore = scoped.length > limit;
      final page = hasMore
          ? scoped.sublist(scoped.length - limit)
          : List<ConversationItemView>.from(scoped);
      return ConversationSnapshot(
        items: page,
        cursor: page.isEmpty ? after : page.last.id,
        hasMore: hasMore,
        remainingOlder: hasMore ? scoped.length - page.length : 0,
      );
    }
    final newerAll = scoped.where((c) => c.id > after).toList();
    if (limit != null && limit > 0 && newerAll.length > limit) {
      final page = newerAll.sublist(0, limit);
      return ConversationSnapshot(
        items: page,
        cursor: page.last.id,
        hasMore: true,
        remainingOlder: 0,
      );
    }
    return ConversationSnapshot(
      items: newerAll,
      cursor: scoped.isEmpty ? after : scoped.last.id,
      hasMore: false,
      remainingOlder: 0,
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
    calls.add('roles');
    return (
      roles: List<RoleView>.unmodifiable(currentRoles),
      defaultRole: currentDefaultRole,
      profiles: List<FleetProfileView>.unmodifiable(currentProfiles),
      models: currentModelCatalog,
    );
  }

  @override
  Future<({List<RoleView> roles, List<FleetProfileView> profiles})> saveRole(
    RoleView role, {
    String? renameFrom,
  }) async {
    calls.add('roles/save:${role.name}');
    if (saveRoleError != null) {
      throw saveRoleError!;
    }
    final target = (renameFrom != null && renameFrom.isNotEmpty)
        ? renameFrom
        : role.name;
    final idx = currentRoles.indexWhere((r) => r.name == target);
    if (idx >= 0) {
      currentRoles = [
        for (var i = 0; i < currentRoles.length; i++)
          if (i == idx) role else currentRoles[i],
      ];
    } else {
      currentRoles = [...currentRoles, role];
    }
    return (
      roles: List<RoleView>.unmodifiable(currentRoles),
      profiles: List<FleetProfileView>.unmodifiable(currentProfiles),
    );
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
    calls.add(force ? 'roles/delete:$name:force' : 'roles/delete:$name');
    final active = activeTicketsByRole[name] ?? const [];
    if (!force && active.isNotEmpty) {
      throw SuperAgentApiException(
        409,
        '角色「$name」仍有进行中工单（${active.join(", ")}）',
        {'error': 'role has active tickets', 'activeTickets': active},
      );
    }
    currentRoles = currentRoles.where((r) => r.name != name).toList();
    final cleared = <String>[];
    currentProjects = currentProjects.map((p) {
      if (p.ownerRole != name) return p;
      cleared.add(p.name);
      return ProjectView(
        name: p.name,
        kind: p.kind,
        path: p.path,
        gitUrl: p.gitUrl,
        branch: p.branch,
        ownerRole: null,
        description: p.description,
      );
    }).toList();
    return (
      roles: List<RoleView>.unmodifiable(currentRoles),
      profiles: List<FleetProfileView>.unmodifiable(currentProfiles),
      clearedProjectOwners: List<String>.unmodifiable(cleared),
    );
  }

  @override
  Future<({List<FleetProfileView> profiles, List<RoleView>? roles})>
  saveProfile(FleetProfileView profile, {String? renameFrom}) async {
    calls.add('profiles/save:${profile.id}');
    if (saveProfileError != null) {
      throw saveProfileError!;
    }
    final target = (renameFrom != null && renameFrom.isNotEmpty)
        ? renameFrom
        : profile.id;
    final idx = currentProfiles.indexWhere((p) => p.id == target);
    if (idx >= 0) {
      currentProfiles = [
        for (var i = 0; i < currentProfiles.length; i++)
          if (i == idx) profile else currentProfiles[i],
      ];
    } else {
      currentProfiles = [...currentProfiles, profile];
    }
    if (renameFrom != null &&
        renameFrom.isNotEmpty &&
        renameFrom != profile.id) {
      currentRoles = currentRoles.map((r) {
        if (!r.workers.contains(renameFrom)) return r;
        final mapped = <String>[];
        final seen = <String>{};
        for (final w in r.workers) {
          final next = w == renameFrom ? profile.id : w;
          if (seen.add(next)) mapped.add(next);
        }
        return RoleView(
          name: r.name,
          avatar: r.avatar,
          prompt: r.prompt,
          providerKind: r.providerKind,
          providerName: r.providerName,
          modelId: r.modelId,
          workers: mapped,
          collaboration: r.collaboration,
          maxRework: r.maxRework,
        );
      }).toList();
    }
    return (
      profiles: List<FleetProfileView>.unmodifiable(currentProfiles),
      roles: List<RoleView>.unmodifiable(currentRoles),
    );
  }

  @override
  Future<({List<FleetProfileView> profiles, List<RoleView>? roles})>
  deleteProfile(String id) async {
    calls.add('profiles/delete:$id');
    if (deleteProfileError != null) {
      throw deleteProfileError!;
    }
    final refs = currentRoles
        .where((r) => r.workers.contains(id))
        .map((r) => r.name)
        .toList();
    if (refs.isNotEmpty) {
      throw SuperAgentApiException(
        409,
        'cannot delete profile $id: referenced by role(s) ${refs.join(', ')}',
      );
    }
    currentProfiles = currentProfiles.where((p) => p.id != id).toList();
    return (
      profiles: List<FleetProfileView>.unmodifiable(currentProfiles),
      roles: List<RoleView>.unmodifiable(currentRoles),
    );
  }

  @override
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  mainSession() async {
    calls.add('main-session');
    return (
      model: currentMainSessionModel,
      configurable: mainSessionConfigurable,
      models: currentModelCatalog,
    );
  }

  @override
  Future<({MainSessionModelView? model, bool configurable})>
  saveMainSessionModel(MainSessionModelView model) async {
    calls.add('main-session/save:${model.fullId}');
    if (saveMainSessionError != null) {
      throw saveMainSessionError!;
    }
    if (!mainSessionConfigurable) {
      throw const SuperAgentApiException(
        501,
        'main session model switching is not enabled on this hub',
      );
    }
    currentMainSessionModel = model;
    return (model: currentMainSessionModel, configurable: true);
  }

  Object? activateMainSessionError;
  Map<String, Object?>? lastActivateMainSessionPayload;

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
    calls.add('main-session/activate:$provider/$modelId');
    lastActivateMainSessionPayload = {
      'provider': provider,
      'modelId': modelId,
      'hasApiKey': apiKey != null && apiKey.trim().isNotEmpty,
      'baseUrl': ?baseUrl,
      'api': ?api,
      'thinkingLevel': ?thinkingLevel,
    };
    if (activateMainSessionError != null) {
      throw activateMainSessionError!;
    }
    currentMainSessionModel = MainSessionModelView(
      provider: provider,
      modelId: modelId,
      thinkingLevel: thinkingLevel,
    );
    mainSessionConfigurable = true;
    currentHealth = HubBuildInfo(
      commit: currentHealth.commit,
      dirty: currentHealth.dirty,
      startedAt: currentHealth.startedAt,
      mainSessionStatus: 'active',
      degradedReasons: const [],
    );
    return (
      model: currentMainSessionModel,
      configurable: true,
      models: currentModelCatalog,
    );
  }

  @override
  Future<List<ProjectView>> projects() async {
    calls.add('projects');
    return List<ProjectView>.unmodifiable(currentProjects);
  }

  @override
  Future<List<ProjectView>> saveProject(
    ProjectView project, {
    String? renameFrom,
  }) async {
    calls.add('projects/save:${project.name}');
    if (saveProjectError != null) {
      throw saveProjectError!;
    }
    var idx = (project.id != null && project.id!.isNotEmpty)
        ? currentProjects.indexWhere((p) => p.id == project.id)
        : -1;
    if (idx < 0) {
      final target = (renameFrom != null && renameFrom.isNotEmpty)
          ? renameFrom
          : project.name;
      idx = currentProjects.indexWhere((p) => p.name == target);
    }
    final normalized = (project.id != null && project.id!.isNotEmpty)
        ? project
        : ProjectView(
            id: idx >= 0 && currentProjects[idx].id != null
                ? currentProjects[idx].id
                : 'prj_fake_${currentProjects.length + 1}',
            name: project.name,
            kind: project.kind,
            path: project.path,
            gitUrl: project.gitUrl,
            branch: project.branch,
            isolation: project.isolation,
            baseBranch: project.baseBranch,
            ownerRole: project.ownerRole,
            description: project.description,
          );
    if (idx >= 0) {
      currentProjects = [
        for (var i = 0; i < currentProjects.length; i++)
          if (i == idx) normalized else currentProjects[i],
      ];
    } else {
      currentProjects = [...currentProjects, normalized];
    }
    return List<ProjectView>.unmodifiable(currentProjects);
  }

  @override
  Future<List<ProjectView>> deleteProject(
    String name, {
    String? projectId,
  }) async {
    calls.add('projects/delete:$name');
    currentProjects = currentProjects.where((p) {
      if (projectId != null && projectId.isNotEmpty && p.id == projectId) {
        return false;
      }
      return p.name != name;
    }).toList();
    return List<ProjectView>.unmodifiable(currentProjects);
  }

  @override
  Future<DirectoryListingView> listDirectories({
    String? path,
    bool showHidden = false,
  }) async {
    calls.add('fs/dirs:${path ?? ""}:${showHidden ? "hidden" : "visible"}');
    const home = '/Users/alice';
    var target = (path == null || path.trim().isEmpty || path.trim() == '~')
        ? home
        : path.trim();
    if (target.startsWith('~/')) {
      target = '$home/${target.substring(2)}';
    }
    if (target == home) {
      return DirectoryListingView(
        path: home,
        home: home,
        parent: '/Users',
        entries: [
          if (showHidden)
            const DirectoryEntryView(
              name: '.config',
              path: '/Users/alice/.config',
            ),
          const DirectoryEntryView(
            name: 'Documents',
            path: '/Users/alice/Documents',
          ),
        ],
      );
    }
    if (target == '/Users') {
      return const DirectoryListingView(
        path: '/Users',
        home: home,
        parent: '/',
        entries: [DirectoryEntryView(name: 'alice', path: '/Users/alice')],
      );
    }
    if (target == '/Users/alice/Documents') {
      return const DirectoryListingView(
        path: '/Users/alice/Documents',
        home: home,
        parent: home,
        entries: [
          DirectoryEntryView(
            name: 'projects',
            path: '/Users/alice/Documents/projects',
          ),
        ],
      );
    }
    if (target == '/Users/alice/Documents/projects') {
      return const DirectoryListingView(
        path: '/Users/alice/Documents/projects',
        home: home,
        parent: '/Users/alice/Documents',
        entries: [
          DirectoryEntryView(
            name: 'superagent',
            path: '/Users/alice/Documents/projects/superagent',
            isGit: true,
          ),
          DirectoryEntryView(
            name: 'web-app',
            path: '/Users/alice/Documents/projects/web-app',
          ),
        ],
      );
    }
    if (target == '/Users/alice/Documents/projects/superagent') {
      return const DirectoryListingView(
        path: '/Users/alice/Documents/projects/superagent',
        home: home,
        parent: '/Users/alice/Documents/projects',
        isGit: true,
        entries: [],
      );
    }
    if (target == '/Users/alice/Documents/projects/web-app') {
      return const DirectoryListingView(
        path: '/Users/alice/Documents/projects/web-app',
        home: home,
        parent: '/Users/alice/Documents/projects',
        entries: [],
      );
    }
    if (target == '/Users/alice/.config') {
      return const DirectoryListingView(
        path: '/Users/alice/.config',
        home: home,
        parent: home,
        entries: [],
      );
    }
    throw const SuperAgentApiException(400, 'directory not found');
  }

  FsListingView Function(String path, bool showHidden)? onListFsEntries;

  @override
  Future<FsListingView> listFsEntries({
    String? path,
    bool showHidden = false,
  }) async {
    const home = '/Users/alice';
    final target = (path == null || path.trim().isEmpty || path.trim() == '~')
        ? home
        : path.trim();
    calls.add('fsEntries:$target:$showHidden');
    if (onListFsEntries != null) return onListFsEntries!(target, showHidden);
    if (target == home) {
      return FsListingView(
        path: home,
        home: home,
        parent: '/Users',
        entries: [
          if (showHidden)
            const FsEntryView(
              name: '.config',
              path: '/Users/alice/.config',
              kind: 'dir',
            ),
          const FsEntryView(
            name: 'Documents',
            path: '/Users/alice/Documents',
            kind: 'dir',
          ),
          if (showHidden)
            const FsEntryView(
              name: '.env',
              path: '/Users/alice/.env',
              kind: 'file',
              sizeBytes: 42,
            ),
          const FsEntryView(
            name: 'notes.md',
            path: '/Users/alice/notes.md',
            kind: 'file',
            sizeBytes: 128,
          ),
        ],
      );
    }
    if (target == '/Users/alice/Documents') {
      return const FsListingView(
        path: '/Users/alice/Documents',
        home: home,
        parent: home,
        entries: [
          FsEntryView(
            name: 'projects',
            path: '/Users/alice/Documents/projects',
            kind: 'dir',
          ),
        ],
      );
    }
    if (target == '/Users/alice/Documents/projects') {
      return const FsListingView(
        path: '/Users/alice/Documents/projects',
        home: home,
        parent: '/Users/alice/Documents',
        entries: [
          FsEntryView(
            name: 'superagent',
            path: '/Users/alice/Documents/projects/superagent',
            kind: 'dir',
            isGit: true,
          ),
          FsEntryView(
            name: 'web-app',
            path: '/Users/alice/Documents/projects/web-app',
            kind: 'dir',
          ),
        ],
      );
    }
    if (target == '/Users/alice/Documents/projects/superagent') {
      return const FsListingView(
        path: '/Users/alice/Documents/projects/superagent',
        home: home,
        parent: '/Users/alice/Documents/projects',
        isGit: true,
        entries: [
          FsEntryView(
            name: 'src',
            path: '/Users/alice/Documents/projects/superagent/src',
            kind: 'dir',
          ),
          FsEntryView(
            name: 'README.md',
            path: '/Users/alice/Documents/projects/superagent/README.md',
            kind: 'file',
            sizeBytes: 1024,
          ),
        ],
      );
    }
    if (target == '/Users/alice/Documents/projects/superagent/src') {
      return const FsListingView(
        path: '/Users/alice/Documents/projects/superagent/src',
        home: home,
        parent: '/Users/alice/Documents/projects/superagent',
        entries: [
          FsEntryView(
            name: 'hub.ts',
            path: '/Users/alice/Documents/projects/superagent/src/hub.ts',
            kind: 'file',
            sizeBytes: 2048,
          ),
        ],
      );
    }
    throw const SuperAgentApiException(400, 'directory not found');
  }

  Map<String, FsFilePreviewView> filePreviews = {};
  FsFilePreviewView Function(String path)? onReadFile;

  final List<TerminalSessionView> terminalSessions = [];
  int terminalCreated = 0;
  int? lastTerminalCreateCols;
  int? lastTerminalCreateRows;
  final List<String> deletedTerminalSessions = [];
  final Map<String, StreamChannelController<dynamic>>
  terminalChannelControllers = {};
  final List<dynamic> terminalSentFrames = [];

  @override
  Future<TerminalSessionView> createTerminalSession({
    String? cwd,
    int cols = 80,
    int rows = 24,
    String? shell,
  }) async {
    terminalCreated++;
    lastTerminalCreateCols = cols;
    lastTerminalCreateRows = rows;
    calls.add('terminalCreate:${cwd ?? '~'}');
    final view = TerminalSessionView(
      sessionId: 'term-$terminalCreated',
      pid: 4200 + terminalCreated,
      shell: shell ?? '/bin/zsh',
      cwd: cwd ?? '/Users/alice',
      cols: cols,
      rows: rows,
    );
    terminalSessions.add(view);
    return view;
  }

  @override
  Future<List<TerminalSessionView>> listTerminalSessions() async {
    return List.of(terminalSessions);
  }

  @override
  Future<void> deleteTerminalSession(String sessionId) async {
    deletedTerminalSessions.add(sessionId);
    terminalSessions.removeWhere((s) => s.sessionId == sessionId);
  }

  @override
  WebSocketChannel connectTerminalWs(String sessionId) {
    calls.add('terminalWs:$sessionId');
    final controller = StreamChannelController<dynamic>();
    terminalChannelControllers[sessionId] = controller;
    return FakeTerminalWebSocketChannel(
      controller,
      onAdd: terminalSentFrames.add,
    );
  }

  @override
  Future<FsFilePreviewView> readFile({
    required String path,
    int? maxBytes,
  }) async {
    calls.add('readFile:$path');
    if (onReadFile != null) return onReadFile!(path);
    final hit = filePreviews[path];
    if (hit != null) return hit;
    throw const SuperAgentApiException(400, 'file not found');
  }

  Future<FsFileWriteResultView> Function(
    String path,
    String content,
    int expectedMtimeMs,
    bool force,
  )?
  onWriteFile;
  final List<({String path, String content, int expectedMtimeMs, bool force})>
  writeFileCalls = [];

  @override
  Future<FsFileWriteResultView> writeFile({
    required String path,
    required String content,
    required int expectedMtimeMs,
    bool force = false,
  }) async {
    calls.add('writeFile:$path');
    writeFileCalls.add((
      path: path,
      content: content,
      expectedMtimeMs: expectedMtimeMs,
      force: force,
    ));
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
  final Map<String, GitCommitsView> gitCommitsMap = {};
  Future<GitCommitsView> Function({
    required String path,
    required String scope,
    String? baseRef,
    String? sourceRef,
    String? targetRef,
    String? query,
    int? limit,
  })?
  onGitCommits;
  Future<GitStatusView> Function(String? path, String scope, String? baseRef)?
  onGitStatus;
  Future<GitFileDiffView> Function(
    String path,
    String filePath,
    String scope,
    String? baseRef,
  )?
  onGitDiff;

  @override
  Future<GitRefsView> gitRefs({
    required String path,
    String? query,
    int? limit,
    int? planId,
    String? ticketId,
  }) async {
    calls.add('gitRefs:$path:${query ?? ''}');
    final hit = gitRefsMap[path];
    if (hit != null) return hit;
    return GitRefsView(
      isGitRepo: true,
      repoRoot: path,
      currentBranch: 'main',
      defaultBaseRef: 'origin/main',
      localBranches: const ['main'],
      remoteBranches: const ['origin/main'],
    );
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
    calls.add('gitCommits:$path:$scope:${query ?? ''}');
    if (onGitCommits != null) {
      return onGitCommits!(
        path: path,
        scope: scope,
        baseRef: baseRef,
        sourceRef: sourceRef,
        targetRef: targetRef,
        query: query,
        limit: limit,
      );
    }
    final scopedHit = gitCommitsMap['$path:$scope'];
    if (scopedHit != null) return scopedHit;
    final hit = gitCommitsMap[path];
    if (hit != null) return hit;
    return GitCommitsView(
      isGitRepo: true,
      repoRoot: path,
      baseRef: targetRef ?? baseRef ?? 'main',
      sourceRef: sourceRef ?? 'HEAD',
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
    final commitSuffix = commitSha != null && commitSha.isNotEmpty
        ? ':$commitSha'
        : '';
    calls.add('gitStatus:${path ?? ''}:$scope$commitSuffix');
    if (onGitStatus != null) {
      return onGitStatus!(path, scope, targetRef ?? baseRef);
    }
    if (commitSha != null && commitSha.isNotEmpty) {
      final commitHit =
          gitStatuses['${path ?? ''}:$scope:commit:$commitSha'] ??
          gitStatuses['${path ?? ''}:commit:$commitSha'] ??
          gitStatuses['commit:$commitSha'];
      if (commitHit != null) return commitHit;
    }
    final compareHit =
        gitStatuses['${path ?? ''}:$scope:$sourceRef:$targetRef:$compareMode'];
    if (compareHit != null) return compareHit;
    final scopedHit = gitStatuses['${path ?? ''}:$scope'];
    if (scopedHit != null) return scopedHit;
    final hit = gitStatuses[path ?? ''];
    if (hit != null) return hit;
    return GitStatusView(
      isGitRepo: true,
      repoRoot: path ?? '',
      branch: 'main',
      checkedOutBranch: 'main',
      scope: scope,
      sourceRef: sourceRef,
      targetRef: targetRef ?? baseRef,
      compareMode: compareMode,
      commitSha: commitSha,
      files: const [],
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
    final commitSuffix = commitSha != null && commitSha.isNotEmpty
        ? ':$commitSha'
        : '';
    calls.add('gitDiff:$path:$filePath:$scope$commitSuffix');
    if (onGitDiff != null) {
      return onGitDiff!(path, filePath, scope, targetRef ?? baseRef);
    }
    if (commitSha != null && commitSha.isNotEmpty) {
      final commitHit =
          gitDiffs['$path:$filePath:commit:$commitSha'] ??
          gitDiffs['$filePath:commit:$commitSha'];
      if (commitHit != null) return commitHit;
    }
    final repoScopedHit = gitDiffs['$path:$filePath:$scope'];
    if (repoScopedHit != null) return repoScopedHit;
    final repoHit = gitDiffs['$path:$filePath'];
    if (repoHit != null) return repoHit;
    final scopedHit = gitDiffs['$filePath:$scope'];
    if (scopedHit != null) return scopedHit;
    final hit = gitDiffs[filePath];
    if (hit != null) return hit;
    return GitFileDiffView(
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
  final Map<String, PrReviewThreadsView> prReviewThreadsByPath = {};
  Future<PrReviewThreadsView> Function(String path, int? prNumber)?
  onPrReviewThreads;
  Future<PrReviewReplyResultView> Function(
    String path,
    String threadId,
    String body,
  )?
  onPrReviewReply;
  Future<PrReviewResolveResultView> Function(
    String path,
    String threadId,
    bool resolved,
  )?
  onPrReviewResolve;
  Future<GitMutationResultView> Function(
    String path,
    List<String>? filePaths,
    bool all,
  )?
  onGitStage;
  Future<GitMutationResultView> Function(
    String path,
    List<String>? filePaths,
    bool all,
  )?
  onGitUnstage;
  Future<GitMutationResultView> Function(String path, String filePath)?
  onGitRevert;
  Future<GitMutationResultView> Function(
    String path,
    String message,
    bool stageAll,
  )?
  onGitCommit;
  Future<GitMutationResultView> Function(
    String path,
    String? remote,
    String? branch,
    bool setUpstream,
  )?
  onGitPush;
  Future<PrStatusView> Function(String path)? onPrStatus;
  Future<PrCreateResultView> Function(
    String path,
    String title,
    String body,
    String? baseRef,
    bool draft,
  )?
  onPrCreate;
  Future<PrMergeResultView> Function(
    String path,
    int? prNumber,
    String method,
    bool deleteBranch,
  )?
  onPrMerge;

  @override
  Future<GitMutationResultView> gitStage({
    required String path,
    List<String>? filePaths,
    bool all = false,
  }) async {
    calls.add('gitStage:$path:${all ? 'all' : (filePaths ?? []).join(',')}');
    if (onGitStage != null) return onGitStage!(path, filePaths, all);
    return GitMutationResultView(repoRoot: path, summary: 'Staged changes');
  }

  @override
  Future<GitMutationResultView> gitUnstage({
    required String path,
    List<String>? filePaths,
    bool all = false,
  }) async {
    calls.add('gitUnstage:$path:${all ? 'all' : (filePaths ?? []).join(',')}');
    if (onGitUnstage != null) return onGitUnstage!(path, filePaths, all);
    return GitMutationResultView(repoRoot: path, summary: 'Unstaged changes');
  }

  @override
  Future<GitMutationResultView> gitRevert({
    required String path,
    required String filePath,
  }) async {
    calls.add('gitRevert:$path:$filePath');
    if (onGitRevert != null) return onGitRevert!(path, filePath);
    return GitMutationResultView(repoRoot: path, summary: 'Reverted $filePath');
  }

  @override
  Future<GitMutationResultView> gitCommit({
    required String path,
    required String message,
    bool stageAll = false,
  }) async {
    calls.add('gitCommit:$path:$stageAll:$message');
    if (onGitCommit != null) return onGitCommit!(path, message, stageAll);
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
    calls.add('gitPush:$path:${remote ?? 'origin'}:${branch ?? ''}');
    if (onGitPush != null) {
      return onGitPush!(path, remote, branch, setUpstream);
    }
    return GitMutationResultView(
      repoRoot: path,
      branch: branch ?? 'main',
      summary: 'Pushed branch',
    );
  }

  @override
  Future<PrStatusView> prStatus({required String path}) async {
    calls.add('prStatus:$path');
    if (onPrStatus != null) return onPrStatus!(path);
    final hit = prStatuses[path];
    if (hit != null) return hit;
    return PrStatusView(
      isGitRepo: true,
      repoRoot: path,
      branch: 'main',
      ghAvailable: true,
      ghAuthenticated: true,
      pr: null,
    );
  }

  GithubRepoListView githubReposResult = const GithubRepoListView(
    ghAvailable: true,
    ghAuthenticated: true,
    repos: [],
  );
  Future<GithubRepoListView> Function({String? query, int limit})?
  onListGithubRepos;

  @override
  Future<GithubRepoListView> listGithubRepos({
    String? query,
    int limit = 30,
  }) async {
    calls.add('listGithubRepos:${query ?? ''}:$limit');
    if (onListGithubRepos != null) {
      return onListGithubRepos!(query: query, limit: limit);
    }
    final q = (query ?? '').trim().toLowerCase();
    if (q.isEmpty || !githubReposResult.ghReady) {
      return GithubRepoListView(
        ghAvailable: githubReposResult.ghAvailable,
        ghAuthenticated: githubReposResult.ghAuthenticated,
        ghNotice: githubReposResult.ghNotice,
        truncated:
            githubReposResult.truncated ||
            githubReposResult.repos.length > limit,
        repos: githubReposResult.repos.take(limit).toList(),
      );
    }
    final matched = githubReposResult.repos
        .where(
          (r) =>
              r.nameWithOwner.toLowerCase().contains(q) ||
              r.name.toLowerCase().contains(q) ||
              (r.description?.toLowerCase().contains(q) ?? false),
        )
        .toList();
    return GithubRepoListView(
      ghAvailable: githubReposResult.ghAvailable,
      ghAuthenticated: githubReposResult.ghAuthenticated,
      ghNotice: githubReposResult.ghNotice,
      truncated: githubReposResult.truncated || matched.length > limit,
      repos: matched.take(limit).toList(),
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
    calls.add('prCreate:$path:$title');
    if (onPrCreate != null) {
      return onPrCreate!(path, title, body, baseRef, draft);
    }
    final created = PullRequestInfoView(
      number: 418,
      title: title,
      url: 'https://github.com/50ways2sayhard/superagent/pull/418',
      state: 'OPEN',
      isDraft: draft,
    );
    prStatuses[path] = PrStatusView(
      isGitRepo: true,
      repoRoot: path,
      ghAvailable: true,
      ghAuthenticated: true,
      pr: created,
    );
    return PrCreateResultView(
      repoRoot: path,
      url: created.url,
      number: created.number,
      pr: created,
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
    calls.add('prMerge:$path:${prNumber ?? ''}:$method');
    if (onPrMerge != null) {
      return onPrMerge!(path, prNumber, method, deleteBranch);
    }
    return PrMergeResultView(
      repoRoot: path,
      merged: true,
      message: 'Merged pull request',
    );
  }

  int _fakeReviewReplySeq = 0;

  @override
  Future<PrReviewThreadsView> prReviewThreads({
    required String path,
    int? prNumber,
  }) async {
    calls.add('prReviewThreads:$path:${prNumber ?? ''}');
    if (onPrReviewThreads != null) return onPrReviewThreads!(path, prNumber);
    final hit = prReviewThreadsByPath[path];
    if (hit != null) return hit;
    return PrReviewThreadsView(
      isGitRepo: true,
      repoRoot: path,
      branch: 'main',
      ghAvailable: true,
      ghAuthenticated: true,
      prNumber: prNumber,
      threads: const [],
    );
  }

  @override
  Future<PrReviewReplyResultView> prReviewReply({
    required String path,
    required String threadId,
    required String body,
  }) async {
    calls.add('prReviewReply:$path:$threadId:$body');
    if (onPrReviewReply != null) return onPrReviewReply!(path, threadId, body);
    final comment = PrReviewCommentView(
      id: 'fake_reply_${++_fakeReviewReplySeq}',
      author: 'alice',
      authorAssociation: 'OWNER',
      body: body,
      createdAt: '2026-12-31T00:00:00Z',
    );
    final existing = prReviewThreadsByPath[path];
    if (existing != null) {
      final updatedThreads = [
        for (final t in existing.threads)
          if (t.id == threadId)
            t.copyWith(comments: [...t.comments, comment])
          else
            t,
      ];
      prReviewThreadsByPath[path] = PrReviewThreadsView(
        isGitRepo: existing.isGitRepo,
        repoRoot: existing.repoRoot,
        branch: existing.branch,
        ghAvailable: existing.ghAvailable,
        ghAuthenticated: existing.ghAuthenticated,
        prNumber: existing.prNumber,
        prUrl: existing.prUrl,
        threads: updatedThreads,
        unresolvedCount: updatedThreads
            .where((t) => t.isUnresolvedActive)
            .length,
        outdatedCount: updatedThreads
            .where((t) => !t.isResolved && t.isOutdated)
            .length,
        resolvedCount: updatedThreads.where((t) => t.isResolved).length,
      );
    }
    return PrReviewReplyResultView(
      repoRoot: path,
      threadId: threadId,
      comment: comment,
    );
  }

  @override
  Future<PrReviewResolveResultView> prReviewResolve({
    required String path,
    required String threadId,
    required bool resolved,
  }) async {
    calls.add('prReviewResolve:$path:$threadId:$resolved');
    if (onPrReviewResolve != null) {
      return onPrReviewResolve!(path, threadId, resolved);
    }
    final existing = prReviewThreadsByPath[path];
    if (existing != null) {
      final updatedThreads = [
        for (final t in existing.threads)
          if (t.id == threadId)
            t.copyWith(
              isResolved: resolved,
              resolvedBy: resolved ? 'alice' : null,
              clearResolvedBy: !resolved,
            )
          else
            t,
      ];
      prReviewThreadsByPath[path] = PrReviewThreadsView(
        isGitRepo: existing.isGitRepo,
        repoRoot: existing.repoRoot,
        branch: existing.branch,
        ghAvailable: existing.ghAvailable,
        ghAuthenticated: existing.ghAuthenticated,
        prNumber: existing.prNumber,
        prUrl: existing.prUrl,
        threads: updatedThreads,
        unresolvedCount: updatedThreads
            .where((t) => t.isUnresolvedActive)
            .length,
        outdatedCount: updatedThreads
            .where((t) => !t.isResolved && t.isOutdated)
            .length,
        resolvedCount: updatedThreads.where((t) => t.isResolved).length,
      );
    }
    return PrReviewResolveResultView(
      repoRoot: path,
      threadId: threadId,
      isResolved: resolved,
    );
  }

  List<FileSearchMatchView> Function(
    String? project,
    String? path,
    String? query,
    int limit,
  )?
  onSearchFiles;

  @override
  Future<List<FileSearchMatchView>> searchFiles({
    String? project,
    String? path,
    String? query,
    int limit = 20,
  }) async {
    calls.add('searchFiles:${project ?? ''}:${query ?? ''}');
    if (onSearchFiles != null) {
      return onSearchFiles!(project, path, query, limit);
    }
    const corpus = [
      FileSearchMatchView(
        name: 'hub.ts',
        relativePath: 'src/hub.ts',
        path: '/Users/alice/Documents/projects/superagent/src/hub.ts',
        project: 'api-core',
        sizeBytes: 2048,
      ),
      FileSearchMatchView(
        name: 'README.md',
        relativePath: 'README.md',
        path: '/Users/alice/Documents/projects/superagent/README.md',
        project: 'api-core',
        sizeBytes: 1024,
      ),
      FileSearchMatchView(
        name: 'main.dart',
        relativePath: 'lib/main.dart',
        path: '/Users/alice/Documents/projects/web-app/lib/main.dart',
        project: 'app-mobile',
        sizeBytes: 512,
      ),
    ];
    final pFilter = project?.trim();
    final qFilter = (query ?? '').trim().toLowerCase();
    return corpus
        .where((m) {
          if (pFilter != null && pFilter.isNotEmpty && m.project != pFilter) {
            return false;
          }
          if (qFilter.isEmpty) return true;
          return m.name.toLowerCase().contains(qFilter) ||
              m.relativePath.toLowerCase().contains(qFilter);
        })
        .take(limit)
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
    calls.add('reply:$ticketId:$text');
    if (clearPermissionMode) {
      calls.add('reply-permission:clear');
    } else if (permissionMode != null && permissionMode.isNotEmpty) {
      calls.add('reply-permission:$permissionMode');
    }
    if (clearSandboxPolicy) {
      calls.add('reply-sandbox:clear');
    } else if (sandboxPolicy != null && sandboxPolicy.isNotEmpty) {
      calls.add('reply-sandbox:$sandboxPolicy');
    }
    if (clearEffort) {
      calls.add('reply-effort:clear');
    } else if (effort != null && effort.isNotEmpty) {
      calls.add('reply-effort:$effort');
    }
    if (images != null && images.isNotEmpty) {
      calls.add('reply-images:${images.length}');
    }
    replyTargets.add(to);
    if (replyError != null) {
      throw replyError!;
    }
    if (replyToId != null) {
      calls.add('reply-to:$ticketId:$replyToId');
    }
    final existing = ticketMessages[ticketId] ?? const [];
    final cursorBefore = existing.isEmpty ? 0 : existing.last.id;
    ticketMessages[ticketId] = [
      ...existing,
      TicketMessage(id: cursorBefore + 1, body: 'Agent ack: $text', at: 5000),
    ];
    ticketInputs[ticketId] = [
      ...?ticketInputs[ticketId],
      TicketInput(
        id: 'input:$requestId',
        author: user.login,
        source: 'cli',
        text: text,
        at: 4500,
      ),
    ];
    if (echoRepliesToConversation) {
      final target = to ?? (replyToId != null ? 'main' : ticketId);
      final nextConvId = currentConversation.isEmpty
          ? 1
          : currentConversation.last.id + 1;
      currentConversation = [
        ...currentConversation,
        ConversationItemView(
          id: nextConvId,
          speaker: 'person',
          author: user.login,
          source: 'gui',
          text: text,
          at: 4500,
          ticketId: ticketId,
          replyToId: replyToId,
          to: target,
        ),
      ];
    }
    return AskResult(
      disposition: 'fanned_out',
      triggerId: 'cli:reply:$requestId',
      ticketId: ticketId,
      cursor: cursorBefore,
    );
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
    calls.add('reopen:$ticketId:$text');
    if (clearPermissionMode) {
      calls.add('reopen-permission:clear');
    } else if (permissionMode != null && permissionMode.isNotEmpty) {
      calls.add('reopen-permission:$permissionMode');
    }
    if (clearSandboxPolicy) {
      calls.add('reopen-sandbox:clear');
    } else if (sandboxPolicy != null && sandboxPolicy.isNotEmpty) {
      calls.add('reopen-sandbox:$sandboxPolicy');
    }
    if (clearEffort) {
      calls.add('reopen-effort:clear');
    } else if (effort != null && effort.isNotEmpty) {
      calls.add('reopen-effort:$effort');
    }
    if (images != null && images.isNotEmpty) {
      calls.add('reopen-images:${images.length}');
    }
    currentTickets = currentTickets.map((t) {
      if (t.id != ticketId) return t;
      return TicketSummary(
        id: t.id,
        shortName: t.shortName,
        title: t.title,
        scope: t.scope,
        project: t.project,
        source: t.source,
        role: t.role,
        phase: TicketPhase.working,
        follows: t.follows,
        endedReason: null,
      );
    }).toList();
    if (!echoRepliesToConversation) {
      final target = to ?? (replyToId != null ? 'main' : ticketId);
      final nextConvId = currentConversation.isEmpty
          ? 1
          : currentConversation.last.id + 1;
      currentConversation = [
        ...currentConversation,
        ConversationItemView(
          id: nextConvId,
          speaker: 'person',
          author: user.login,
          source: 'gui',
          text: text,
          at: 4500,
          ticketId: ticketId,
          replyToId: replyToId,
          to: target,
        ),
      ];
    }
    return reply(
      ticketId: ticketId,
      text: text,
      requestId: requestId,
      replyToId: replyToId,
      to: to,
    );
  }

  @override
  Future<void> stopTicket({required String ticketId, String? reason}) async {
    calls.add('stop:$ticketId');
    final target = currentTickets.where((t) => t.id == ticketId).firstOrNull;
    if (target == null) {
      throw const SuperAgentApiException(404, 'ticket not found');
    }
    currentTickets = currentTickets.map((t) {
      if (t.id != ticketId) return t;
      return t.copyWith(
        phase: TicketPhase.personAnswer,
        statusReason: 'stopped',
        statusDetail: reason ?? '已手动停止',
        canRetry: true,
      );
    }).toList();
  }

  final List<({String ticketId, String inputId, String text})>
  updateQueuedInputRequests = [];
  final List<({String ticketId, String inputId})> cancelQueuedInputRequests =
      [];
  final List<({String ticketId, String? reason})> redirectTicketRequests = [];
  SuperAgentApiException? nextQueuedInputError;

  @override
  Future<List<TicketInput>> updateQueuedInput({
    required String ticketId,
    required String inputId,
    required String text,
  }) async {
    calls.add('inputs/update:$ticketId:$inputId');
    updateQueuedInputRequests.add((
      ticketId: ticketId,
      inputId: inputId,
      text: text,
    ));
    final err = nextQueuedInputError;
    if (err != null) {
      nextQueuedInputError = null;
      throw err;
    }
    final target = currentTickets.where((t) => t.id == ticketId).firstOrNull;
    if (target == null) {
      throw const SuperAgentApiException(404, 'no such ticket');
    }
    final list = List<TicketInput>.from(ticketInputs[ticketId] ?? const []);
    final idx = list.indexWhere((i) => i.id == inputId);
    if (idx < 0) {
      throw const SuperAgentApiException(404, 'no such queued message', {
        'code': 'INPUT_NOT_FOUND',
      });
    }
    final existing = list[idx];
    if (existing.assignmentId != null) {
      throw const SuperAgentApiException(
        409,
        'that queued message has already been picked up by the active turn',
        {'code': 'INPUT_ALREADY_BOUND'},
      );
    }
    list[idx] = TicketInput(
      id: existing.id,
      author: existing.author,
      source: existing.source,
      text: text,
      title: existing.title,
      url: existing.url,
      assignmentId: existing.assignmentId,
      at: existing.at,
      images: existing.images,
    );
    ticketInputs[ticketId] = list;
    return List<TicketInput>.unmodifiable(list);
  }

  @override
  Future<List<TicketInput>> cancelQueuedInput({
    required String ticketId,
    required String inputId,
  }) async {
    calls.add('inputs/cancel:$ticketId:$inputId');
    cancelQueuedInputRequests.add((ticketId: ticketId, inputId: inputId));
    final err = nextQueuedInputError;
    if (err != null) {
      nextQueuedInputError = null;
      throw err;
    }
    final target = currentTickets.where((t) => t.id == ticketId).firstOrNull;
    if (target == null) {
      throw const SuperAgentApiException(404, 'no such ticket');
    }
    final list = List<TicketInput>.from(ticketInputs[ticketId] ?? const []);
    final idx = list.indexWhere((i) => i.id == inputId);
    if (idx < 0) {
      throw const SuperAgentApiException(404, 'no such queued message', {
        'code': 'INPUT_NOT_FOUND',
      });
    }
    if (list[idx].assignmentId != null) {
      throw const SuperAgentApiException(
        409,
        'that queued message has already been picked up by the active turn',
        {'code': 'INPUT_ALREADY_BOUND'},
      );
    }
    list.removeAt(idx);
    ticketInputs[ticketId] = list;
    return List<TicketInput>.unmodifiable(list);
  }

  int _redirectSeq = 0;

  @override
  Future<List<TicketInput>> interruptAndRedirectTicket({
    required String ticketId,
    String? reason,
  }) async {
    calls.add('inputs/redirect:$ticketId');
    redirectTicketRequests.add((ticketId: ticketId, reason: reason));
    final err = nextQueuedInputError;
    if (err != null) {
      nextQueuedInputError = null;
      throw err;
    }
    final target = currentTickets.where((t) => t.id == ticketId).firstOrNull;
    if (target == null) {
      throw const SuperAgentApiException(404, 'no such ticket');
    }
    final list = List<TicketInput>.from(ticketInputs[ticketId] ?? const []);
    final hasPending = list.any(
      (i) => i.assignmentId == null && i.id.startsWith('input:'),
    );
    if (!hasPending) {
      throw const SuperAgentApiException(
        409,
        'no queued messages to redirect to',
        {'code': 'NO_PENDING_INPUTS'},
      );
    }
    final nextAssignmentId = 'A-redirect-${++_redirectSeq}';
    final updated = [
      for (final i in list)
        if (i.assignmentId == null && i.id.startsWith('input:'))
          TicketInput(
            id: i.id,
            author: i.author,
            source: i.source,
            text: i.text,
            title: i.title,
            url: i.url,
            assignmentId: nextAssignmentId,
            at: i.at,
            images: i.images,
          )
        else
          i,
    ];
    ticketInputs[ticketId] = updated;
    currentTickets = currentTickets.map((t) {
      if (t.id != ticketId) return t;
      return t.copyWith(phase: TicketPhase.working, clearStatusReason: true);
    }).toList();
    return List<TicketInput>.unmodifiable(updated);
  }

  final List<({String ticketId, bool fresh, String? profile})> retryRequests =
      [];

  @override
  Future<void> retryTicket({
    required String ticketId,
    bool fresh = false,
    String? profile,
  }) async {
    calls.add('retry:$ticketId');
    retryRequests.add((ticketId: ticketId, fresh: fresh, profile: profile));
    final target = currentTickets.where((t) => t.id == ticketId).firstOrNull;
    if (target == null) {
      throw const SuperAgentApiException(404, 'ticket not found');
    }
    currentTickets = currentTickets.map((t) {
      if (t.id != ticketId) return t;
      return t.copyWith(
        phase: TicketPhase.working,
        clearStatusReason: true,
        clearStatusDetail: true,
        canRetry: false,
      );
    }).toList();
  }

  @override
  Future<void> closeTicket({required String ticketId, String? reason}) async {
    calls.add('close:$ticketId');
    final target = currentTickets.where((t) => t.id == ticketId).firstOrNull;
    if (target == null) {
      throw const SuperAgentApiException(404, 'no such ticket');
    }
    if (closeForbiddenTicketIds.contains(ticketId)) {
      throw const SuperAgentApiException(
        403,
        'only the person who asked or an admin can close it',
      );
    }
    if (target.phase.isEnded || target.phase.isArchived) {
      throw const SuperAgentApiException(409, 'that ticket has already ended');
    }
    currentTickets = currentTickets.map((t) {
      if (t.id != ticketId) return t;
      return TicketSummary(
        id: t.id,
        shortName: t.shortName,
        title: t.title,
        scope: t.scope,
        project: t.project,
        source: t.source,
        role: t.role,
        phase: TicketPhase.ended,
        follows: t.follows,
        endedReason: reason ?? 'closed',
      );
    }).toList();
  }

  @override
  Future<void> archiveTicket({required String ticketId, String? reason}) async {
    calls.add('archive:$ticketId');
    final target = currentTickets.where((t) => t.id == ticketId).firstOrNull;
    if (target == null) {
      throw const SuperAgentApiException(404, 'ticket not found');
    }
    if (target.phase.isArchived) {
      throw const SuperAgentApiException(409, 'already_archived');
    }
    if (target.phase.isInProgress) {
      throw const SuperAgentApiException(409, 'in_progress');
    }
    currentTickets = currentTickets.map((t) {
      if (t.id != ticketId) return t;
      return TicketSummary(
        id: t.id,
        shortName: t.shortName,
        title: t.title,
        scope: t.scope,
        project: t.project,
        source: t.source,
        role: t.role,
        phase: TicketPhase.archived,
        follows: t.follows,
        endedReason: t.endedReason ?? 'closed',
        archivedBy: user.login,
        archivedAt: 5000,
        archivedReason: reason ?? 'archived',
      );
    }).toList();
  }

  Map<String, TicketCheckpointsSnapshot> checkpointsByTicket = {};
  Map<String, TicketCheckpointDiff> checkpointDiffsByKey = {};
  Future<TicketCheckpointDiff> Function(String ticketId, String checkpointId)?
  onCheckpointDiff;
  Exception? checkpointDiffError;
  Exception? rewindError;
  Exception? branchError;
  int _branchSeq = 0;

  final Map<String, List<TicketTodoItem>> ticketTodosByTicket = {};
  int _nextTodoSeq = 1;
  Object? ticketTodoError;

  @override
  Future<TicketTodosSnapshot> ticketTodos(String ticketId) async {
    calls.add('tickets/todos:$ticketId');
    if (ticketTodoError != null) throw ticketTodoError!;
    return TicketTodosSnapshot(
      ticketId: ticketId,
      todos: List<TicketTodoItem>.from(
        ticketTodosByTicket[ticketId] ?? const [],
      ),
    );
  }

  @override
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> createTicketTodo({
    required String ticketId,
    required String content,
    String? status,
  }) async {
    calls.add('tickets/todos/create:$ticketId');
    if (ticketTodoError != null) throw ticketTodoError!;
    final list = ticketTodosByTicket.putIfAbsent(ticketId, () => []);
    if (list.length >= TicketTodoItem.maxItems) {
      throw const SuperAgentApiException(
        400,
        'workspace todo limit reached (max 50 items)',
      );
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final item = TicketTodoItem(
      id: 'todo-${_nextTodoSeq++}',
      ticketId: ticketId,
      content: content.trim(),
      status: status ?? 'pending',
      source: 'user',
      sortOrder: list.length,
      createdAt: now,
      updatedAt: now,
    );
    list.add(item);
    _syncTicketTodoCounts(ticketId, list);
    return (item: item, todos: List<TicketTodoItem>.from(list));
  }

  @override
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> updateTicketTodo({
    required String ticketId,
    required String id,
    String? content,
    String? status,
  }) async {
    calls.add('tickets/todos/update:$ticketId:$id');
    if (ticketTodoError != null) throw ticketTodoError!;
    final list = ticketTodosByTicket.putIfAbsent(ticketId, () => []);
    final idx = list.indexWhere((e) => e.id == id);
    if (idx < 0) {
      throw const SuperAgentApiException(404, 'todo not found');
    }
    final updated = list[idx].copyWith(
      content: content?.trim(),
      status: status,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    list[idx] = updated;
    _syncTicketTodoCounts(ticketId, list);
    return (item: updated, todos: List<TicketTodoItem>.from(list));
  }

  @override
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> toggleTicketTodo({
    required String ticketId,
    required String id,
  }) async {
    calls.add('tickets/todos/toggle:$ticketId:$id');
    if (ticketTodoError != null) throw ticketTodoError!;
    final list = ticketTodosByTicket.putIfAbsent(ticketId, () => []);
    final idx = list.indexWhere((e) => e.id == id);
    if (idx < 0) {
      throw const SuperAgentApiException(404, 'todo not found');
    }
    final cur = list[idx];
    final nextStatus = cur.isCompleted ? 'pending' : 'completed';
    final updated = cur.copyWith(
      status: nextStatus,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    list[idx] = updated;
    _syncTicketTodoCounts(ticketId, list);
    return (item: updated, todos: List<TicketTodoItem>.from(list));
  }

  @override
  Future<List<TicketTodoItem>> deleteTicketTodo({
    required String ticketId,
    required String id,
  }) async {
    calls.add('tickets/todos/delete:$ticketId:$id');
    if (ticketTodoError != null) throw ticketTodoError!;
    final list = ticketTodosByTicket.putIfAbsent(ticketId, () => []);
    list.removeWhere((e) => e.id == id);
    _syncTicketTodoCounts(ticketId, list);
    return List<TicketTodoItem>.from(list);
  }

  void _syncTicketTodoCounts(String ticketId, List<TicketTodoItem> list) {
    final openCount = list.where((e) => !e.isCompleted).length;
    currentTickets = currentTickets
        .map(
          (t) => t.id == ticketId
              ? t.copyWith(
                  openTodoCount: openCount,
                  totalTodoCount: list.length,
                )
              : t,
        )
        .toList();
  }

  @override
  Future<TicketCheckpointsSnapshot> ticketCheckpoints(String ticketId) async {
    calls.add('tickets/checkpoints:$ticketId');
    return checkpointsByTicket[ticketId] ??
        TicketCheckpointsSnapshot(
          ticketId: ticketId,
          isGitWorkspace: true,
          hasUncommittedChanges: false,
          checkpoints: const [],
        );
  }

  @override
  Future<TicketCheckpointDiff> ticketCheckpointDiff({
    required String ticketId,
    required String checkpointId,
  }) async {
    calls.add('tickets/checkpoint-diff:$ticketId:$checkpointId');
    if (onCheckpointDiff != null) {
      return onCheckpointDiff!(ticketId, checkpointId);
    }
    if (checkpointDiffError != null) throw checkpointDiffError!;
    return checkpointDiffsByKey['$ticketId:$checkpointId'] ??
        TicketCheckpointDiff(
          ticketId: ticketId,
          checkpointId: checkpointId,
          files: const [],
          totalAdditions: 0,
          totalDeletions: 0,
        );
  }

  @override
  Future<TicketRewindResult> rewindTicket({
    required String ticketId,
    String? checkpointId,
  }) async {
    calls.add('tickets/rewind:$ticketId:${checkpointId ?? 'latest'}');
    if (rewindError != null) throw rewindError!;
    final snapshot = await ticketCheckpoints(ticketId);
    if (!snapshot.isGitWorkspace) {
      throw const SuperAgentApiException(
        400,
        'checkpoints require a Git workspace',
      );
    }
    final target = checkpointId == null
        ? snapshot.checkpoints.firstOrNull
        : snapshot.checkpoints.where((c) => c.id == checkpointId).firstOrNull;
    if (target == null) {
      throw const SuperAgentApiException(404, 'checkpoint not found');
    }
    final safety = TicketCheckpointView(
      id: 'cp_safety_${snapshot.checkpoints.length + 1}',
      ticketId: ticketId,
      ref: 'refs/superagent/checkpoints/$ticketId/cp_safety',
      kind: 'pre_rewind',
      createdAt: target.createdAt + 1000,
    );
    checkpointsByTicket[ticketId] = TicketCheckpointsSnapshot(
      ticketId: ticketId,
      isGitWorkspace: true,
      hasUncommittedChanges: false,
      checkpoints: [safety, ...snapshot.checkpoints],
    );
    return TicketRewindResult(
      ticketId: ticketId,
      restoredCheckpoint: target,
      safetyCheckpoint: safety,
    );
  }

  @override
  Future<TicketBranchResult> branchTicket({
    required String ticketId,
    String? checkpointId,
    String? name,
    String? prompt,
  }) async {
    calls.add(
      'tickets/branch:$ticketId:${checkpointId ?? 'latest'}:${name ?? ''}',
    );
    if (branchError != null) throw branchError!;
    final parent = currentTickets.where((t) => t.id == ticketId).firstOrNull;
    if (parent == null) {
      throw const SuperAgentApiException(404, 'no such ticket');
    }
    if (parent.phase.isWorking) {
      throw const SuperAgentApiException(
        409,
        'ticket is currently running; stop it first before branching',
      );
    }
    _branchSeq++;
    final childId = 'T-branch-$_branchSeq';
    final shortName = (name != null && name.trim().isNotEmpty)
        ? name.trim()
        : '${parent.shortName}-branch-$_branchSeq';
    final child = TicketSummary(
      id: childId,
      shortName: shortName,
      title: shortName,
      scope: parent.scope,
      projectId: parent.projectId,
      project: parent.project,
      source: parent.source,
      role: parent.role,
      phase: prompt != null && prompt.trim().isNotEmpty
          ? TicketPhase.working
          : TicketPhase.idle,
      parentTicketId: parent.id,
      branchedFromCheckpointId: checkpointId,
      createdAt: DateTime.now().millisecondsSinceEpoch,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    currentTickets = [child, ...currentTickets];
    final parentMessages = ticketMessages[parent.id];
    if (parentMessages != null) {
      ticketMessages[childId] = List<TicketMessage>.from(parentMessages);
    }
    final parentInputs = ticketInputs[parent.id];
    if (parentInputs != null) {
      ticketInputs[childId] = List<TicketInput>.from(parentInputs);
    }
    return TicketBranchResult(
      ticket: child,
      parentTicketId: parent.id,
      branchedFromCheckpointId: checkpointId,
    );
  }

  @override
  Future<void> unarchiveTicket({required String ticketId}) async {
    calls.add('unarchive:$ticketId');
    final target = currentTickets.where((t) => t.id == ticketId).firstOrNull;
    if (target == null) {
      throw const SuperAgentApiException(404, 'ticket not found');
    }
    if (!target.phase.isArchived) {
      throw const SuperAgentApiException(409, 'not_archived');
    }
    currentTickets = currentTickets.map((t) {
      if (t.id != ticketId) return t;
      return TicketSummary(
        id: t.id,
        shortName: t.shortName,
        title: t.title,
        scope: t.scope,
        project: t.project,
        source: t.source,
        role: t.role,
        phase: TicketPhase.ended,
        follows: t.follows,
        endedReason: t.endedReason ?? 'closed',
      );
    }).toList();
  }

  @override
  Future<void> addFeedback({
    required String ref,
    required String label,
    String? note,
  }) async {
    calls.add('feedback:$ref:$label');
  }

  @override
  Future<List<TraceEntryView>> trace(String ref, {int? sinceSeq}) async {
    calls.add(
      sinceSeq == null ? 'trace:$ref' : 'trace:$ref:sinceSeq=$sinceSeq',
    );
    final all = ticketTraces.containsKey(ref)
        ? List<TraceEntryView>.of(ticketTraces[ref]!)
        : [
            TraceEntryView(
              seq: 1,
              at: 1000,
              kind: 'ticket.created',
              ticketId: ref,
              data: const {'shortName': 'fix-claude-usage'},
            ),
            TraceEntryView(
              seq: 2,
              at: 2000,
              kind: 'assignment.ended',
              ticketId: ref,
              assignmentId: 'A-1',
              data: const {'durationMs': 4200, 'costUsd': 0.04},
            ),
          ];
    if (sinceSeq == null) return all;
    return all.where((e) => e.seq > sinceSeq).toList();
  }

  @override
  Future<WhyExplanation> why(String ref) async {
    calls.add('why:$ref');
    return WhyExplanation(
      ref: ref,
      outcome: 'accepted',
      triggerId: 'cli:ask:r-1',
      ticketId: ref,
    );
  }

  @override
  Future<TraceEntryView> runArchive(String assignmentId) async {
    calls.add('run:$assignmentId');
    final custom = runArchives[assignmentId];
    if (custom != null) return custom;
    return TraceEntryView(
      seq: 2,
      at: 2000,
      kind: 'assignment.ended',
      assignmentId: assignmentId,
      data: const {'durationMs': 4200},
    );
  }

  @override
  Future<RunStreamChunk> runStream(
    String assignmentId, {
    int offset = 0,
    int stderrOffset = 0,
    int? maxBytes,
    int? maxLines,
  }) async {
    calls.add('run/stream:$assignmentId:$offset:$stderrOffset');
    final handler = onRunStream;
    if (handler != null) {
      return handler(assignmentId, offset, stderrOffset);
    }
    final custom = runStreams[assignmentId];
    if (custom != null) return custom;
    return RunStreamChunk(
      assignmentId: assignmentId,
      running: false,
      restricted: false,
      events: const [],
      stderr: '',
      nextOffset: offset,
      nextStderrOffset: stderrOffset,
    );
  }

  @override
  Future<SessionContextView> fetchContext({String target = 'main'}) async {
    calls.add('context:$target');
    final custom = contextSnapshots[target];
    if (custom != null) return custom;
    return SessionContextView(
      target: target,
      role: target == 'main' ? 'router' : 'coder',
      provider: 'anthropic',
      modelId: 'claude-sonnet-5-5',
      contextWindow: 200000,
      estimatedTokens: 1200,
      utilizationRatio: 0.006,
      stable: const ContextZoneView(
        totalTokens: 900,
        sections: [
          ContextSectionView(
            id: 'base',
            label: '协议与安全红线',
            tokens: 500,
            text: 'Protocol rules.',
          ),
          ContextSectionView(
            id: 'persona',
            label: '角色定义与职责',
            tokens: 400,
            text: 'Role instructions.',
          ),
        ],
      ),
      adaptive: const ContextZoneView(
        totalTokens: 300,
        sections: [
          ContextSectionView(
            id: 'steps',
            label: '当前工单阶段与执行步骤',
            tokens: 300,
            text: 'Phase: working',
          ),
        ],
      ),
      cacheStats: const ContextCacheStatsView(
        cacheReadTokens: 800,
        cacheWriteTokens: 200,
        hitRate: 0.8,
      ),
    );
  }

  @override
  Future<SessionContextView?> compactMainSession({String? instructions}) async {
    calls.add('compactMainSession');
    return fetchContext(target: 'main');
  }

  @override
  Future<void> setSnooze({
    required String targetKind,
    required String targetId,
    int? snoozedUntil,
  }) async {
    calls.add('snooze:$targetKind:$targetId:${snoozedUntil ?? 'clear'}');
    if (snoozedUntil != null) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      const maxDurationMs = 30 * 24 * 60 * 60 * 1000;
      if (snoozedUntil <= nowMs) {
        throw const SuperAgentApiException(
          400,
          'snoozedUntil must be in the future',
        );
      }
      if (snoozedUntil - nowMs > maxDurationMs) {
        throw const SuperAgentApiException(
          400,
          'snooze duration cannot exceed 30 days',
        );
      }
    }
    if (targetKind == 'ticket') {
      currentTickets = [
        for (final t in currentTickets)
          t.id == targetId
              ? t.copyWith(
                  snoozedUntil: snoozedUntil,
                  clearSnoozedUntil: snoozedUntil == null,
                )
              : t,
      ];
      emitHubChange('snooze', ticketId: targetId);
      return;
    }
    if (targetKind == 'plan') {
      final pid = int.tryParse(targetId);
      currentPlans = [
        for (final p in currentPlans)
          if (p.id == pid || p.slug == targetId)
            PlanDetailView(
              id: p.id,
              slug: p.slug,
              title: p.title,
              summary: p.summary,
              status: p.status,
              projectId: p.projectId,
              project: p.project,
              authorRole: p.authorRole,
              orchestratorRoleId: p.orchestratorRoleId,
              orchestratorRole: p.orchestratorRole,
              sessionId: p.sessionId,
              sessionActive: p.sessionActive,
              pendingReapprovalReason: p.pendingReapprovalReason,
              planningTicketId: p.planningTicketId,
              initiator: p.initiator,
              version: p.version,
              syncToProjectFile: p.syncToProjectFile,
              stepCount: p.stepCount,
              expandedStepCount: p.expandedStepCount,
              completedTaskCount: p.completedTaskCount,
              totalTaskCount: p.totalTaskCount,
              backlogTaskCount: p.backlogTaskCount,
              needsAttentionCount: p.needsAttentionCount,
              artifactCount: p.artifactCount,
              roles: p.roles,
              createdAt: p.createdAt,
              updatedAt: p.updatedAt,
              archivedAt: p.archivedAt,
              snoozedUntil: snoozedUntil,
              bodyMarkdown: p.bodyMarkdown,
              completionSummary: p.completionSummary,
              completedAt: p.completedAt,
              durationMs: p.durationMs,
              steps: p.steps,
              tasks: p.tasks,
              artifacts: p.artifacts,
              stepReports: p.stepReports,
              roleDetails: p.roleDetails,
              timeline: p.timeline,
            )
          else
            p,
      ];
      emitHubChange('snooze', planId: pid);
      return;
    }
    if (targetKind == 'question') {
      String? ticketId;
      int? planId;
      currentQuestions = [
        for (final q in currentQuestions)
          if (q.questionId == targetId)
            (() {
              ticketId ??= q.ticketId;
              planId ??= q.planId;
              return q.copyWith(
                snoozedUntil: snoozedUntil,
                clearSnoozedUntil: snoozedUntil == null,
              );
            })()
          else
            q,
      ];
      currentConversation = [
        for (final item in currentConversation)
          if (item.questionCard?.questionId == targetId)
            (() {
              ticketId ??= item.questionCard!.ticketId;
              planId ??= item.questionCard!.planId;
              return item.copyWith(
                questionCard: item.questionCard!.copyWith(
                  snoozedUntil: snoozedUntil,
                  clearSnoozedUntil: snoozedUntil == null,
                ),
              );
            })()
          else
            item,
      ];
      emitHubChange(
        'snooze',
        questionId: targetId,
        ticketId: ticketId,
        planId: planId,
      );
    }
  }

  final List<
    ({
      String? ticketId,
      int? planId,
      String? project,
      String? query,
      int? limit,
      bool? includeBody,
      int? reportId,
    })
  >
  deliverablesCalls = [];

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
    calls.add('deliverables:${ticketId ?? '*'}');
    deliverablesCalls.add((
      ticketId: ticketId,
      planId: planId,
      project: project,
      query: query,
      limit: limit,
      includeBody: includeBody,
      reportId: reportId,
    ));
    if (deliverablesError != null) {
      throw deliverablesError!;
    }
    Iterable<DeliverableView> items = currentDeliverables;
    if (planId != null) {
      items = items.where((d) => d.planId == null || d.planId == planId);
    }
    if (reportId != null) {
      items = items.where((d) => d.reportId == reportId);
    } else if (ticketId != null && ticketId.isNotEmpty) {
      items = items.where((d) => d.ticketId == ticketId);
    }
    final trimmedProject = project?.trim().toLowerCase() ?? '';
    if (trimmedProject.isNotEmpty) {
      items = items.where(
        (d) =>
            (d.project?.trim().toLowerCase() == trimmedProject) ||
            (d.projectId?.trim().toLowerCase() == trimmedProject),
      );
    }
    final trimmedQuery = query?.trim().toLowerCase() ?? '';
    if (trimmedQuery.isNotEmpty) {
      bool fieldContains(String? value) =>
          value != null && value.toLowerCase().contains(trimmedQuery);
      items = items.where((d) {
        if (d.kind == 'handoff') return false;
        if (fieldContains(d.title) ||
            fieldContains(d.ticketTitle) ||
            fieldContains(d.ticketId) ||
            fieldContains(d.project) ||
            fieldContains(d.role) ||
            fieldContains(d.planTitle) ||
            fieldContains(d.planSlug) ||
            fieldContains(d.kind) ||
            fieldContains(d.pr) ||
            fieldContains(d.filePath) ||
            fieldContains(d.body)) {
          return true;
        }
        for (final f in d.files) {
          if (fieldContains(f)) return true;
        }
        for (final l in d.links) {
          if (fieldContains(l)) return true;
        }
        return false;
      });
    }
    if (limit != null && limit > 0) {
      items = items.take(limit);
    }
    if (includeBody == false) {
      return items
          .map(
            (d) => d.copyWithBody(
              null,
              hasBody:
                  d.hasBody || (d.body != null && d.body!.trim().isNotEmpty),
            ),
          )
          .toList();
    }
    return List.unmodifiable(items.toList());
  }

  @override
  Future<({int autoArchiveDays, String controlConfirmMode, bool configurable})>
  hubSettings() async {
    calls.add('settings');
    if (onHubSettings != null) {
      return onHubSettings!();
    }
    if (hubSettingsError != null) {
      throw hubSettingsError!;
    }
    return (
      autoArchiveDays: currentAutoArchiveDays,
      controlConfirmMode: currentControlConfirmMode,
      configurable: autoArchiveConfigurable,
    );
  }

  @override
  Future<({int autoArchiveDays, String controlConfirmMode})> saveHubSettings({
    int? autoArchiveDays,
    String? controlConfirmMode,
  }) async {
    if (autoArchiveDays != null) {
      calls.add('settings/save:$autoArchiveDays');
      currentAutoArchiveDays = autoArchiveDays;
    }
    if (controlConfirmMode != null) {
      calls.add('settings/save:mode=$controlConfirmMode');
      currentControlConfirmMode = controlConfirmMode;
      savedControlConfirmModes.add(controlConfirmMode);
    }
    return (
      autoArchiveDays: currentAutoArchiveDays,
      controlConfirmMode: currentControlConfirmMode,
    );
  }

  @override
  Future<ControlProposalCardMeta> confirmProposal(String proposalId) async {
    calls.add('proposals/confirm:$proposalId');
    confirmedProposalIds.add(proposalId);
    return ControlProposalCardMeta(
      proposalId: proposalId,
      domain: 'projects',
      action: 'delete',
      riskLevel: 'L2',
      status: 'applied',
      summary: '已应用',
      resolvedAt: DateTime.now().millisecondsSinceEpoch,
      resolvedBy: user.login,
    );
  }

  @override
  Future<ControlProposalCardMeta> cancelProposal(String proposalId) async {
    calls.add('proposals/cancel:$proposalId');
    cancelledProposalIds.add(proposalId);
    return ControlProposalCardMeta(
      proposalId: proposalId,
      domain: 'projects',
      action: 'delete',
      riskLevel: 'L2',
      status: 'rejected',
      summary: '已取消',
      resolvedAt: DateTime.now().millisecondsSinceEpoch,
      resolvedBy: user.login,
    );
  }

  @override
  Future<QuestionCardMeta> answerQuestion({
    required String questionId,
    required List<QuestionAnswerMeta> answers,
    QuestionRememberOption? remember,
  }) async {
    calls.add('questions/answer:$questionId');
    if (answerQuestionError != null) {
      throw answerQuestionError!;
    }
    answeredQuestions.add((
      questionId: questionId,
      answers: answers,
      remember: remember,
    ));
    final now = DateTime.now().millisecondsSinceEpoch;
    QuestionCardMeta? resolved;
    currentConversation = [
      for (final item in currentConversation)
        if (item.questionCard?.questionId == questionId)
          (() {
            final next = item.questionCard!.copyWith(
              status: 'answered',
              answers: answers,
              answeredBy: user.login,
              answeredAt: now,
            );
            resolved = next;
            return item.copyWith(questionCard: next);
          })()
        else
          item,
    ];
    if (remember != null) {
      final scopeId =
          remember.scopeId?.trim() ??
          (remember.scopeKind == 'plan' && resolved?.planId != null
              ? '${resolved!.planId}'
              : remember.scopeKind == 'role'
              ? (resolved?.role ?? '')
              : '');
      final key = (remember.key != null && remember.key!.trim().isNotEmpty)
          ? remember.key!.trim()
          : 'plan.q_$questionId';
      final abstractText =
          (remember.abstractText != null &&
              remember.abstractText!.trim().isNotEmpty)
          ? remember.abstractText!.trim()
          : answers.map((a) => a.text ?? a.selectedKeys.join(',')).join(' | ');
      final nextId = _nextMemoryId++;
      currentMemories = [
        MemoryEntryView(
          id: nextId,
          horizon: remember.scopeKind == 'plan' ? 'short' : 'long',
          scopeKind: remember.scopeKind,
          scopeId: remember.scopeKind == 'global' ? '' : scopeId,
          trust: 'confirmed',
          key: key,
          abstractText: abstractText,
          sourceKind: 'question',
          sourceRef: questionId,
          createdBy: user.login,
          createdAt: now,
          updatedAt: now,
        ),
        ...currentMemories,
      ];
      emitHubChange('memory', memoryId: nextId);
    }
    final out =
        resolved ??
        QuestionCardMeta(
          questionId: questionId,
          callerKind: 'router',
          questions: const [],
          status: 'answered',
          answers: answers,
          answeredBy: user.login,
          answeredAt: now,
        );
    emitHubChange(
      'question',
      ticketId: out.ticketId,
      planId: out.planId,
      questionId: questionId,
    );
    return out;
  }

  /// What the Hub's `questions` list returns; tests seed it directly.
  List<QuestionCardMeta> currentQuestions = [];
  Object? questionsError;

  @override
  Future<List<QuestionCardMeta>> questions({String status = 'pending'}) async {
    calls.add('questions:$status');
    if (questionsError != null) throw questionsError!;
    return List.unmodifiable(currentQuestions.where((q) => q.status == status));
  }

  @override
  Future<QuestionCardMeta> dismissQuestion(String questionId) async {
    calls.add('questions/dismiss:$questionId');
    if (dismissQuestionError != null) {
      throw dismissQuestionError!;
    }
    dismissedQuestionIds.add(questionId);
    final now = DateTime.now().millisecondsSinceEpoch;
    QuestionCardMeta? resolved;
    currentConversation = [
      for (final item in currentConversation)
        if (item.questionCard?.questionId == questionId)
          (() {
            final next = item.questionCard!.copyWith(
              status: 'dismissed',
              answeredBy: user.login,
              answeredAt: now,
            );
            resolved = next;
            return item.copyWith(questionCard: next);
          })()
        else
          item,
    ];
    final out =
        resolved ??
        QuestionCardMeta(
          questionId: questionId,
          callerKind: 'router',
          questions: const [],
          status: 'dismissed',
          answeredBy: user.login,
          answeredAt: now,
        );
    emitHubChange(
      'question',
      ticketId: out.ticketId,
      planId: out.planId,
      questionId: questionId,
    );
    return out;
  }

  List<HookConfigView> currentHooks = [];
  bool hooksConfigurable = true;
  int? hooksStatusCode;
  List<HookRunView> currentHookRuns = [];
  Map<String, String> hookRunLogs = {};

  @override
  Future<({List<HookConfigView> hooks, bool configurable})> hooks({
    String? projectId,
    String? project,
  }) async {
    calls.add('hooks');
    if (hooksStatusCode != null) {
      throw SuperAgentApiException(hooksStatusCode!, 'no such endpoint');
    }
    final filtered = currentHooks.where((h) {
      if (projectId == null && project == null) return true;
      if (h.scope != 'project') return false;
      if (projectId != null && h.projectId == projectId) return true;
      if (project != null && h.project == project) return true;
      return false;
    }).toList();
    return (
      hooks: List<HookConfigView>.unmodifiable(filtered),
      configurable: hooksConfigurable,
    );
  }

  @override
  Future<List<HookConfigView>> saveHook(
    HookConfigView hook, {
    String? renameFrom,
  }) async {
    calls.add('hooks/save:${hook.id}');
    final targetId = renameFrom ?? hook.id;
    final idx = currentHooks.indexWhere((h) => h.id == targetId);
    if (idx >= 0) {
      currentHooks = [...currentHooks]..[idx] = hook;
    } else {
      currentHooks = [...currentHooks, hook];
    }
    return List<HookConfigView>.unmodifiable(currentHooks);
  }

  @override
  Future<List<HookConfigView>> deleteHook(String id) async {
    calls.add('hooks/delete:$id');
    currentHooks = currentHooks.where((h) => h.id != id).toList();
    return List<HookConfigView>.unmodifiable(currentHooks);
  }

  @override
  Future<List<HookRunView>> hookRuns({
    int? planId,
    String? hookId,
    String? projectId,
    String? status,
    int? limit,
  }) async {
    calls.add('hooks/runs');
    if (hooksStatusCode != null) {
      throw SuperAgentApiException(hooksStatusCode!, 'no such endpoint');
    }
    return currentHookRuns.where((r) {
      if (planId != null && r.planId != planId) return false;
      if (hookId != null && r.hookId != hookId) return false;
      if (projectId != null && r.projectId != projectId) return false;
      if (status != null && r.status != status) return false;
      return true;
    }).toList();
  }

  @override
  Future<HookRunLogView> hookRunLog(String runId, {int? tailBytes}) async {
    calls.add('hooks/run-log:$runId');
    return HookRunLogView(
      runId: runId,
      logPath: '/tmp/.hooks/$runId.log',
      content: hookRunLogs[runId] ?? 'ok\n',
      truncated: false,
    );
  }

  @override
  Future<HookRunView> retryHookRun(String runId) async {
    calls.add('hooks/retry:$runId');
    final orig = currentHookRuns.firstWhere((r) => r.id == runId);
    final retried = HookRunView(
      id: '${orig.id}_retry',
      hookId: orig.hookId,
      hookName: orig.hookName,
      sourceScope: orig.sourceScope,
      event: orig.event,
      entityId: orig.entityId,
      planId: orig.planId,
      planSlug: orig.planSlug,
      projectId: orig.projectId,
      project: orig.project,
      command: orig.command,
      cwd: orig.cwd,
      status: 'pending',
      retryOfRunId: orig.id,
      createdAt: orig.createdAt + 1000,
    );
    currentHookRuns = [retried, ...currentHookRuns];
    return retried;
  }

  @override
  Future<HookTestResultView> testHook({
    String? id,
    HookConfigView? hook,
    String? event,
  }) async {
    calls.add('hooks/test:${id ?? hook?.id ?? ''}');
    if (onTestHook != null) {
      return onTestHook!(id: id, hook: hook, event: event);
    }
    return nextHookTestResult ??
        HookTestResultView(
          ok: true,
          hookId: id ?? hook?.id ?? 'dry-run-hook',
          hookName: hook?.name ?? id ?? 'Dry-run Hook',
          event: event ?? hook?.on.firstOrNull ?? 'plan.completed',
          cwd: '/tmp/driver',
          status: 'succeeded',
          exitCode: 0,
          durationMs: 142,
          timedOut: false,
          stdout: 'OK: hook script verified\n',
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
    calls.add('plans/hooks/save:$planRef:$hookId');
    final existing = _findPlan(planRef)!;
    final list = [...existing.hooks];
    final idx = list.indexWhere((h) => h.id == hookId);
    final prev = idx >= 0 ? list[idx] : null;
    final updatedHook = ResolvedPlanHookView(
      id: hookId,
      name: name ?? prev?.name ?? hookId,
      sourceScope: prev?.sourceScope ?? (kind == 'custom' ? 'plan' : 'project'),
      overridden: kind == 'override',
      enabled: enabled ?? prev?.enabled ?? true,
      on: on ?? prev?.on ?? const ['plan.completed'],
      priority: priority ?? prev?.priority ?? 100,
      command: command ?? prev?.command ?? '',
      cwd: cwd ?? prev?.cwd ?? 'project',
      timeoutMs: timeoutMs ?? prev?.timeoutMs ?? 60000,
      visibility: visibility ?? prev?.visibility ?? 'summary',
      vars: vars ?? prev?.vars ?? const {},
      origin: 'user',
      approved: true,
      requiresApproval: false,
    );
    if (idx >= 0) {
      list[idx] = updatedHook;
    } else {
      list.add(updatedHook);
    }
    final updatedPlan = PlanDetailView(
      id: existing.id,
      slug: existing.slug,
      title: existing.title,
      summary: existing.summary,
      bodyMarkdown: existing.bodyMarkdown,
      status: existing.status,
      projectId: existing.projectId,
      project: existing.project,
      initiator: existing.initiator,
      version: existing.version,
      steps: existing.steps,
      tasks: existing.tasks,
      artifacts: existing.artifacts,
      stepReports: existing.stepReports,
      roleDetails: existing.roleDetails,
      timeline: existing.timeline,
      hooks: list,
      hookRuns: existing.hookRuns,
      targets: existing.targets,
      hookVars: existing.hookVars,
    );
    currentPlans = currentPlans
        .map((p) => p.id == existing.id ? updatedPlan : p)
        .toList();
    return (hooks: list);
  }

  @override
  Future<({bool deleted, List<ResolvedPlanHookView> hooks})> deletePlanHook({
    required Object planRef,
    required String hookId,
  }) async {
    calls.add('plans/hooks/delete:$planRef:$hookId');
    final existing = _findPlan(planRef)!;
    final list = existing.hooks.where((h) => h.id != hookId).toList();
    final updatedPlan = PlanDetailView(
      id: existing.id,
      slug: existing.slug,
      title: existing.title,
      summary: existing.summary,
      bodyMarkdown: existing.bodyMarkdown,
      status: existing.status,
      projectId: existing.projectId,
      project: existing.project,
      initiator: existing.initiator,
      version: existing.version,
      steps: existing.steps,
      tasks: existing.tasks,
      artifacts: existing.artifacts,
      stepReports: existing.stepReports,
      roleDetails: existing.roleDetails,
      timeline: existing.timeline,
      hooks: list,
      hookRuns: existing.hookRuns,
      targets: existing.targets,
      hookVars: existing.hookVars,
    );
    currentPlans = currentPlans
        .map((p) => p.id == existing.id ? updatedPlan : p)
        .toList();
    return (deleted: list.length != existing.hooks.length, hooks: list);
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
    calls.add('plans/targets/save:$planRef:$key');
    final existing = _findPlan(planRef)!;
    final target = PlanTargetView(
      id: existing.targets.length + 1,
      planId: existing.id,
      key: key,
      path: path,
      kind: kind,
      note: note,
    );
    final list = [...existing.targets.where((t) => t.key != key), target];
    final updatedPlan = PlanDetailView(
      id: existing.id,
      slug: existing.slug,
      title: existing.title,
      summary: existing.summary,
      bodyMarkdown: existing.bodyMarkdown,
      status: existing.status,
      projectId: existing.projectId,
      project: existing.project,
      initiator: existing.initiator,
      version: existing.version,
      steps: existing.steps,
      tasks: existing.tasks,
      artifacts: existing.artifacts,
      stepReports: existing.stepReports,
      roleDetails: existing.roleDetails,
      timeline: existing.timeline,
      hooks: existing.hooks,
      hookRuns: existing.hookRuns,
      targets: list,
      hookVars: existing.hookVars,
    );
    currentPlans = currentPlans
        .map((p) => p.id == existing.id ? updatedPlan : p)
        .toList();
    return (target: target, targets: list);
  }

  @override
  Future<({bool removed, List<PlanTargetView> targets})> deletePlanTarget({
    required Object planRef,
    required String key,
  }) async {
    calls.add('plans/targets/delete:$planRef:$key');
    final existing = _findPlan(planRef)!;
    final list = existing.targets.where((t) => t.key != key).toList();
    final updatedPlan = PlanDetailView(
      id: existing.id,
      slug: existing.slug,
      title: existing.title,
      summary: existing.summary,
      bodyMarkdown: existing.bodyMarkdown,
      status: existing.status,
      projectId: existing.projectId,
      project: existing.project,
      initiator: existing.initiator,
      version: existing.version,
      steps: existing.steps,
      tasks: existing.tasks,
      artifacts: existing.artifacts,
      stepReports: existing.stepReports,
      roleDetails: existing.roleDetails,
      timeline: existing.timeline,
      hooks: existing.hooks,
      hookRuns: existing.hookRuns,
      targets: list,
      hookVars: existing.hookVars,
    );
    currentPlans = currentPlans
        .map((p) => p.id == existing.id ? updatedPlan : p)
        .toList();
    return (removed: list.length != existing.targets.length, targets: list);
  }

  int? governanceSummaryStatusCode;
  GovernanceSummaryView? governanceSummaryOverride;

  @override
  Future<({List<CronJobView> jobs, bool configurable})> cronJobs() async {
    calls.add('cron');
    return (
      jobs: List<CronJobView>.unmodifiable(currentCronJobs),
      configurable: cronConfigurable,
    );
  }

  @override
  Future<GovernanceSummaryView> governanceSummary() async {
    calls.add('governance/summary');
    if (governanceSummaryStatusCode != null) {
      throw SuperAgentApiException(
        governanceSummaryStatusCode!,
        'no such endpoint',
      );
    }
    if (governanceSummaryOverride != null) {
      return governanceSummaryOverride!;
    }
    final bySource = <String, GovernancePluginSourceDisplayView>{};
    for (final intg in currentIntegrations) {
      if (!intg.isPlugin) continue;
      final src = intg.pluginSourceName?.toLowerCase();
      if (src == null || src.isEmpty) continue;
      final display = intg.effectiveDisplay;
      bySource[src] = GovernancePluginSourceDisplayView(
        source: src,
        label: display?.label ?? intg.name,
        avatar: display?.avatar,
        accentColorHex: display?.accentColor,
        humanChannel: intg.status.pluginMeta?.humanChannel,
        integrationId: intg.id,
      );
    }
    return GovernanceSummaryView(
      cronCount: currentCronJobs.length,
      pendingWakeupCount: currentWakeups
          .where((w) => w.status == 'pending')
          .length,
      activeWatchCount: currentWatches
          .where((w) => w.status == 'active')
          .length,
      hooksSupported: hooksStatusCode != 404 && hooksStatusCode != 501,
      pluginSources: bySource.values.toList(growable: false),
    );
  }

  @override
  Future<List<CronJobView>> saveCronJob(
    CronJobView job, {
    String? renameFrom,
  }) async {
    calls.add('cron/save:${job.job}');
    final idx = currentCronJobs.indexWhere(
      (j) => j.job == (renameFrom ?? job.job),
    );
    final saved = job.copyWith(
      nextRuns: previewCronNextRunsLocal(
        job,
        DateTime.now(),
      ).runs.map((d) => d.millisecondsSinceEpoch).toList(),
    );
    if (idx >= 0) {
      currentCronJobs = [...currentCronJobs]..[idx] = saved;
    } else {
      currentCronJobs = [...currentCronJobs, saved];
    }
    return List<CronJobView>.unmodifiable(currentCronJobs);
  }

  @override
  Future<List<CronJobView>> deleteCronJob(String job) async {
    calls.add('cron/delete:$job');
    currentCronJobs = currentCronJobs.where((j) => j.job != job).toList();
    return List<CronJobView>.unmodifiable(currentCronJobs);
  }

  @override
  Future<({String triggerId, String job})> runCronJobNow(String job) async {
    calls.add('cron/run-now:$job');
    return (triggerId: 'cron:$job:manual:1', job: job);
  }

  @override
  Future<({List<LocalSkillSummaryView> skills, bool reloadable})>
  skills() async {
    calls.add('skills');
    return (
      skills: List<LocalSkillSummaryView>.unmodifiable(currentSkills),
      reloadable: skillsReloadable,
    );
  }

  @override
  Future<SkillFileView> readSkillFile({
    required String name,
    required String path,
  }) async {
    calls.add('skills/file:$name:$path');
    final content =
        skillFiles['$name:$path'] ?? '---\nname: $name\n---\n# $name\n';
    return SkillFileView(name: name, path: path, content: content);
  }

  @override
  Future<List<LocalSkillSummaryView>> reloadSkills() async {
    calls.add('skills/reload');
    return List<LocalSkillSummaryView>.unmodifiable(currentSkills);
  }

  @override
  Future<List<RuntimeProbeView>> probeRuntimes() async {
    calls.add('runtimes/probe');
    return List<RuntimeProbeView>.unmodifiable(currentRuntimeProbes);
  }

  @override
  Future<List<FleetProfileView>> profiles({String? nodeId}) async {
    calls.add('profiles');
    return List.unmodifiable(currentProfiles);
  }

  @override
  Future<List<DecisionLogEntryView>> decisionLog({
    String? scope,
    String? topic,
  }) async {
    calls.add('decision-log');
    return List.unmodifiable(currentDecisions);
  }

  @override
  Future<DecisionLogEntryView> addDecisionLog({
    required String kind,
    required String topic,
    required String quote,
    String? scope,
    String? ticketId,
  }) async {
    calls.add('decision-log/add:$kind:$topic');
    if (addDecisionError != null) {
      throw addDecisionError!;
    }
    final entry = DecisionLogEntryView(
      id: currentDecisions.length + 1,
      kind: kind,
      topic: topic,
      quote: quote,
      by: user.login,
      at: 9000,
    );
    currentDecisions = [...currentDecisions, entry];
    return entry;
  }

  @override
  Future<DecisionLogEntryView> updateDecisionLog({
    required int id,
    String? kind,
    String? topic,
    String? quote,
    String? scope,
  }) async {
    calls.add('decision-log/update:$id');
    if (addDecisionError != null) {
      throw addDecisionError!;
    }
    DecisionLogEntryView? updated;
    currentDecisions = currentDecisions.map((e) {
      if (e.id != id) return e;
      updated = DecisionLogEntryView(
        id: e.id,
        kind: kind ?? e.kind,
        topic: topic ?? e.topic,
        quote: quote ?? e.quote,
        by: e.by,
        scope: scope == null
            ? e.scope
            : (scope.trim().isEmpty ? null : scope.trim()),
        ticketId: e.ticketId,
        at: e.at,
      );
      return updated!;
    }).toList();
    if (updated == null) {
      throw const SuperAgentApiException(404, 'no such decision_log entry');
    }
    return updated!;
  }

  @override
  Future<void> deleteDecisionLog(int id) async {
    calls.add('decision-log/delete:$id');
    currentDecisions = currentDecisions.where((e) => e.id != id).toList();
  }

  final List<
    ({
      bool pendingPromotionOnly,
      bool includeArchived,
      bool includeContent,
      String? query,
    })
  >
  memoryRequests = [];
  Object? memoryDetailError;
  Future<void> Function(int id)? onMemoryDetailRequest;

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
    calls.add('memories');
    memoryRequests.add((
      pendingPromotionOnly: pendingPromotionOnly,
      includeArchived: includeArchived,
      includeContent: includeContent,
      query: query,
    ));
    final filtered = currentMemories.where((m) {
      if (m.status == 'deleted') return false;
      if (status != null) {
        if (m.status != status) return false;
      } else if (pendingPromotionOnly) {
        if (!m.hasPendingPromotion ||
            (m.status != 'active' && m.status != 'archived')) {
          return false;
        }
      } else if (!includeArchived && m.status != 'active') {
        return false;
      }
      if (scopeKind != null && m.scopeKind != scopeKind) return false;
      if (scopeId != null && m.scopeId != scopeId) return false;
      if (horizon != null && m.horizon != horizon) return false;
      if (trust != null && m.trust != trust) return false;
      if (keyPrefix != null && !m.key.startsWith(keyPrefix)) return false;
      if (query != null && query.trim().isNotEmpty) {
        final q = query.trim().toLowerCase();
        if (!m.key.toLowerCase().contains(q) &&
            !m.abstractText.toLowerCase().contains(q) &&
            !(m.content?.toLowerCase().contains(q) ?? false)) {
          return false;
        }
      }
      return true;
    }).toList();
    final projected = includeContent
        ? filtered
        : filtered
              .map(
                (m) => MemoryEntryView(
                  id: m.id,
                  horizon: m.horizon,
                  scopeKind: m.scopeKind,
                  scopeId: m.scopeId,
                  trust: m.trust,
                  key: m.key,
                  abstractText: m.abstractText,
                  content: null,
                  hasContent:
                      m.hasContent ||
                      (m.content != null && m.content!.isNotEmpty),
                  status: m.status,
                  sourceKind: m.sourceKind,
                  sourceRef: m.sourceRef,
                  promotedToId: m.promotedToId,
                  promotionProposal: m.promotionProposal,
                  createdBy: m.createdBy,
                  createdAt: m.createdAt,
                  updatedAt: m.updatedAt,
                  expiresAt: m.expiresAt,
                ),
              )
              .toList();
    return MemoriesResponse(
      memories: projected,
      standardKeys: currentStandardKeys,
    );
  }

  @override
  Future<MemoryEntryView> memoryDetail(int id) async {
    calls.add('memories/detail:$id');
    if (onMemoryDetailRequest != null) {
      await onMemoryDetailRequest!(id);
    }
    if (memoryDetailError != null) {
      throw memoryDetailError!;
    }
    for (final m in currentMemories) {
      if (m.id == id) return m;
    }
    throw SuperAgentApiException(404, 'no such memory $id');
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
    calls.add('memories/save:$scopeKind:$key');
    if (saveMemoryError != null) {
      throw saveMemoryError!;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    final cleanScopeId = scopeKind == 'global' ? '' : (scopeId ?? '').trim();
    final effHorizon = horizon ?? (scopeKind == 'plan' ? 'short' : 'long');
    final effTrust = trust ?? 'confirmed';
    if (id != null) {
      MemoryEntryView? updated;
      currentMemories = [
        for (final m in currentMemories)
          if (m.id == id)
            updated = MemoryEntryView(
              id: m.id,
              horizon: effHorizon,
              scopeKind: scopeKind,
              scopeId: cleanScopeId,
              trust: effTrust,
              key: key.trim(),
              abstractText: abstractText.trim(),
              content: content?.trim().isNotEmpty == true
                  ? content!.trim()
                  : null,
              status: m.status,
              sourceKind: m.sourceKind,
              sourceRef: m.sourceRef,
              promotedToId: m.promotedToId,
              promotionProposal: m.promotionProposal,
              createdBy: m.createdBy,
              createdAt: m.createdAt,
              updatedAt: now,
            )
          else
            m,
      ];
      if (updated == null) {
        throw const SuperAgentApiException(404, 'no such memory');
      }
      emitHubChange('memory', memoryId: updated.id);
      return updated;
    }
    final newId = _nextMemoryId++;
    final entry = MemoryEntryView(
      id: newId,
      horizon: effHorizon,
      scopeKind: scopeKind,
      scopeId: cleanScopeId,
      trust: effTrust,
      key: key.trim(),
      abstractText: abstractText.trim(),
      content: content?.trim().isNotEmpty == true ? content!.trim() : null,
      createdBy: user.login,
      createdAt: now,
      updatedAt: now,
    );
    currentMemories = [
      entry,
      for (final m in currentMemories)
        if (m.status == 'active' &&
            m.scopeKind == entry.scopeKind &&
            m.scopeId == entry.scopeId &&
            m.key == entry.key)
          MemoryEntryView(
            id: m.id,
            horizon: m.horizon,
            scopeKind: m.scopeKind,
            scopeId: m.scopeId,
            trust: m.trust,
            key: m.key,
            abstractText: m.abstractText,
            content: m.content,
            status: 'superseded',
            sourceKind: m.sourceKind,
            sourceRef: m.sourceRef,
            promotedToId: m.promotedToId,
            promotionProposal: m.promotionProposal,
            createdBy: m.createdBy,
            createdAt: m.createdAt,
            updatedAt: now,
          )
        else
          m,
    ];
    emitHubChange('memory', memoryId: entry.id);
    return entry;
  }

  @override
  Future<void> deleteMemory(int id) async {
    calls.add('memories/delete:$id');
    if (deleteMemoryError != null) {
      throw deleteMemoryError!;
    }
    currentMemories = currentMemories.where((m) => m.id != id).toList();
    emitHubChange('memory', memoryId: id);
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
    calls.add('memories/promote:$id');
    if (promoteMemoryError != null) {
      throw promoteMemoryError!;
    }
    final idx = currentMemories.indexWhere((m) => m.id == id);
    if (idx < 0) {
      throw const SuperAgentApiException(404, 'no such memory');
    }
    final src = currentMemories[idx];
    final proposal = src.promotionProposal;
    final targetKind = scopeKind ?? proposal?.targetScopeKind ?? 'global';
    final targetScopeId = targetKind == 'global'
        ? ''
        : (scopeId ?? proposal?.targetScopeId ?? '');
    final now = DateTime.now().millisecondsSinceEpoch;
    final promotedId = _nextMemoryId++;
    final promoted = MemoryEntryView(
      id: promotedId,
      horizon: 'long',
      scopeKind: targetKind,
      scopeId: targetScopeId,
      trust: 'confirmed',
      key: key ?? proposal?.key ?? src.key,
      abstractText: abstractText ?? proposal?.abstractText ?? src.abstractText,
      content: content ?? proposal?.content ?? src.content,
      sourceKind: 'human',
      sourceRef: 'memory:$id',
      createdBy: user.login,
      createdAt: now,
      updatedAt: now,
    );
    final updatedSource = MemoryEntryView(
      id: src.id,
      horizon: src.horizon,
      scopeKind: src.scopeKind,
      scopeId: src.scopeId,
      trust: src.trust,
      key: src.key,
      abstractText: src.abstractText,
      content: src.content,
      status: 'promoted',
      sourceKind: src.sourceKind,
      sourceRef: src.sourceRef,
      promotedToId: promotedId,
      createdBy: src.createdBy,
      createdAt: src.createdAt,
      updatedAt: now,
    );
    currentMemories = [
      promoted,
      for (final m in currentMemories) m.id == id ? updatedSource : m,
    ];
    emitHubChange('memory', memoryId: promotedId);
    return (source: updatedSource, promoted: promoted);
  }

  @override
  Future<MemoryEntryView> dismissMemoryPromotion(int id) async {
    calls.add('memories/dismiss-promotion:$id');
    final idx = currentMemories.indexWhere((m) => m.id == id);
    if (idx < 0) {
      throw const SuperAgentApiException(404, 'no such memory');
    }
    final src = currentMemories[idx];
    final updated = MemoryEntryView(
      id: src.id,
      horizon: src.horizon,
      scopeKind: src.scopeKind,
      scopeId: src.scopeId,
      trust: src.trust,
      key: src.key,
      abstractText: src.abstractText,
      content: src.content,
      status: src.status,
      sourceKind: src.sourceKind,
      sourceRef: src.sourceRef,
      promotedToId: src.promotedToId,
      createdBy: src.createdBy,
      createdAt: src.createdAt,
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    );
    currentMemories = [
      for (final m in currentMemories) m.id == id ? updated : m,
    ];
    emitHubChange('memory', memoryId: id);
    return updated;
  }

  @override
  Future<void> retryHealthItem({required String kind, required int id}) async {
    calls.add('health/retry:$kind:$id');
    currentStatus = HubStatus(
      code: currentStatus.code,
      items: currentStatus.items.where((i) => i.id != id).toList(),
    );
  }

  @override
  Future<void> dismissHealthItem({
    required String kind,
    required int id,
  }) async {
    calls.add('health/dismiss:$kind:$id');
    currentStatus = HubStatus(
      code: currentStatus.code,
      items: currentStatus.items.where((i) => i.id != id).toList(),
    );
  }

  @override
  Future<UsageSummaryView> usage({String? ticketId}) async {
    calls.add('usage');
    return currentUsage;
  }

  DebugDoctorView currentDebugDoctor = const DebugDoctorView(
    ok: true,
    code: 0,
    checkedAt: 1700000000000,
    okCount: 2,
    warnCount: 0,
    failCount: 0,
    checks: [
      DebugDoctorCheck(
        id: 'hub_paused',
        severity: 'ok',
        summary: 'Hub dispatch is active',
      ),
      DebugDoctorCheck(
        id: 'queues_health',
        severity: 'ok',
        summary: 'Queues healthy (pending effects: 0, pending outbox: 0)',
      ),
    ],
  );
  DebugQueuesView currentDebugQueues = const DebugQueuesView(
    now: 1700000000000,
    effectCounts: DebugQueueCountsView(pending: 0, retrying: 0, dead: 0),
    outboxCounts: DebugQueueCountsView(pending: 0, retrying: 0, dead: 0),
  );
  DebugJournalView currentDebugJournal = const DebugJournalView(
    total: 2,
    limit: 40,
    entries: [
      TraceEntryView(
        seq: 12,
        at: 1700000002000,
        kind: 'ticket.created',
        ticketId: 'T-101',
        data: {'shortName': 't-101'},
      ),
      TraceEntryView(
        seq: 11,
        at: 1700000001000,
        kind: 'debug.queried',
        data: {'by': 'alice', 'endpoint': 'debug/doctor'},
      ),
    ],
  );
  String currentDebugBundleMarkdown =
      '# SuperAgent Diagnostic Bundle\n\n- Doctor: ok\n';

  @override
  Future<DebugDoctorView> debugDoctor() async {
    calls.add('debug/doctor');
    return currentDebugDoctor;
  }

  @override
  Future<DebugQueuesView> debugQueues({
    String queue = 'all',
    String state = 'all',
    int limit = 30,
  }) async {
    calls.add('debug/queues:$queue:$state');
    final effects = (queue == 'all' || queue == 'effect')
        ? currentDebugQueues.effects
              .where((item) => state == 'all' || item.state == state)
              .take(limit)
              .toList()
        : const <DebugQueueItemView>[];
    final outbox = (queue == 'all' || queue == 'outbox')
        ? currentDebugQueues.outbox
              .where((item) => state == 'all' || item.state == state)
              .take(limit)
              .toList()
        : const <DebugQueueItemView>[];
    return DebugQueuesView(
      now: currentDebugQueues.now,
      effectCounts: currentDebugQueues.effectCounts,
      outboxCounts: currentDebugQueues.outboxCounts,
      effects: effects,
      outbox: outbox,
    );
  }

  @override
  Future<DebugJournalView> debugJournal({
    String? kindPrefix,
    String? ticketId,
    int limit = 40,
  }) async {
    calls.add('debug/journal:${kindPrefix ?? ''}');
    final filtered = currentDebugJournal.entries.where((e) {
      if (kindPrefix != null &&
          kindPrefix.isNotEmpty &&
          !e.kind.startsWith(kindPrefix)) {
        return false;
      }
      if (ticketId != null && ticketId.isNotEmpty && e.ticketId != ticketId) {
        return false;
      }
      return true;
    }).toList();
    return DebugJournalView(
      total: filtered.length,
      limit: limit,
      entries: filtered.take(limit).toList(),
    );
  }

  @override
  Future<DebugBundleView> debugBundle({
    String scope = 'hub',
    String? ref,
    String format = 'markdown',
  }) async {
    calls.add('debug/bundle:$scope:$format');
    if (format == 'json') {
      return DebugBundleView(
        format: 'json',
        bundle: {
          'scope': scope,
          'ref': ?ref,
          'doctor': {'ok': currentDebugDoctor.ok},
        },
      );
    }
    return DebugBundleView(
      format: 'markdown',
      markdown: currentDebugBundleMarkdown,
    );
  }

  @override
  Future<void> setPaused({required bool pause, String? reason}) async {
    calls.add(pause ? 'pause' : 'resume');
    currentStatus = pause
        ? HubStatus(
            code: 0,
            items: [
              HubStatusItem(kind: 'hub_paused', by: user.login, reason: reason),
            ],
          )
        : const HubStatus(code: 0, items: []);
  }

  PlanDetailView? _findPlan(Object planRef) {
    for (final p in currentPlans) {
      if (planRef is int && p.id == planRef) return p;
      if (p.id.toString() == planRef.toString() ||
          p.slug.toLowerCase() == planRef.toString().toLowerCase()) {
        return p;
      }
    }
    return null;
  }

  @override
  Future<List<PlanSummary>> plans({
    String? project,
    String? status,
    bool includeArchived = false,
  }) async {
    calls.add('plans');
    return currentPlans.where((p) {
      if (project != null && project.isNotEmpty && p.project != project) {
        return false;
      }
      if (status != null && status.isNotEmpty && p.status.wire != status) {
        return false;
      }
      if (!includeArchived && p.status == PlanStatus.archived) {
        return false;
      }
      return true;
    }).toList();
  }

  final List<({Object planRef, bool includeArtifactBodies})>
  planDetailRequests = [];

  @override
  Future<PlanDetailView> planDetail(
    Object planRef, {
    bool includeArtifactBodies = false,
  }) async {
    calls.add('plans/detail:$planRef');
    planDetailRequests.add((
      planRef: planRef,
      includeArtifactBodies: includeArtifactBodies,
    ));
    final found = _findPlan(planRef);
    if (found == null) {
      throw SuperAgentApiException(404, 'no such plan $planRef');
    }
    return found;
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
    calls.add('plans/create:$title');
    final nextId = currentPlans.fold<int>(0, (m, p) => p.id > m ? p.id : m) + 1;
    final cleanSlug = (slug != null && slug.trim().isNotEmpty)
        ? slug.trim()
        : title
              .toLowerCase()
              .replaceAll(RegExp(r'[^a-z0-9_-]+'), '-')
              .replaceAll(RegExp(r'^-+|-+$'), '');
    final stepViews = [
      for (var i = 0; i < (steps ?? const []).length; i++)
        PlanStepView(
          id: i + 1,
          stepKey: steps![i].stepKey,
          order: i,
          title: steps[i].title,
          description: steps[i].description,
          role: steps[i].role,
          dependsOn: steps[i].dependsOn,
        ),
    ];
    final created = PlanDetailView(
      id: nextId,
      slug: cleanSlug.isEmpty ? 'plan-$nextId' : cleanSlug,
      title: title,
      summary: summary ?? '',
      bodyMarkdown: bodyMarkdown ?? '',
      status: PlanStatus.pendingReview,
      project: project,
      orchestratorRoleId: orchestratorRoleId,
      orchestratorRole: orchestratorRole,
      sessionId: 'plan_sess_${nextId.toString().padLeft(12, '0')}',
      initiator: user.login,
      version: 1,
      syncToProjectFile: syncToProjectFile,
      stepCount: stepViews.length,
      steps: stepViews,
      roles: {
        for (final s in stepViews)
          if (s.role != null) s.role!,
      }.toList(),
      createdAt: 1700000000000 + nextId * 1000,
      updatedAt: 1700000000000 + nextId * 1000,
    );
    currentPlans = [created, ...currentPlans];
    return created;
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
    calls.add('plans/update:$planRef');
    final existing = _findPlan(planRef);
    if (existing == null) {
      throw SuperAgentApiException(404, 'no such plan $planRef');
    }
    final nextSteps = steps != null
        ? [
            for (var i = 0; i < steps.length; i++)
              PlanStepView(
                id: i + 1,
                stepKey: steps[i].stepKey,
                order: i,
                title: steps[i].title,
                description: steps[i].description,
                role: steps[i].role,
                dependsOn: steps[i].dependsOn,
              ),
          ]
        : existing.steps;
    final updated = PlanDetailView(
      id: existing.id,
      slug: slug ?? existing.slug,
      title: title ?? existing.title,
      summary: summary ?? existing.summary,
      bodyMarkdown: bodyMarkdown ?? existing.bodyMarkdown,
      status: existing.status,
      project: clearProject ? null : (project ?? existing.project),
      authorRole: existing.authorRole,
      orchestratorRoleId: clearOrchestratorRole
          ? null
          : (orchestratorRoleId ?? existing.orchestratorRoleId),
      orchestratorRole: clearOrchestratorRole
          ? null
          : (orchestratorRole ?? existing.orchestratorRole),
      sessionId: existing.sessionId,
      pendingReapprovalReason: existing.pendingReapprovalReason,
      planningTicketId: existing.planningTicketId,
      initiator: existing.initiator,
      version: existing.version + 1,
      syncToProjectFile: syncToProjectFile ?? existing.syncToProjectFile,
      stepCount: nextSteps.length,
      expandedStepCount: existing.expandedStepCount,
      completedTaskCount: existing.completedTaskCount,
      totalTaskCount: existing.totalTaskCount,
      backlogTaskCount: existing.backlogTaskCount,
      needsAttentionCount: existing.needsAttentionCount,
      artifactCount: existing.artifactCount,
      roles: existing.roles,
      steps: nextSteps,
      tasks: existing.tasks,
      artifacts: existing.artifacts,
      stepReports: existing.stepReports,
      roleDetails: existing.roleDetails,
      timeline: existing.timeline,
      createdAt: existing.createdAt,
      updatedAt: existing.updatedAt + 1000,
    );
    currentPlans = currentPlans
        .map((p) => p.id == existing.id ? updated : p)
        .toList();
    return updated;
  }

  @override
  Future<PlanExecuteResult> executePlan(
    Object planRef, {
    String mode = 'auto',
    List<String>? stepKeys,
    Map<String, String>? roleOverrides,
  }) async {
    calls.add('plans/execute:$planRef:$mode');
    final existing = _findPlan(planRef);
    if (existing == null) {
      throw SuperAgentApiException(404, 'no such plan $planRef');
    }
    final createdIds = <String>[];
    final nextTasks = List<TicketSummary>.from(existing.tasks);
    final nextSteps = <PlanStepView>[];
    for (final s in existing.steps) {
      if (s.isBound) {
        nextSteps.add(s);
        continue;
      }
      final tid = 'T-plan-${existing.id}-${s.stepKey}';
      createdIds.add(tid);
      final phase = mode == 'backlog' ? TicketPhase.idle : TicketPhase.working;
      final t = TicketSummary(
        id: tid,
        shortName: '${existing.slug}-${s.stepKey}',
        title: s.title,
        project: existing.project,
        role: roleOverrides?[s.stepKey] ?? s.role ?? 'coder',
        phase: phase,
        statusReason: mode == 'backlog' ? 'backlog' : null,
        planId: existing.id,
        planStepId: s.id,
      );
      nextTasks.add(t);
      currentTickets = [...currentTickets, t];
      nextSteps.add(
        PlanStepView(
          id: s.id,
          stepKey: s.stepKey,
          order: s.order,
          title: s.title,
          description: s.description,
          role: t.role,
          dependsOn: s.dependsOn,
          ticketId: tid,
          ticketPhase: phase,
          ticketTitle: s.title,
        ),
      );
    }
    final updated = PlanDetailView(
      id: existing.id,
      slug: existing.slug,
      title: existing.title,
      summary: existing.summary,
      bodyMarkdown: existing.bodyMarkdown,
      status: mode == 'backlog'
          ? PlanStatus.pendingReview
          : PlanStatus.executing,
      project: existing.project,
      authorRole: existing.authorRole,
      planningTicketId: existing.planningTicketId,
      initiator: existing.initiator,
      version: existing.version,
      syncToProjectFile: existing.syncToProjectFile,
      stepCount: nextSteps.length,
      expandedStepCount: nextSteps.where((s) => s.isBound).length,
      totalTaskCount: nextTasks.length,
      backlogTaskCount: mode == 'backlog' ? createdIds.length : 0,
      roles: existing.roles,
      steps: nextSteps,
      tasks: nextTasks,
      artifacts: existing.artifacts,
      stepReports: existing.stepReports,
      roleDetails: existing.roleDetails,
      timeline: existing.timeline,
      createdAt: existing.createdAt,
      updatedAt: existing.updatedAt + 1000,
    );
    currentPlans = currentPlans
        .map((p) => p.id == existing.id ? updated : p)
        .toList();
    return PlanExecuteResult(
      plan: updated,
      createdTicketIds: createdIds,
      startedTicketIds: mode == 'auto' ? createdIds : const [],
      backlogTicketIds: mode == 'backlog' ? createdIds : const [],
    );
  }

  @override
  Future<({PlanDetailView plan, List<String> startedTicketIds})>
  startPlanBacklog(Object planRef, {List<String>? ticketIds}) async {
    calls.add('plans/start-backlog:$planRef');
    final existing = _findPlan(planRef);
    if (existing == null) {
      throw SuperAgentApiException(404, 'no such plan $planRef');
    }
    final updated = PlanDetailView(
      id: existing.id,
      slug: existing.slug,
      title: existing.title,
      summary: existing.summary,
      bodyMarkdown: existing.bodyMarkdown,
      status: PlanStatus.executing,
      project: existing.project,
      authorRole: existing.authorRole,
      initiator: existing.initiator,
      version: existing.version,
      stepCount: existing.stepCount,
      expandedStepCount: existing.expandedStepCount,
      totalTaskCount: existing.totalTaskCount,
      backlogTaskCount: 0,
      steps: existing.steps,
      tasks: existing.tasks,
      artifacts: existing.artifacts,
      stepReports: existing.stepReports,
      roleDetails: existing.roleDetails,
      timeline: existing.timeline,
    );
    currentPlans = currentPlans
        .map((p) => p.id == existing.id ? updated : p)
        .toList();
    return (
      plan: updated,
      startedTicketIds: existing.tasks.map((t) => t.id).toList(),
    );
  }

  @override
  Future<PlanDetailView> acceptPlan(
    Object planRef, {
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  }) async {
    calls.add('plans/accept:$planRef');
    final existing = _findPlan(planRef)!;
    final updated = PlanDetailView(
      id: existing.id,
      slug: existing.slug,
      title: existing.title,
      summary: existing.summary,
      bodyMarkdown: existing.bodyMarkdown,
      completionSummary:
          existing.completionSummary ?? '# 结项总结 · ${existing.title}',
      completedAt: existing.completedAt ?? 1700000100000,
      durationMs: existing.durationMs ?? 120000,
      status: PlanStatus.completed,
      project: existing.project,
      authorRole: existing.authorRole,
      initiator: existing.initiator,
      version: existing.version,
      stepCount: existing.stepCount,
      expandedStepCount: existing.expandedStepCount,
      completedTaskCount: existing.completedTaskCount,
      totalTaskCount: existing.totalTaskCount,
      steps: existing.steps,
      tasks: existing.tasks,
      artifacts: existing.artifacts,
      stepReports: existing.stepReports,
      roleDetails: existing.roleDetails,
      timeline: existing.timeline,
      hooks: existing.hooks,
      hookRuns: existing.hookRuns,
      targets: existing.targets,
      hookVars: existing.hookVars,
    );
    currentPlans = currentPlans
        .map((p) => p.id == existing.id ? updated : p)
        .toList();
    return updated;
  }

  @override
  Future<PlanDetailView> cancelPlan(
    Object planRef, {
    bool stopRunningTickets = false,
    String? reason,
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  }) async {
    calls.add('plans/cancel:$planRef');
    final existing = _findPlan(planRef)!;
    final updated = PlanDetailView(
      id: existing.id,
      slug: existing.slug,
      title: existing.title,
      summary: existing.summary,
      bodyMarkdown: existing.bodyMarkdown,
      status: PlanStatus.cancelled,
      project: existing.project,
      authorRole: existing.authorRole,
      initiator: existing.initiator,
      version: existing.version,
      steps: existing.steps,
      tasks: existing.tasks,
      artifacts: existing.artifacts,
      stepReports: existing.stepReports,
      roleDetails: existing.roleDetails,
    );
    currentPlans = currentPlans
        .map((p) => p.id == existing.id ? updated : p)
        .toList();
    return updated;
  }

  @override
  Future<PlanDetailView> archivePlan(Object planRef) async {
    calls.add('plans/archive:$planRef');
    final existing = _findPlan(planRef)!;
    final updated = PlanDetailView(
      id: existing.id,
      slug: existing.slug,
      title: existing.title,
      summary: existing.summary,
      bodyMarkdown: existing.bodyMarkdown,
      status: PlanStatus.archived,
      project: existing.project,
      authorRole: existing.authorRole,
      initiator: existing.initiator,
      version: existing.version,
      steps: existing.steps,
      tasks: existing.tasks,
      artifacts: existing.artifacts,
      stepReports: existing.stepReports,
      roleDetails: existing.roleDetails,
    );
    currentPlans = currentPlans
        .map((p) => p.id == existing.id ? updated : p)
        .toList();
    return updated;
  }

  @override
  Future<PlanDetailView> unarchivePlan(Object planRef) async {
    calls.add('plans/unarchive:$planRef');
    final existing = _findPlan(planRef)!;
    final updated = PlanDetailView(
      id: existing.id,
      slug: existing.slug,
      title: existing.title,
      summary: existing.summary,
      bodyMarkdown: existing.bodyMarkdown,
      status: PlanStatus.pendingReview,
      project: existing.project,
      authorRole: existing.authorRole,
      initiator: existing.initiator,
      version: existing.version,
      steps: existing.steps,
      tasks: existing.tasks,
      artifacts: existing.artifacts,
      stepReports: existing.stepReports,
      roleDetails: existing.roleDetails,
    );
    currentPlans = currentPlans
        .map((p) => p.id == existing.id ? updated : p)
        .toList();
    return updated;
  }

  @override
  Future<void> deletePlan(Object planRef) async {
    calls.add('plans/delete:$planRef');
    currentPlans = currentPlans
        .where((p) => p.id != planRef && p.slug != planRef)
        .toList();
  }

  @override
  Future<PlanExportResult> exportPlan(
    Object planRef, {
    bool writeToProject = false,
  }) async {
    calls.add('plans/export:$planRef:$writeToProject');
    final existing = _findPlan(planRef)!;
    return PlanExportResult(
      planId: existing.id,
      slug: existing.slug,
      markdown: '# ${existing.title}\n\n${existing.bodyMarkdown}',
      suggestedFilename: '${existing.slug}.md',
      writtenPath: writeToProject
          ? '/tmp/${existing.project ?? "local"}/.superagent/plans/${existing.slug}.md'
          : null,
    );
  }

  Future<TranscriptExportResult> Function({
    String? to,
    bool includeTimestamps,
    bool includeToolSummaries,
  })?
  onExportConversation;

  Future<TranscriptExportResult> Function(
    String ticketId, {
    bool includeTimestamps,
    bool includeToolSummaries,
  })?
  onExportTicket;

  @override
  Future<TranscriptExportResult> exportConversation({
    String? to,
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  }) async {
    calls.add(
      'conversation/export:${to ?? ''}:$includeTimestamps:$includeToolSummaries',
    );
    final handler = onExportConversation;
    if (handler != null) {
      return handler(
        to: to,
        includeTimestamps: includeTimestamps,
        includeToolSummaries: includeToolSummaries,
      );
    }
    final items = currentConversation;
    if (items.isEmpty) {
      return const TranscriptExportResult(
        markdown: '# Conversation Transcript\n\n_No messages in this conversation yet._\n',
        suggestedFilename: 'conversation-2026-12-30.md',
        messageCount: 0,
      );
    }
    final buf = StringBuffer('# Conversation Transcript\n');
    for (final item in items) {
      final role = item.speaker == 'person' ? 'User' : 'Assistant';
      final ts = includeTimestamps ? ' (14:02)' : '';
      buf.writeln('\n## $role$ts\n${item.text}');
    }
    return TranscriptExportResult(
      markdown: buf.toString(),
      suggestedFilename: 'conversation-2026-12-30.md',
      messageCount: items.length,
    );
  }

  @override
  Future<TranscriptExportResult> exportTicket(
    String ticketId, {
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  }) async {
    calls.add(
      'tickets/export:$ticketId:$includeTimestamps:$includeToolSummaries',
    );
    final handler = onExportTicket;
    if (handler != null) {
      return handler(
        ticketId,
        includeTimestamps: includeTimestamps,
        includeToolSummaries: includeToolSummaries,
      );
    }
    final msgs = ticketMessages[ticketId] ?? const [];
    final inputs = ticketInputs[ticketId] ?? const [];
    final total = msgs.length + inputs.length;
    if (total == 0) {
      return TranscriptExportResult(
        markdown:
            '# Ticket Transcript: $ticketId\n\n_No messages in this ticket yet._\n',
        suggestedFilename: 'ticket-$ticketId-2026-12-30.md',
        messageCount: 0,
      );
    }
    final buf = StringBuffer('# Ticket Transcript: $ticketId\n');
    for (final input in inputs) {
      final ts = includeTimestamps ? ' (14:02)' : '';
      buf.writeln('\n## User (${input.author})$ts\n${input.text}');
    }
    for (final msg in msgs) {
      final ts = includeTimestamps ? ' (14:03)' : '';
      buf.writeln('\n## Assistant$ts\n${msg.body}');
    }
    return TranscriptExportResult(
      markdown: buf.toString(),
      suggestedFilename: 'ticket-$ticketId-2026-12-30.md',
      messageCount: total,
    );
  }

  @override
  Future<({int planId, String sessionId, int messageId})> sendPlanMessage({
    required Object planRef,
    required String text,
    String? requestId,
    int? replyToId,
    List<ImageAttachmentView> images = const [],
  }) async {
    calls.add('plans/message:$planRef:$text');
    lastPlanMessageImages = images.isEmpty ? null : images;
    lastPlanMessageReplyToId = replyToId;
    final err = planMessageError;
    if (err != null) throw err;
    final existing = _findPlan(planRef);
    if (existing == null) {
      throw SuperAgentApiException(404, 'no such plan $planRef');
    }
    ConversationReplyRef? replyTo;
    if (replyToId != null && replyToId > 0) {
      for (final item in currentConversation) {
        if (item.id == replyToId) {
          final clean = item.text.replaceAll(RegExp(r'\s+'), ' ').trim();
          final preview = clean.length > 200
              ? '${clean.substring(0, 199)}…'
              : clean;
          replyTo = ConversationReplyRef(
            id: item.id,
            author: item.role ?? item.author,
            preview: preview,
          );
          break;
        }
      }
    }
    final nextId =
        currentConversation.fold<int>(0, (m, c) => c.id > m ? c.id : m) + 1;
    currentConversation = [
      ...currentConversation,
      ConversationItemView(
        id: nextId,
        speaker: 'person',
        author: user.login,
        source: 'gui',
        planId: existing.id,
        replyToId: replyToId,
        replyTo: replyTo,
        to: 'plan:${existing.id}',
        text: text,
        at: DateTime.now().millisecondsSinceEpoch,
        images: images,
      ),
    ];
    return (
      planId: existing.id,
      sessionId:
          existing.sessionId ??
          'plan_sess_${existing.id.toString().padLeft(12, '0')}',
      messageId: nextId,
    );
  }

  @override
  Future<List<PlanActivityEntry>> listPlanActivity(
    Object planRef, {
    int after = 0,
  }) async {
    calls.add('plans/activity:$planRef:$after');
    final existing = _findPlan(planRef);
    if (existing == null) {
      throw SuperAgentApiException(404, 'no such plan $planRef');
    }
    final list = currentPlanActivities[existing.id] ?? const [];
    return list.where((e) => e.id > after).toList();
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
    calls.add('integrations');
    return (
      integrations: List<IntegrationView>.from(currentIntegrations),
      drivers: List<IntegrationDriverView>.from(currentIntegrationDrivers),
      plugins: List<InstalledPluginView>.from(currentInstalledPlugins),
      configurable: integrationsConfigurable,
    );
  }

  @override
  Future<({IntegrationView integration, List<IntegrationView> integrations})>
  saveIntegration(
    IntegrationView integration, {
    String? renameFrom,
    List<String>? clearSecrets,
  }) async {
    calls.add('integrations/save:${integration.id}');
    final matchId = (renameFrom?.trim().isNotEmpty ?? false)
        ? renameFrom!.trim()
        : integration.id;
    final idx = currentIntegrations.indexWhere((i) => i.id == matchId);
    if (idx >= 0) {
      currentIntegrations[idx] = integration;
    } else {
      currentIntegrations.add(integration);
    }
    return (
      integration: integration,
      integrations: List<IntegrationView>.from(currentIntegrations),
    );
  }

  Future<McpJsonImportResultView> Function({
    required String json,
    required bool dryRun,
    required String conflictMode,
    List<String>? selectedIds,
  })?
  onImportMcpJson;

  @override
  Future<McpJsonImportResultView> importMcpJson({
    required String json,
    bool dryRun = false,
    String conflictMode = 'skip',
    List<String>? selectedIds,
  }) async {
    calls.add(
      'integrations/import-json:${dryRun ? 'preview' : 'commit'}:$conflictMode',
    );
    if (onImportMcpJson != null) {
      return onImportMcpJson!(
        json: json,
        dryRun: dryRun,
        conflictMode: conflictMode,
        selectedIds: selectedIds,
      );
    }
    if (!user.admin) {
      throw const SuperAgentApiException(403, 'admin only');
    }
    if (conflictMode != 'skip' && conflictMode != 'overwrite') {
      throw const SuperAgentApiException(
        400,
        'conflictMode must be "skip" or "overwrite"',
      );
    }
    final dynamic decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException catch (e) {
      throw SuperAgentApiException(400, 'Invalid JSON: ${e.message}');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const SuperAgentApiException(400, 'JSON root must be an object');
    }
    final Map<String, dynamic> serverMap;
    if (decoded.containsKey('mcpServers')) {
      final raw = decoded['mcpServers'];
      if (raw is! Map<String, dynamic>) {
        throw const SuperAgentApiException(400, 'mcpServers must be an object');
      }
      serverMap = raw;
    } else if (decoded.containsKey('servers')) {
      final raw = decoded['servers'];
      if (raw is! Map<String, dynamic>) {
        throw const SuperAgentApiException(400, 'servers must be an object');
      }
      serverMap = raw;
    } else {
      serverMap = decoded;
    }
    if (serverMap.isEmpty) {
      throw const SuperAgentApiException(400, 'No MCP servers found in JSON');
    }

    final existingById = {
      for (final item in currentIntegrations) item.id.toLowerCase(): item,
    };
    final seenIds = <String>{};
    final entries = <McpJsonImportEntryView>[];
    final toSave = <IntegrationView>[];

    var valid = 0;
    var invalid = 0;
    var conflicts = 0;
    var toCreate = 0;
    var toOverwrite = 0;
    var toSkip = 0;

    for (final kv in serverMap.entries) {
      final sourceKey = kv.key;
      final normalized = sourceKey
          .trim()
          .toLowerCase()
          .replaceAll(RegExp(r'[^a-z0-9._-]+'), '-')
          .replaceAll(RegExp(r'^[^a-z0-9]+'), '')
          .replaceAll(RegExp(r'-+$'), '');
      final id = normalized.length > 48
          ? normalized.substring(0, 48).replaceAll(RegExp(r'-+$'), '')
          : normalized;
      final notices = <String>[];

      if (!RegExp(r'^[a-z0-9][a-z0-9._-]{0,47}$').hasMatch(id)) {
        invalid++;
        entries.add(
          McpJsonImportEntryView(
            sourceKey: sourceKey,
            id: id,
            name: sourceKey,
            action: 'error',
            status: 'error',
            error: 'invalid server ID "$sourceKey"',
          ),
        );
        continue;
      }
      if (!seenIds.add(id)) {
        invalid++;
        entries.add(
          McpJsonImportEntryView(
            sourceKey: sourceKey,
            id: id,
            name: sourceKey,
            action: 'error',
            status: 'error',
            error: 'duplicate server ID "$id" in import payload',
          ),
        );
        continue;
      }

      final existing = existingById[id];
      final conflict = existing != null;
      if (conflict) conflicts++;

      final raw = kv.value;
      if (raw is! Map<String, dynamic>) {
        invalid++;
        entries.add(
          McpJsonImportEntryView(
            sourceKey: sourceKey,
            id: id,
            name: sourceKey,
            conflict: conflict,
            existingKind: existing?.kind,
            action: 'error',
            status: 'error',
            error: 'server "$sourceKey" must be a JSON object',
          ),
        );
        continue;
      }

      final rawType =
          (raw['type'] as String? ?? raw['transport'] as String? ?? '')
              .trim()
              .toLowerCase();
      final cmd = (raw['command'] as String? ?? '').trim();
      final url = (raw['url'] as String? ?? '').trim();
      String? transport;
      String? normalizedFrom;
      if (rawType == 'stdio' || (rawType.isEmpty && cmd.isNotEmpty)) {
        transport = 'stdio';
      } else if (rawType == 'sse') {
        transport = 'http';
        normalizedFrom = 'sse';
      } else if (rawType == 'http' ||
          rawType == 'streamable-http' ||
          (rawType.isEmpty && url.isNotEmpty)) {
        transport = 'http';
        if (rawType.isEmpty && url.toLowerCase().endsWith('/sse')) {
          normalizedFrom = 'sse';
        }
      }

      if (transport == null) {
        invalid++;
        entries.add(
          McpJsonImportEntryView(
            sourceKey: sourceKey,
            id: id,
            name: sourceKey,
            conflict: conflict,
            existingKind: existing?.kind,
            action: 'error',
            status: 'error',
            error:
                'server entry requires "command" (stdio) or "url" (http/sse)',
          ),
        );
        continue;
      }

      if (normalizedFrom == 'sse') {
        notices.add('SSE transport mapped to HTTP');
      }

      if (transport == 'stdio' && cmd.isEmpty) {
        invalid++;
        entries.add(
          McpJsonImportEntryView(
            sourceKey: sourceKey,
            id: id,
            name: sourceKey,
            transport: transport,
            conflict: conflict,
            action: 'error',
            status: 'error',
            error: 'integration "$id": mcp stdio transport requires command',
          ),
        );
        continue;
      }

      if (transport == 'http') {
        final uri = Uri.tryParse(url);
        if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
          invalid++;
          entries.add(
            McpJsonImportEntryView(
              sourceKey: sourceKey,
              id: id,
              name: sourceKey,
              transport: transport,
              normalizedFrom: normalizedFrom,
              endpoint: url,
              conflict: conflict,
              action: 'error',
              status: 'error',
              error: 'integration "$id": invalid mcp url "$url"',
            ),
          );
          continue;
        }
      }

      final envKeys = raw['env'] is Map<String, dynamic>
          ? (raw['env'] as Map<String, dynamic>).keys
                .map((k) => k.trim())
                .where((k) => k.isNotEmpty)
                .toList()
          : const <String>[];
      final headerKeys = raw['headers'] is Map<String, dynamic>
          ? (raw['headers'] as Map<String, dynamic>).keys
                .map((k) => k.trim())
                .where((k) => k.isNotEmpty)
                .toList()
          : const <String>[];
      final args = raw['args'] is List<dynamic>
          ? (raw['args'] as List<dynamic>).map((e) => e.toString()).toList()
          : const <String>[];
      final endpoint = transport == 'stdio'
          ? [cmd, ...args].where((s) => s.isNotEmpty).join(' ')
          : url;
      final name = (raw['name'] as String?)?.trim().isNotEmpty == true
          ? (raw['name'] as String).trim()
          : sourceKey;

      if (existing != null && existing.kind != 'mcp') {
        invalid++;
        entries.add(
          McpJsonImportEntryView(
            sourceKey: sourceKey,
            id: id,
            name: name,
            transport: transport,
            normalizedFrom: normalizedFrom,
            endpoint: endpoint,
            envKeys: envKeys,
            headerKeys: headerKeys,
            conflict: true,
            existingKind: existing.kind,
            action: 'error',
            status: 'error',
            notices: notices,
            error:
                'integration ID "$id" is already used by a ${existing.kind} integration',
          ),
        );
        continue;
      }

      valid++;
      final selected = selectedIds == null || selectedIds.contains(id);
      final action = !selected
          ? 'skip'
          : conflict
          ? (conflictMode == 'overwrite' ? 'overwrite' : 'skip')
          : 'create';
      if (action == 'create') toCreate++;
      if (action == 'overwrite') toOverwrite++;
      if (action == 'skip') toSkip++;

      final settings = <String, dynamic>{
        'transport': transport,
        'accessMode': 'read_only',
        if (transport == 'stdio') ...{
          'command': cmd,
          if (args.isNotEmpty) 'args': args,
          if (envKeys.isNotEmpty) 'envKeys': envKeys,
        } else ...{
          'url': url,
          if (headerKeys.isNotEmpty) 'headerKeys': headerKeys,
        },
      };

      if (action == 'create' || action == 'overwrite') {
        toSave.add(
          IntegrationView(
            id: id,
            kind: 'mcp',
            name: name,
            enabled: true,
            settings: settings,
            secretStatus: {
              for (final k in envKeys)
                'env.$k': const IntegrationSecretStatusView(
                  configured: true,
                  hint: '••••',
                ),
              for (final k in headerKeys)
                'headers.$k': const IntegrationSecretStatusView(
                  configured: true,
                  hint: '••••',
                ),
            },
          ),
        );
      }

      entries.add(
        McpJsonImportEntryView(
          sourceKey: sourceKey,
          id: id,
          name: name,
          transport: transport,
          normalizedFrom: normalizedFrom,
          endpoint: endpoint,
          envKeys: envKeys,
          headerKeys: headerKeys,
          conflict: conflict,
          existingKind: existing?.kind,
          action: action,
          status: dryRun
              ? 'preview'
              : action == 'create'
              ? 'imported'
              : action == 'overwrite'
              ? 'overwritten'
              : 'skipped',
          notices: notices,
        ),
      );
    }

    if (!dryRun && invalid > 0) {
      throw const SuperAgentApiException(
        400,
        'import batch contains invalid MCP server entries',
      );
    }

    if (!dryRun) {
      for (final item in toSave) {
        final idx = currentIntegrations.indexWhere((i) => i.id == item.id);
        if (idx >= 0) {
          currentIntegrations[idx] = item;
        } else {
          currentIntegrations.add(item);
        }
      }
    }

    return McpJsonImportResultView(
      ok: true,
      dryRun: dryRun,
      conflictMode: conflictMode,
      valid: invalid == 0,
      summary: McpJsonImportSummaryView(
        total: entries.length,
        valid: valid,
        invalid: invalid,
        conflicts: conflicts,
        toCreate: toCreate,
        toOverwrite: toOverwrite,
        toSkip: toSkip,
        imported: dryRun ? 0 : toCreate,
        overwritten: dryRun ? 0 : toOverwrite,
        skipped: dryRun ? 0 : toSkip,
      ),
      entries: entries,
      integrations: dryRun
          ? null
          : List<IntegrationView>.from(currentIntegrations),
    );
  }

  @override
  Future<List<IntegrationView>> deleteIntegration(
    String id, {
    bool force = false,
  }) async {
    calls.add('integrations/delete:$id');
    currentIntegrations.removeWhere((i) => i.id == id);
    if (force) {
      currentWatches.removeWhere((w) => w.integrationId == id);
    }
    return List<IntegrationView>.from(currentIntegrations);
  }

  @override
  Future<IntegrationTestResultView> testIntegration({
    String? id,
    IntegrationView? integration,
    List<String>? clearSecrets,
  }) async {
    calls.add('integrations/test:${id ?? integration?.id ?? ''}');
    return nextIntegrationTestResult ??
        const IntegrationTestResultView(
          ok: true,
          summary: 'Mock connection ok',
          tools: [
            McpToolSummaryView(
              name: 'get_merge_request',
              description: 'Read MR',
              readOnlyHint: true,
            ),
          ],
        );
  }

  @override
  Future<Map<String, dynamic>> syncIntegrations({String? id}) async {
    calls.add('integrations/sync:${id ?? 'all'}');
    return {'ok': true, 'refreshed': <String>[], 'errors': <String, dynamic>{}};
  }

  @override
  Future<Map<String, dynamic>> previewPluginInstall({
    required String source,
    String? mode,
    String? ref,
  }) async {
    calls.add('plugins/preview:$source');
    if (nextPluginPreview != null) return nextPluginPreview!;
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> installPlugin({
    required String source,
    String? mode,
    String? ref,
    bool force = false,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) async {
    calls.add(
      'plugins/install:$source:prereq=$runPrerequisites:setup=$runSetup',
    );
    if (nextPluginInstallResult != null) return nextPluginInstallResult!;
    return {'ok': true, 'plugins': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> setupPlugin({
    required String id,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) async {
    calls.add('plugins/setup:$id:prereq=$runPrerequisites');
    if (nextPluginSetupResult != null) return nextPluginSetupResult!;
    return {'ok': true, 'plugins': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> updatePlugin({
    required String id,
    String? source,
    String? ref,
    bool runPrerequisites = false,
    bool runSetup = true,
  }) async {
    calls.add('plugins/update:$id');
    if (nextPluginUpdateResult != null) return nextPluginUpdateResult!;
    return {'ok': true, 'plugins': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> removePlugin({
    required String id,
    bool force = false,
  }) async {
    calls.add('plugins/remove:$id:force=$force');
    final err = nextRemovePluginError;
    if (!force && err != null) {
      nextRemovePluginError = null;
      throw err;
    }
    return {'ok': true, 'id': id, 'plugins': <dynamic>[]};
  }

  @override
  Future<Map<String, dynamic>> reloadPlugin({required String id}) async {
    calls.add('plugins/reload:$id');
    return {
      'ok': true,
      'id': id,
      'reloadedCount': 1,
      'integrations': <dynamic>[],
    };
  }

  @override
  Future<Map<String, dynamic>> pluginLogs({
    required String id,
    int? tailBytes,
  }) async {
    calls.add('plugins/logs:$id');
    if (nextPluginLogs != null) return nextPluginLogs!;
    return {'ok': true, 'id': id, 'content': '', 'truncated': false};
  }

  @override
  Future<Map<String, dynamic>> beginIntegrationAuth({
    required String id,
    String? mode,
  }) async {
    calls.add('integrations/auth/begin:$id');
    if (nextAuthBegin != null) return nextAuthBegin!;
    return {
      'ok': true,
      'integrationId': id,
      'sessionId': 'fake-auth-session',
      'mode': mode ?? 'device_code',
      'verificationUrl': 'https://example.com/device',
      'userCode': 'ABCD-1234',
      'intervalSec': 1,
    };
  }

  @override
  Future<Map<String, dynamic>> pollIntegrationAuth({
    required String id,
    required String sessionId,
  }) async {
    calls.add('integrations/auth/poll:$id');
    if (nextAuthPoll != null) return nextAuthPoll!;
    return {
      'ok': true,
      'integrationId': id,
      'sessionId': sessionId,
      'status': 'completed',
      'vault': {'configured': true, 'backend': 'memory'},
    };
  }

  @override
  Future<Map<String, dynamic>> completeIntegrationAuth({
    required String id,
    required String sessionId,
    String? code,
    String? state,
    Map<String, String>? params,
  }) async {
    calls.add('integrations/auth/complete:$id:${code ?? ''}');
    if (nextAuthComplete != null) return nextAuthComplete!;
    return {
      'ok': true,
      'integrationId': id,
      'sessionId': sessionId,
      'vault': {'configured': true, 'backend': 'memory'},
    };
  }

  @override
  Future<Map<String, dynamic>> logoutIntegrationAuth({
    required String id,
  }) async {
    calls.add('integrations/auth/logout:$id');
    return {'ok': true, 'integrationId': id, 'cleared': true};
  }

  @override
  Future<({List<ExternalWatchView> watches, List<ScheduledWakeupView> wakeups})>
  watches({int? planId, String? integrationId}) async {
    calls.add('watches');
    return (
      watches: currentWatches
          .where(
            (w) =>
                (planId == null ||
                    (w.ownerKind == 'plan' && w.ownerId == '$planId')) &&
                (integrationId == null || w.integrationId == integrationId),
          )
          .toList(),
      wakeups: currentWakeups
          .where(
            (w) =>
                planId == null ||
                (w.ownerKind == 'plan' && w.ownerId == '$planId'),
          )
          .toList(),
    );
  }

  @override
  Future<bool> cancelWatch({required String id, String kind = 'watch'}) async {
    calls.add('watches/cancel:$kind:$id');
    if (kind == 'wakeup') {
      final before = currentWakeups.length;
      currentWakeups.removeWhere((w) => w.id == id);
      return currentWakeups.length < before;
    }
    final before = currentWatches.length;
    currentWatches.removeWhere((w) => w.id == id);
    return currentWatches.length < before;
  }

  @override
  Future<WorkspacePreviewStateView> previewState({
    String? project,
    String? path,
  }) async {
    calls.add('preview/state:${project ?? path ?? ''}');
    if (pendingPreviewStateCompleter != null) {
      return pendingPreviewStateCompleter!.future;
    }
    if (previewStateError != null) {
      throw previewStateError!;
    }
    return currentPreviewState ??
        WorkspacePreviewStateView(
          workspaceRoot: path ?? '/tmp/workspace',
          configPath: '${path ?? '/tmp/workspace'}/.superagent/launch.json',
          hasConfig: false,
        );
  }

  @override
  Future<PreviewDetectResultView> previewDetect({
    String? project,
    String? path,
  }) async {
    calls.add('preview/detect:${project ?? path ?? ''}');
    if (previewDetectError != null) {
      throw previewDetectError!;
    }
    if (nextPreviewDetectResult != null) return nextPreviewDetectResult!;
    final root = path ?? '/tmp/workspace';
    const server = LaunchServerConfigView(
      name: 'web',
      framework: 'vite',
      command: 'npm run dev',
      cwd: '.',
      port: 3000,
      url: 'http://localhost:3000',
    );
    return PreviewDetectResultView(
      workspaceRoot: root,
      hasConfig: currentPreviewState?.hasConfig ?? false,
      detected: const [server],
      suggestedConfig: const LaunchConfigView(
        version: 1,
        autoVerify: true,
        servers: [server],
      ),
    );
  }

  @override
  Future<WorkspacePreviewStateView> previewSaveConfig({
    String? project,
    String? path,
    required LaunchConfigView config,
    required bool confirmed,
  }) async {
    calls.add('preview/save-config:$confirmed');
    if (!confirmed) {
      throw const SuperAgentApiException(
        400,
        'Saving .superagent/launch.json requires explicit confirmation',
      );
    }
    lastSavedPreviewConfig = config;
    final root = path ?? currentPreviewState?.workspaceRoot ?? '/tmp/workspace';
    currentPreviewState = WorkspacePreviewStateView(
      workspaceRoot: root,
      configPath: '$root/.superagent/launch.json',
      hasConfig: true,
      autoVerify: config.autoVerify,
      servers: config.servers
          .map(
            (s) => PreviewServerStateView(
              name: s.name,
              framework: s.framework,
              command: s.command,
              cwd: s.cwd,
              port: s.port,
              url: s.url,
              status: 'stopped',
              approved: false,
              requiresConfirmation: true,
            ),
          )
          .toList(),
      verification:
          currentPreviewState?.verification ??
          const PreviewVerificationStateView(),
    );
    return currentPreviewState!;
  }

  @override
  Future<WorkspacePreviewStateView> previewSetAutoVerify({
    String? project,
    String? path,
    required bool enabled,
  }) async {
    calls.add('preview/auto-verify:$enabled');
    final cur = await previewState(project: project, path: path);
    currentPreviewState = WorkspacePreviewStateView(
      workspaceRoot: cur.workspaceRoot,
      configPath: cur.configPath,
      hasConfig: cur.hasConfig,
      configError: cur.configError,
      autoVerify: enabled,
      servers: cur.servers,
      verification: cur.verification,
    );
    return currentPreviewState!;
  }

  @override
  Future<WorkspacePreviewStateView> previewStartServer({
    String? project,
    String? path,
    required String server,
    bool confirmed = false,
  }) async {
    calls.add('preview/start:$server:$confirmed');
    if (previewStartError != null) {
      throw previewStartError!;
    }
    final cur = await previewState(project: project, path: path);
    final updated = [
      for (final s in cur.servers)
        if (s.name == server)
          PreviewServerStateView(
            name: s.name,
            framework: s.framework,
            command: s.command,
            cwd: s.cwd,
            port: s.port,
            url: s.url,
            status: 'running',
            pid: 4242,
            approved: true,
            requiresConfirmation: false,
          )
        else
          s,
    ];
    currentPreviewState = WorkspacePreviewStateView(
      workspaceRoot: cur.workspaceRoot,
      configPath: cur.configPath,
      hasConfig: cur.hasConfig,
      autoVerify: cur.autoVerify,
      servers: updated,
      verification: cur.verification,
    );
    return currentPreviewState!;
  }

  @override
  Future<WorkspacePreviewStateView> previewStopServer({
    String? project,
    String? path,
    required String server,
  }) async {
    calls.add('preview/stop:$server');
    final cur = await previewState(project: project, path: path);
    final updated = [
      for (final s in cur.servers)
        if (s.name == server)
          PreviewServerStateView(
            name: s.name,
            framework: s.framework,
            command: s.command,
            cwd: s.cwd,
            port: s.port,
            url: s.url,
            status: 'stopped',
            approved: s.approved,
            requiresConfirmation: s.requiresConfirmation,
          )
        else
          s,
    ];
    currentPreviewState = WorkspacePreviewStateView(
      workspaceRoot: cur.workspaceRoot,
      configPath: cur.configPath,
      hasConfig: cur.hasConfig,
      autoVerify: cur.autoVerify,
      servers: updated,
      verification: cur.verification,
    );
    return currentPreviewState!;
  }

  @override
  Future<WorkspacePreviewStateView> previewRestartServer({
    String? project,
    String? path,
    required String server,
    bool confirmed = false,
  }) async {
    calls.add('preview/restart:$server:$confirmed');
    final cur = await previewState(project: project, path: path);
    final target = cur.servers.where((s) => s.name == server).firstOrNull;
    if (!confirmed && target != null && !target.approved) {
      throw const SuperAgentApiException(
        400,
        'explicit user confirmation (confirmed: true) is required before running a server command for the first time',
        {'code': 'CONFIRMATION_REQUIRED'},
      );
    }
    final updated = [
      for (final s in cur.servers)
        if (s.name == server)
          PreviewServerStateView(
            name: s.name,
            framework: s.framework,
            command: s.command,
            cwd: s.cwd,
            port: s.port,
            url: s.url,
            env: s.env,
            status: 'running',
            pid: 4243,
            approved: true,
            requiresConfirmation: false,
          )
        else
          s,
    ];
    currentPreviewState = WorkspacePreviewStateView(
      workspaceRoot: cur.workspaceRoot,
      configPath: cur.configPath,
      hasConfig: cur.hasConfig,
      autoVerify: cur.autoVerify,
      servers: updated,
      verification: cur.verification,
    );
    return currentPreviewState!;
  }

  @override
  Future<PreviewLogsResultView> previewLogs({
    String? project,
    String? path,
    String? server,
    int? afterSeq,
    int? limit,
  }) async {
    calls.add('preview/logs:${server ?? 'all'}');
    previewLogsAfterSeqs.add(afterSeq);
    final filtered = currentPreviewLogs
        .where(
          (e) =>
              (server == null || e.server == server) &&
              (afterSeq == null || e.seq > afterSeq),
        )
        .toList();
    final nextSeq = filtered.isEmpty ? (afterSeq ?? 0) : filtered.last.seq;
    return PreviewLogsResultView(
      workspaceRoot:
          path ?? currentPreviewState?.workspaceRoot ?? '/tmp/workspace',
      entries: filtered,
      nextSeq: nextSeq,
    );
  }

  @override
  Future<bool> previewSubscribeLogs({
    String? project,
    String? path,
    String? token,
  }) async {
    calls.add('preview/logs/subscribe:${project ?? path ?? ''}');
    previewSubscribeTokens.add(token);
    final epoch = ++_previewSubEpoch;
    activePreviewLogSubToken = token;
    if (onPreviewSubscribeLogs != null) {
      final ok = await onPreviewSubscribeLogs!(project: project, path: path);
      if (!ok && epoch == _previewSubEpoch) {
        activePreviewLogSubToken = null;
      }
      return ok;
    }
    final ok = previewLogStreamingSupported && isWebSocketConnected;
    if (!ok && epoch == _previewSubEpoch) {
      activePreviewLogSubToken = null;
    }
    return ok;
  }

  @override
  Future<void> previewUnsubscribeLogs({String? token}) async {
    calls.add('preview/logs/unsubscribe');
    previewUnsubscribeTokens.add(token);
    if (token == null || token == activePreviewLogSubToken) {
      _previewSubEpoch++;
      activePreviewLogSubToken = null;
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
    calls.add('preview/verify:$mode');
    final res =
        nextPreviewVerifyResult ??
        PreviewVerifyResultView(
          ok: true,
          url: url ?? 'http://localhost:3000',
          summary: 'Verified http://localhost:3000 (0 console errors)',
          consoleErrorCount: 0,
          consoleWarningCount: 0,
          httpStatus: 200,
          title: 'Preview App',
        );
    final cur = await previewState(project: project, path: path);
    currentPreviewState = WorkspacePreviewStateView(
      workspaceRoot: cur.workspaceRoot,
      configPath: cur.configPath,
      hasConfig: cur.hasConfig,
      autoVerify: cur.autoVerify,
      servers: cur.servers,
      verification: PreviewVerificationStateView(
        status: res.ok ? 'verified' : 'failed',
        url: res.url,
        verifiedAt: DateTime.now().millisecondsSinceEpoch,
        consoleErrorCount: res.consoleErrorCount,
        consoleWarningCount: res.consoleWarningCount,
        httpStatus: res.httpStatus,
        summary: res.summary ?? res.error,
        screenshotDataUrl: res.screenshotDataUrl,
      ),
    );
    return res;
  }

  @override
  Future<void> close() async {
    calls.add('close');
  }
}

/// Minimal WebSocketChannel adapter over a [StreamChannelController] so tests
/// can drive terminal frames through both directions deterministically.
class FakeTerminalWebSocketChannel extends StreamChannelMixin<dynamic>
    implements WebSocketChannel {
  final StreamChannelController<dynamic> controller;

  FakeTerminalWebSocketChannel(this.controller, {this.onAdd});

  final void Function(dynamic data)? onAdd;

  @override
  Stream<dynamic> get stream => controller.foreign.stream;

  @override
  WebSocketSink get sink =>
      FakeTerminalWebSocketSink(controller.foreign.sink, onAdd: onAdd);

  @override
  String? get protocol => null;

  @override
  int? get closeCode => null;

  @override
  String? get closeReason => null;

  @override
  Future<void> get ready => Future.value();
}

class FakeTerminalWebSocketSink implements WebSocketSink {
  final StreamSink<dynamic> inner;

  FakeTerminalWebSocketSink(this.inner, {this.onAdd});

  final void Function(dynamic data)? onAdd;

  @override
  void add(dynamic data) {
    onAdd?.call(data);
    inner.add(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      inner.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<dynamic> stream) => inner.addStream(stream);

  @override
  Future<void> close([int? closeCode, String? closeReason]) => inner.close();

  @override
  Future<dynamic> get done => inner.done;
}
