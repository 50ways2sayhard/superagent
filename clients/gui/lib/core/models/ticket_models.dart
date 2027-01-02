import 'package:equatable/equatable.dart';

import 'external_issue_models.dart';
import 'image_attachment.dart';

enum TicketPhase {
  personReview('person/review', '待验收'),
  personAnswer('person/answer', '待回答'),
  personBlocked('person/blocked', '待拍板'),
  personFailed('person/failed', '异常待处理'),
  personUnknown('person/unknown', '待你决定'),
  workingQueued('working/queued', '排队中'),
  working('working', '执行中'),
  idle('idle', '空闲/监听中'),
  ended('ended', '已结束'),
  archived('archived', '已归档'),
  unknown('unknown', '未知状态');

  final String wire;
  final String label;

  const TicketPhase(this.wire, this.label);

  bool get needsPerson => wire.startsWith('person/');
  bool get isWorking => wire.startsWith('working');
  bool get isInProgress =>
      isWorking || this == TicketPhase.idle || this == TicketPhase.unknown;
  bool get isEnded => this == TicketPhase.ended;
  bool get isArchived => this == TicketPhase.archived;
  bool get isInactive => isEnded || isArchived;
  bool get canArchive => needsPerson || isEnded;

  static TicketPhase fromWire(String raw) {
    for (final p in TicketPhase.values) {
      if (p.wire == raw) return p;
    }
    if (raw.startsWith('person/')) {
      return TicketPhase.personUnknown;
    }
    return TicketPhase.unknown;
  }
}

class FollowedLink extends Equatable {
  final String url;
  final bool closed;

  const FollowedLink({required this.url, required this.closed});

  factory FollowedLink.fromJson(Map<String, dynamic> json) {
    return FollowedLink(
      url: json['url'] as String? ?? '',
      closed: json['closed'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [url, closed];
}

class TicketUsageSummary extends Equatable {
  final int totalTokens;
  final double? costUsd;

  const TicketUsageSummary({required this.totalTokens, this.costUsd});

  factory TicketUsageSummary.fromJson(Map<String, dynamic> json) {
    return TicketUsageSummary(
      totalTokens: (json['totalTokens'] as num?)?.toInt() ?? 0,
      costUsd: (json['costUsd'] as num?)?.toDouble(),
    );
  }

  @override
  List<Object?> get props => [totalTokens, costUsd];
}

/// The worker that actually started a ticket's latest run. A Role may be given
/// several workers; this is the one the Hub placed the run on.
class TicketWorker extends Equatable {
  final String profile;
  final String agent;

  /// `work` for the author run, `review` for a cross-review round.
  final String kind;

  const TicketWorker({
    required this.profile,
    required this.agent,
    required this.kind,
  });

  bool get isReview => kind == 'review';

  factory TicketWorker.fromJson(Map<String, dynamic> json) {
    final agent = json['agent'] as String? ?? '';
    return TicketWorker(
      profile: json['profile'] as String? ?? agent,
      agent: agent,
      kind: json['kind'] as String? ?? 'work',
    );
  }

  @override
  List<Object?> get props => [profile, agent, kind];
}

class TicketSummary extends Equatable {
  final String id;
  final String shortName;
  final String title;
  final String? scope;
  final String? projectId;
  final String? project;
  final String? source;
  final String? role;
  final String? permissionMode;
  final String? sandboxPolicy;
  final String? effort;
  final TicketWorker? worker;
  final TicketPhase phase;
  final List<FollowedLink> follows;
  final String? endedReason;
  final String? archivedBy;
  final int? archivedAt;
  final String? archivedReason;
  final String? statusReason;
  final String? statusDetail;
  final bool canRetry;
  final int? retryAt;
  final int? retryAttempt;
  final List<String> dependsOn;
  final List<String> blocks;
  final TicketUsageSummary? usageSummary;
  final TicketActivity? latestActivity;
  final int activityCount;
  final int? planId;
  final int? planStepId;
  final String? parentTicketId;
  final String? branchedFromCheckpointId;
  final int? createdAt;
  final int? updatedAt;
  final int? snoozedUntil;
  final ExternalIssueRef? externalIssue;
  final int openTodoCount;
  final int totalTodoCount;

  const TicketSummary({
    required this.id,
    required this.shortName,
    String? title,
    this.scope,
    this.projectId,
    this.project,
    this.source,
    this.role,
    this.permissionMode,
    this.sandboxPolicy,
    this.effort,
    this.worker,
    required this.phase,
    this.follows = const [],
    this.endedReason,
    this.archivedBy,
    this.archivedAt,
    this.archivedReason,
    this.statusReason,
    this.statusDetail,
    this.canRetry = false,
    this.retryAt,
    this.retryAttempt,
    this.dependsOn = const [],
    this.blocks = const [],
    this.usageSummary,
    this.latestActivity,
    this.activityCount = 0,
    this.planId,
    this.planStepId,
    this.parentTicketId,
    this.branchedFromCheckpointId,
    this.createdAt,
    this.updatedAt,
    this.snoozedUntil,
    this.externalIssue,
    this.openTodoCount = 0,
    this.totalTodoCount = 0,
  }) : title = title ?? shortName;

  bool isSnoozedAt(int nowMs) => snoozedUntil != null && snoozedUntil! > nowMs;
  bool get isSnoozed => isSnoozedAt(DateTime.now().millisecondsSinceEpoch);

  bool get isStopped =>
      phase == TicketPhase.personAnswer && statusReason == 'stopped';

  bool get isHandbackRouting =>
      phase == TicketPhase.working && statusReason == 'handback_routing';

  bool get isPendingApproval =>
      phase == TicketPhase.personReview && statusReason == 'pending_approval';

  bool get isBacklog => !phase.isInactive && statusReason == 'backlog';

  bool get isWaitingDeps => !phase.isInactive && statusReason == 'waiting_deps';

  bool get isRetrying => retryAt != null && !phase.isInactive;

  String get displayPhaseLabel {
    if (isStopped) return '已停止 · 等待下一步';
    if (isHandbackRouting) return '生成审批中';
    if (isPendingApproval) return '待审批';
    if (isBacklog) return '积压中';
    if (isWaitingDeps) {
      return dependsOn.isNotEmpty ? '等待前置 (${dependsOn.length})' : '等待前置';
    }
    if (isRetrying && phase == TicketPhase.idle) {
      return retryAttempt != null ? '等待第 ${retryAttempt! + 1} 次重试' : '等待重试';
    }
    return phase.label;
  }

  TicketSummary copyWith({
    String? title,
    String? role,
    String? permissionMode,
    bool clearPermissionMode = false,
    String? sandboxPolicy,
    bool clearSandboxPolicy = false,
    String? effort,
    bool clearEffort = false,
    TicketPhase? phase,
    List<FollowedLink>? follows,
    String? endedReason,
    String? archivedBy,
    int? archivedAt,
    String? archivedReason,
    String? statusReason,
    bool clearStatusReason = false,
    String? statusDetail,
    bool clearStatusDetail = false,
    bool? canRetry,
    int? retryAt,
    bool clearRetryAt = false,
    int? retryAttempt,
    List<String>? dependsOn,
    List<String>? blocks,
    TicketUsageSummary? usageSummary,
    TicketActivity? latestActivity,
    bool clearLatestActivity = false,
    int? activityCount,
    int? snoozedUntil,
    bool clearSnoozedUntil = false,
    int? openTodoCount,
    int? totalTodoCount,
  }) {
    return TicketSummary(
      id: id,
      shortName: shortName,
      title: title ?? this.title,
      scope: scope,
      projectId: projectId,
      project: project,
      source: source,
      role: role ?? this.role,
      permissionMode: clearPermissionMode
          ? null
          : (permissionMode ?? this.permissionMode),
      sandboxPolicy: clearSandboxPolicy
          ? null
          : (sandboxPolicy ?? this.sandboxPolicy),
      effort: clearEffort ? null : (effort ?? this.effort),
      worker: worker,
      phase: phase ?? this.phase,
      follows: follows ?? this.follows,
      endedReason: endedReason ?? this.endedReason,
      archivedBy: archivedBy ?? this.archivedBy,
      archivedAt: archivedAt ?? this.archivedAt,
      archivedReason: archivedReason ?? this.archivedReason,
      statusReason: clearStatusReason
          ? null
          : (statusReason ?? this.statusReason),
      statusDetail: clearStatusDetail
          ? null
          : (statusDetail ?? this.statusDetail),
      canRetry: canRetry ?? this.canRetry,
      retryAt: clearRetryAt ? null : (retryAt ?? this.retryAt),
      retryAttempt: retryAttempt ?? this.retryAttempt,
      dependsOn: dependsOn ?? this.dependsOn,
      blocks: blocks ?? this.blocks,
      usageSummary: usageSummary ?? this.usageSummary,
      latestActivity: clearLatestActivity
          ? null
          : (latestActivity ?? this.latestActivity),
      activityCount: activityCount ?? this.activityCount,
      planId: planId,
      planStepId: planStepId,
      parentTicketId: parentTicketId,
      branchedFromCheckpointId: branchedFromCheckpointId,
      createdAt: createdAt,
      updatedAt: updatedAt,
      snoozedUntil: clearSnoozedUntil
          ? null
          : (snoozedUntil ?? this.snoozedUntil),
      externalIssue: externalIssue,
      openTodoCount: openTodoCount ?? this.openTodoCount,
      totalTodoCount: totalTodoCount ?? this.totalTodoCount,
    );
  }

  /// Human-readable title produced by the Naming Worker, falling back to `shortName` or `id`.
  String get displayTitle {
    final t = title.trim();
    if (t.isNotEmpty && t.toLowerCase() != id.toLowerCase()) return t;
    final s = shortName.trim();
    if (s.isNotEmpty && s.toLowerCase() != id.toLowerCase()) return s;
    return id;
  }

  /// Project / repository label for filtering on the Kanban Board.
  String get projectLabel {
    final p = project?.trim();
    if (p != null && p.isNotEmpty) return p;
    final s = scope?.trim();
    if (s != null && s.isNotEmpty) return s;
    for (final f in follows) {
      final m = RegExp(r'^https?://[^/]+/([^/]+/[^/]+)/').firstMatch(f.url);
      if (m != null) return m.group(1)!;
    }
    return source?.trim().isNotEmpty == true ? source!.trim() : 'local';
  }

  factory TicketSummary.fromJson(Map<String, dynamic> json) {
    final followsRaw = json['follows'] as List<dynamic>? ?? const [];
    final endedRaw = json['ended'] as Map<String, dynamic>?;
    final archivedRaw = json['archived'] as Map<String, dynamic>?;
    final dependsOnRaw = json['dependsOn'] as List<dynamic>? ?? const [];
    final blocksRaw = json['blocks'] as List<dynamic>? ?? const [];
    final usageRaw = json['usageSummary'] as Map<String, dynamic>?;
    final latestActivityRaw = json['latestActivity'] as Map<String, dynamic>?;
    final workerRaw = json['worker'] as Map<String, dynamic>?;
    final externalIssueRaw = json['externalIssue'] as Map<String, dynamic>?;
    final id = json['id'] as String? ?? '';
    final shortName = json['shortName'] as String? ?? '';
    final title = json['title'] as String?;
    return TicketSummary(
      id: id,
      shortName: shortName,
      title: (title != null && title.trim().isNotEmpty)
          ? title.trim()
          : shortName,
      scope: json['scope'] as String?,
      projectId: json['projectId'] as String?,
      project: json['project'] as String?,
      source: json['source'] as String?,
      role: json['role'] as String?,
      permissionMode: json['permissionMode'] as String?,
      sandboxPolicy: json['sandboxPolicy'] as String?,
      effort: json['effort'] as String?,
      worker: workerRaw != null ? TicketWorker.fromJson(workerRaw) : null,
      phase: TicketPhase.fromWire(json['phase'] as String? ?? 'idle'),
      follows: followsRaw
          .whereType<Map<String, dynamic>>()
          .map(FollowedLink.fromJson)
          .toList(),
      endedReason: endedRaw?['reason'] as String?,
      archivedBy: archivedRaw?['by'] as String?,
      archivedAt: (archivedRaw?['at'] as num?)?.toInt(),
      archivedReason: archivedRaw?['reason'] as String?,
      statusReason: json['statusReason'] as String?,
      statusDetail: json['statusDetail'] as String?,
      canRetry: json['canRetry'] as bool? ?? false,
      retryAt: (json['retryAt'] as num?)?.toInt(),
      retryAttempt: (json['retryAttempt'] as num?)?.toInt(),
      dependsOn: dependsOnRaw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      blocks: blocksRaw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      usageSummary: usageRaw != null
          ? TicketUsageSummary.fromJson(usageRaw)
          : null,
      latestActivity: latestActivityRaw != null
          ? TicketActivity.fromJson(latestActivityRaw)
          : null,
      activityCount: (json['activityCount'] as num?)?.toInt() ?? 0,
      planId: (json['planId'] as num?)?.toInt(),
      planStepId: (json['planStepId'] as num?)?.toInt(),
      parentTicketId: json['parentTicketId'] as String?,
      branchedFromCheckpointId: json['branchedFromCheckpointId'] as String?,
      createdAt: (json['createdAt'] as num?)?.toInt(),
      updatedAt: (json['updatedAt'] as num?)?.toInt(),
      snoozedUntil: (json['snoozedUntil'] as num?)?.toInt(),
      externalIssue: externalIssueRaw != null
          ? ExternalIssueRef.fromJson(externalIssueRaw)
          : null,
      openTodoCount: (json['openTodoCount'] as num?)?.toInt() ?? 0,
      totalTodoCount: (json['totalTodoCount'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [
    id,
    shortName,
    title,
    scope,
    projectId,
    project,
    source,
    role,
    permissionMode,
    sandboxPolicy,
    effort,
    worker,
    phase,
    follows,
    endedReason,
    archivedBy,
    archivedAt,
    archivedReason,
    statusReason,
    statusDetail,
    canRetry,
    retryAt,
    retryAttempt,
    dependsOn,
    blocks,
    usageSummary,
    latestActivity,
    activityCount,
    planId,
    planStepId,
    parentTicketId,
    branchedFromCheckpointId,
    createdAt,
    updatedAt,
    snoozedUntil,
    externalIssue,
    openTodoCount,
    totalTodoCount,
  ];
}

class RouterChatEntry extends Equatable {
  final String requestId;
  final String? triggerId;
  final String text;
  final String? scope;
  final String disposition;
  final String? ticketId;
  final int? replyToId;
  final String? replyPreview;
  final String? outcomeError;
  final int? at;

  const RouterChatEntry({
    required this.requestId,
    this.triggerId,
    required this.text,
    this.scope,
    required this.disposition,
    this.ticketId,
    this.replyToId,
    this.replyPreview,
    this.outcomeError,
    this.at,
  });

  Map<String, dynamic> toJson() => {
    'requestId': requestId,
    if (triggerId != null) 'triggerId': triggerId,
    'text': text,
    'scope': scope,
    'disposition': disposition,
    'ticketId': ticketId,
    if (replyToId != null) 'replyToId': replyToId,
    'replyPreview': replyPreview,
    'outcomeError': outcomeError,
    if (at != null) 'at': at,
  };

  factory RouterChatEntry.fromJson(Map<String, dynamic> json) =>
      RouterChatEntry(
        requestId: json['requestId'] as String,
        triggerId: json['triggerId'] as String?,
        text: json['text'] as String,
        scope: json['scope'] as String?,
        disposition: json['disposition'] as String? ?? 'unknown',
        ticketId: json['ticketId'] as String?,
        replyToId: (json['replyToId'] as num?)?.toInt(),
        replyPreview: json['replyPreview'] as String?,
        outcomeError: json['outcomeError'] as String?,
        at: (json['at'] as num?)?.toInt(),
      );

  @override
  List<Object?> get props => [
    requestId,
    triggerId,
    text,
    scope,
    disposition,
    ticketId,
    replyToId,
    replyPreview,
    outcomeError,
    at,
  ];
}

class TicketMessage extends Equatable {
  final int id;
  final String body;
  final int at;

  const TicketMessage({required this.id, required this.body, required this.at});

  factory TicketMessage.fromJson(Map<String, dynamic> json) {
    return TicketMessage(
      id: (json['id'] as num?)?.toInt() ?? 0,
      body: json['body'] as String? ?? '',
      at: (json['at'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [id, body, at];
}

/// A prompt handed to the ticket: the originating ask plus each follow-up
/// (reply / attach / review finding), so the task can be reviewed later.
class TicketInput extends Equatable {
  final String id;
  final String author;
  final String source;
  final String text;
  final String? title;
  final String? url;
  final String? assignmentId;
  final int at;

  /// Pasted images that traveled with the input, in order.
  final List<ImageAttachmentView> images;

  const TicketInput({
    required this.id,
    required this.author,
    required this.source,
    required this.text,
    this.title,
    this.url,
    this.assignmentId,
    required this.at,
    this.images = const [],
  });

  factory TicketInput.fromJson(Map<String, dynamic> json) {
    return TicketInput(
      id: json['id'] as String? ?? '',
      author: json['author'] as String? ?? 'unknown',
      source: json['source'] as String? ?? 'unknown',
      text: json['text'] as String? ?? '',
      title: json['title'] as String?,
      url: json['url'] as String?,
      assignmentId: json['assignmentId'] as String?,
      at: (json['at'] as num?)?.toInt() ?? 0,
      images: (json['images'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ImageAttachmentView.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
    id,
    author,
    source,
    text,
    title,
    url,
    assignmentId,
    at,
    images,
  ];
}

/// One structured checklist item from a worker's `TodoWrite` or `todo_list` call.
class TodoProgressItem extends Equatable {
  final String content;
  final String status;
  final String? activeForm;

  const TodoProgressItem({
    required this.content,
    required this.status,
    this.activeForm,
  });

  bool get isCompleted => status == 'completed';
  bool get isInProgress => status == 'in_progress';

  factory TodoProgressItem.fromJson(Map<String, dynamic> json) {
    final rawStatus = json['status'] as String? ?? 'pending';
    final status =
        (rawStatus == 'completed' ||
            rawStatus == 'in_progress' ||
            rawStatus == 'pending')
        ? rawStatus
        : 'pending';
    return TodoProgressItem(
      content: json['content'] as String? ?? '',
      status: status,
      activeForm: json['activeForm'] as String?,
    );
  }

  @override
  List<Object?> get props => [content, status, activeForm];
}

/// Structured metadata attached to a live `tool`, `thinking`, or `todo` activity row.
class ActivityMeta extends Equatable {
  final String? callId;
  final String? tool;
  final String? target;
  final String? status;
  final int? durationMs;
  final String? detail;
  final String? output;
  final String? inputSummary;
  final String? thinkingText;
  final List<TodoProgressItem> todos;
  final String? actor;
  final String? role;

  const ActivityMeta({
    this.callId,
    this.tool,
    this.target,
    this.status,
    this.durationMs,
    this.detail,
    this.output,
    this.inputSummary,
    this.thinkingText,
    this.todos = const [],
    this.actor,
    this.role,
  });

  bool get isRunning => status == 'running';
  bool get isOk => status == 'ok';
  bool get isError => status == 'error';
  bool get isRoleActor => actor == 'role';
  bool get hasOutput => output != null && output!.trim().isNotEmpty;
  bool get hasInputSummary =>
      inputSummary != null && inputSummary!.trim().isNotEmpty;
  bool get hasThinkingText =>
      thinkingText != null && thinkingText!.trim().isNotEmpty;
  bool get hasTodos => todos.isNotEmpty;

  factory ActivityMeta.fromJson(Map<String, dynamic> json) {
    final rawTodos = json['todos'];
    final todos = rawTodos is List
        ? rawTodos
              .whereType<Map<String, dynamic>>()
              .map(TodoProgressItem.fromJson)
              .where((t) => t.content.isNotEmpty)
              .toList()
        : const <TodoProgressItem>[];
    return ActivityMeta(
      callId: json['callId'] as String?,
      tool: json['tool'] as String?,
      target: json['target'] as String?,
      status: json['status'] as String?,
      durationMs: (json['durationMs'] as num?)?.toInt(),
      detail: json['detail'] as String?,
      output: json['output'] as String?,
      inputSummary: json['inputSummary'] as String?,
      thinkingText: json['thinkingText'] as String?,
      todos: todos,
      actor: json['actor'] as String?,
      role: json['role'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    callId,
    tool,
    target,
    status,
    durationMs,
    detail,
    output,
    inputSummary,
    thinkingText,
    todos,
    actor,
    role,
  ];
}

/// A live step of a running assignment or role orchestration turn: an interim
/// message (`text`), a tool call (`tool`), a `thinking` indicator (with optional
/// detail-only `meta.thinkingText`), or a structured `todo` progress snapshot.
/// Progress display only — the agent's actual replies stay in [TicketMessage].
class TicketActivity extends Equatable {
  final int id;
  final String assignmentId;
  final String kind;
  final String text;
  final ActivityMeta? meta;
  final int at;

  const TicketActivity({
    required this.id,
    required this.assignmentId,
    required this.kind,
    required this.text,
    this.meta,
    required this.at,
  });

  bool get isTool => kind == 'tool';
  bool get isThinking => kind == 'thinking';
  bool get isText => kind == 'text';
  bool get isTodo => kind == 'todo';
  bool get isRunning => meta?.isRunning ?? false;
  bool get isRoleActor =>
      meta?.isRoleActor == true || assignmentId.startsWith('role:');
  String get toolName {
    final t = meta?.tool?.trim();
    if (t != null && t.isNotEmpty) return t;
    final raw = text.trim();
    if (assignmentId.startsWith('role:')) {
      final rolePrefix = '${assignmentId.substring('role:'.length)}: ';
      if (raw.startsWith(rolePrefix)) {
        final stripped = raw.substring(rolePrefix.length).trim();
        if (stripped.isNotEmpty) return stripped;
      }
    }
    return raw;
  }

  factory TicketActivity.fromJson(Map<String, dynamic> json) {
    final rawMeta = json['meta'];
    return TicketActivity(
      id: (json['id'] as num?)?.toInt() ?? 0,
      assignmentId: json['assignmentId'] as String? ?? '',
      kind: json['kind'] as String? ?? 'text',
      text: json['text'] as String? ?? '',
      meta: rawMeta is Map<String, dynamic>
          ? ActivityMeta.fromJson(rawMeta)
          : null,
      at: (json['at'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [id, assignmentId, kind, text, meta, at];
}

/// Everything `GET messages` knows about a ticket: agent replies plus the
/// prompts they answered.
class TicketConversation extends Equatable {
  final List<TicketMessage> messages;
  final List<TicketInput> inputs;
  final List<TicketActivity> activity;
  final Map<String, dynamic>? assignee;

  const TicketConversation({
    this.messages = const [],
    this.inputs = const [],
    this.activity = const [],
    this.assignee,
  });

  factory TicketConversation.fromJson(Map<String, dynamic> json) {
    final rawMsgs = json['messages'] as List<dynamic>? ?? const [];
    final rawInputs = json['inputs'] as List<dynamic>? ?? const [];
    final rawActivity = json['activity'] as List<dynamic>? ?? const [];
    return TicketConversation(
      messages: rawMsgs
          .whereType<Map<String, dynamic>>()
          .map(TicketMessage.fromJson)
          .toList(),
      inputs: rawInputs
          .whereType<Map<String, dynamic>>()
          .map(TicketInput.fromJson)
          .toList(),
      activity: rawActivity
          .whereType<Map<String, dynamic>>()
          .map(TicketActivity.fromJson)
          .toList(),
      assignee: json['assignee'] is Map<String, dynamic>
          ? json['assignee'] as Map<String, dynamic>
          : null,
    );
  }

  @override
  List<Object?> get props => [messages, inputs, activity, assignee];
}

class AskResult extends Equatable {
  final String disposition;
  final String triggerId;
  final String? ticketId;
  final int? cursor;
  final List<String> fileWarnings;

  const AskResult({
    required this.disposition,
    required this.triggerId,
    this.ticketId,
    this.cursor,
    this.fileWarnings = const [],
  });

  factory AskResult.fromJson(Map<String, dynamic> json) {
    final rawWarnings = json['fileWarnings'] as List<dynamic>? ?? const [];
    return AskResult(
      disposition: json['disposition'] as String? ?? 'unknown',
      triggerId: json['triggerId'] as String? ?? '',
      ticketId: json['ticketId'] as String?,
      cursor: (json['cursor'] as num?)?.toInt(),
      fileWarnings: rawWarnings.whereType<String>().toList(),
    );
  }

  @override
  List<Object?> get props => [
    disposition,
    triggerId,
    ticketId,
    cursor,
    fileWarnings,
  ];
}

class TicketUpdatesSnapshot extends Equatable {
  final String? ticketId;
  final TicketPhase? phase;
  final String? endedReason;
  final String? archivedReason;
  final String? statusReason;
  final int? retryAt;
  final Map<String, dynamic>? assignee;
  final String? outcome;
  final String? reason;
  final String? detail;
  final List<TicketMessage> messages;
  final List<TicketInput>? inputs;
  final int? inputsCursor;
  final int cursor;
  final List<TicketActivity> activity;
  final int? activityCursor;
  final bool settled;

  const TicketUpdatesSnapshot({
    this.ticketId,
    this.phase,
    this.endedReason,
    this.archivedReason,
    this.statusReason,
    this.retryAt,
    this.assignee,
    this.outcome,
    this.reason,
    this.detail,
    this.messages = const [],
    this.inputs,
    this.inputsCursor,
    this.cursor = 0,
    this.activity = const [],
    this.activityCursor,
    this.settled = false,
  });

  factory TicketUpdatesSnapshot.fromJson(Map<String, dynamic> json) {
    final rawMsgs = json['messages'] as List<dynamic>? ?? const [];
    final rawInputs = json['inputs'];
    final rawActivity = json['activity'] as List<dynamic>? ?? const [];
    final rawPhase = json['phase'] as String?;
    final rawEnded = json['ended'] as Map<String, dynamic>?;
    final rawArchived = json['archived'] as Map<String, dynamic>?;
    return TicketUpdatesSnapshot(
      ticketId: json['ticketId'] as String?,
      phase: rawPhase != null ? TicketPhase.fromWire(rawPhase) : null,
      endedReason: rawEnded?['reason'] as String?,
      archivedReason: rawArchived?['reason'] as String?,
      statusReason: json['statusReason'] as String?,
      retryAt: (json['retryAt'] as num?)?.toInt(),
      assignee: json['assignee'] is Map<String, dynamic>
          ? json['assignee'] as Map<String, dynamic>
          : null,
      outcome: json['outcome'] as String?,
      reason: json['reason'] as String?,
      detail: json['detail'] as String?,
      messages: rawMsgs
          .whereType<Map<String, dynamic>>()
          .map(TicketMessage.fromJson)
          .toList(),
      inputs: rawInputs is List<dynamic>
          ? rawInputs
                .whereType<Map<String, dynamic>>()
                .map(TicketInput.fromJson)
                .toList()
          : null,
      inputsCursor: (json['inputsCursor'] as num?)?.toInt(),
      cursor: (json['cursor'] as num?)?.toInt() ?? 0,
      activity: rawActivity
          .whereType<Map<String, dynamic>>()
          .map(TicketActivity.fromJson)
          .toList(),
      activityCursor: (json['activityCursor'] as num?)?.toInt(),
      settled: json['settled'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    ticketId,
    phase,
    endedReason,
    archivedReason,
    statusReason,
    retryAt,
    assignee,
    outcome,
    reason,
    detail,
    messages,
    inputs,
    inputsCursor,
    cursor,
    activity,
    activityCursor,
    settled,
  ];
}

/// A private Git ref checkpoint captured before an agent turn or before a rewind.
class TicketCheckpointView extends Equatable {
  final String id;
  final String ticketId;
  final String? assignmentId;
  final String ref;
  final String kind;
  final bool? filesChanged;
  final int? changedFileCount;
  final String? promptSnippet;
  final int createdAt;

  const TicketCheckpointView({
    required this.id,
    required this.ticketId,
    this.assignmentId,
    required this.ref,
    required this.kind,
    this.filesChanged,
    this.changedFileCount,
    this.promptSnippet,
    required this.createdAt,
  });

  bool get isPreRewind => kind == 'pre_rewind';

  factory TicketCheckpointView.fromJson(Map<String, dynamic> json) {
    return TicketCheckpointView(
      id: json['id'] as String? ?? '',
      ticketId: json['ticketId'] as String? ?? '',
      assignmentId: json['assignmentId'] as String?,
      ref: json['ref'] as String? ?? '',
      kind: json['kind'] as String? ?? 'turn',
      filesChanged: json['filesChanged'] as bool?,
      changedFileCount: (json['changedFileCount'] as num?)?.toInt(),
      promptSnippet: json['promptSnippet'] as String?,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [
    id,
    ticketId,
    assignmentId,
    ref,
    kind,
    filesChanged,
    changedFileCount,
    promptSnippet,
    createdAt,
  ];
}

class CheckpointDiffFile extends Equatable {
  final String path;
  final String status;
  final int additions;
  final int deletions;
  final bool binary;
  final String diff;
  final bool truncated;

  const CheckpointDiffFile({
    required this.path,
    required this.status,
    required this.additions,
    required this.deletions,
    this.binary = false,
    this.diff = '',
    this.truncated = false,
  });

  String get statusCode => switch (status) {
    'added' => 'A',
    'deleted' => 'D',
    _ => 'M',
  };

  factory CheckpointDiffFile.fromJson(Map<String, dynamic> json) {
    return CheckpointDiffFile(
      path: json['path'] as String? ?? '',
      status: json['status'] as String? ?? 'modified',
      additions: (json['additions'] as num?)?.toInt() ?? 0,
      deletions: (json['deletions'] as num?)?.toInt() ?? 0,
      binary: json['binary'] as bool? ?? false,
      diff: json['diff'] as String? ?? '',
      truncated: json['truncated'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    path,
    status,
    additions,
    deletions,
    binary,
    diff,
    truncated,
  ];
}

class TicketCheckpointDiff extends Equatable {
  final String ticketId;
  final String checkpointId;
  final List<CheckpointDiffFile> files;
  final int totalAdditions;
  final int totalDeletions;
  final bool truncated;

  const TicketCheckpointDiff({
    required this.ticketId,
    required this.checkpointId,
    required this.files,
    required this.totalAdditions,
    required this.totalDeletions,
    this.truncated = false,
  });

  factory TicketCheckpointDiff.fromJson(Map<String, dynamic> json) {
    final raw = json['files'] as List<dynamic>? ?? const [];
    return TicketCheckpointDiff(
      ticketId: json['ticketId'] as String? ?? '',
      checkpointId: json['checkpointId'] as String? ?? '',
      files: raw
          .whereType<Map<String, dynamic>>()
          .map(CheckpointDiffFile.fromJson)
          .toList(),
      totalAdditions: (json['totalAdditions'] as num?)?.toInt() ?? 0,
      totalDeletions: (json['totalDeletions'] as num?)?.toInt() ?? 0,
      truncated: json['truncated'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    ticketId,
    checkpointId,
    files,
    totalAdditions,
    totalDeletions,
    truncated,
  ];
}

class TicketCheckpointsSnapshot extends Equatable {
  final String ticketId;
  final bool isGitWorkspace;
  final bool hasUncommittedChanges;
  final List<TicketCheckpointView> checkpoints;

  const TicketCheckpointsSnapshot({
    required this.ticketId,
    required this.isGitWorkspace,
    required this.hasUncommittedChanges,
    required this.checkpoints,
  });

  factory TicketCheckpointsSnapshot.fromJson(Map<String, dynamic> json) {
    final raw = json['checkpoints'] as List<dynamic>? ?? const [];
    return TicketCheckpointsSnapshot(
      ticketId: json['ticketId'] as String? ?? '',
      isGitWorkspace: json['isGitWorkspace'] as bool? ?? false,
      hasUncommittedChanges: json['hasUncommittedChanges'] as bool? ?? false,
      checkpoints: raw
          .whereType<Map<String, dynamic>>()
          .map(TicketCheckpointView.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
    ticketId,
    isGitWorkspace,
    hasUncommittedChanges,
    checkpoints,
  ];
}

class TicketRewindResult extends Equatable {
  final String ticketId;
  final TicketCheckpointView restoredCheckpoint;
  final TicketCheckpointView safetyCheckpoint;

  const TicketRewindResult({
    required this.ticketId,
    required this.restoredCheckpoint,
    required this.safetyCheckpoint,
  });

  factory TicketRewindResult.fromJson(Map<String, dynamic> json) {
    return TicketRewindResult(
      ticketId: json['ticketId'] as String? ?? '',
      restoredCheckpoint: TicketCheckpointView.fromJson(
        (json['restoredCheckpoint'] as Map<String, dynamic>?) ?? const {},
      ),
      safetyCheckpoint: TicketCheckpointView.fromJson(
        (json['safetyCheckpoint'] as Map<String, dynamic>?) ?? const {},
      ),
    );
  }

  @override
  List<Object?> get props => [ticketId, restoredCheckpoint, safetyCheckpoint];
}

class TicketBranchResult extends Equatable {
  final TicketSummary ticket;
  final String parentTicketId;
  final String? branchedFromCheckpointId;

  const TicketBranchResult({
    required this.ticket,
    required this.parentTicketId,
    this.branchedFromCheckpointId,
  });

  factory TicketBranchResult.fromJson(Map<String, dynamic> json) {
    final ticketRaw = (json['ticket'] as Map<String, dynamic>?) ?? const {};
    return TicketBranchResult(
      ticket: TicketSummary.fromJson(ticketRaw),
      parentTicketId: json['parentTicketId'] as String? ?? '',
      branchedFromCheckpointId: json['branchedFromCheckpointId'] as String?,
    );
  }

  @override
  List<Object?> get props => [ticket, parentTicketId, branchedFromCheckpointId];
}

class TicketTodoItem extends Equatable {
  static const int maxItems = 50;

  final String id;
  final String ticketId;
  final String content;
  final String status;
  final String source;
  final String? activeForm;
  final int sortOrder;
  final int createdAt;
  final int updatedAt;

  const TicketTodoItem({
    required this.id,
    required this.ticketId,
    required this.content,
    required this.status,
    required this.source,
    this.activeForm,
    required this.sortOrder,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isCompleted => status == 'completed';
  bool get isInProgress => status == 'in_progress';
  bool get isPending => !isCompleted && !isInProgress;
  bool get isUser => source == 'user';
  bool get isAgent => source == 'agent';

  TicketTodoItem copyWith({
    String? content,
    String? status,
    String? source,
    String? activeForm,
    int? sortOrder,
    int? updatedAt,
  }) {
    return TicketTodoItem(
      id: id,
      ticketId: ticketId,
      content: content ?? this.content,
      status: status ?? this.status,
      source: source ?? this.source,
      activeForm: activeForm ?? this.activeForm,
      sortOrder: sortOrder ?? this.sortOrder,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  factory TicketTodoItem.fromJson(Map<String, dynamic> json) {
    final rawStatus = (json['status'] as String? ?? 'pending').trim();
    final status = switch (rawStatus) {
      'completed' || 'in_progress' || 'pending' => rawStatus,
      _ => 'pending',
    };
    final rawSource = (json['source'] as String? ?? 'user').trim();
    final source = rawSource == 'agent' ? 'agent' : 'user';
    return TicketTodoItem(
      id: json['id'] as String? ?? '',
      ticketId: json['ticketId'] as String? ?? '',
      content: json['content'] as String? ?? '',
      status: status,
      source: source,
      activeForm: json['activeForm'] as String?,
      sortOrder: (json['sortOrder'] as num?)?.toInt() ?? 0,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [
    id,
    ticketId,
    content,
    status,
    source,
    activeForm,
    sortOrder,
    createdAt,
    updatedAt,
  ];
}

class TicketTodosSnapshot extends Equatable {
  final String ticketId;
  final List<TicketTodoItem> todos;

  const TicketTodosSnapshot({required this.ticketId, required this.todos});

  int get totalCount => todos.length;
  int get openCount => todos.where((item) => !item.isCompleted).length;
  int get completedCount => todos.where((item) => item.isCompleted).length;

  factory TicketTodosSnapshot.fromJson(Map<String, dynamic> json) {
    final raw = json['todos'] as List<dynamic>? ?? const [];
    return TicketTodosSnapshot(
      ticketId: json['ticketId'] as String? ?? '',
      todos: raw
          .whereType<Map<String, dynamic>>()
          .map(TicketTodoItem.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [ticketId, todos];
}
