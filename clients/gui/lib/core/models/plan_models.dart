import 'package:equatable/equatable.dart';

import 'hook_models.dart';
import 'insights_models.dart';
import 'ticket_models.dart';

enum PlanStatus {
  drafting('drafting', '规划中'),
  pendingReview('pending_review', '待确认'),
  executing('executing', '执行中'),
  needsAttention('needs_attention', '待介入'),
  pendingAcceptance('pending_acceptance', '待验收'),
  completed('completed', '已完成'),
  cancelled('cancelled', '已取消'),
  archived('archived', '已归档'),
  unknown('unknown', '未知');

  final String wire;
  final String label;

  const PlanStatus(this.wire, this.label);

  bool get needsPerson =>
      this == PlanStatus.pendingReview ||
      this == PlanStatus.pendingAcceptance ||
      this == PlanStatus.needsAttention;

  /// Whether step execution has started: before that point the execute button is an
  /// approval, after it the button expands remaining steps — the labels must differ.
  bool get executionStarted =>
      this == PlanStatus.executing ||
      this == PlanStatus.needsAttention ||
      this == PlanStatus.pendingAcceptance ||
      this == PlanStatus.completed;
  bool get isActive =>
      this == PlanStatus.drafting ||
      this == PlanStatus.pendingReview ||
      this == PlanStatus.executing ||
      this == PlanStatus.needsAttention ||
      this == PlanStatus.pendingAcceptance;
  bool get isInProgress =>
      this == PlanStatus.drafting ||
      this == PlanStatus.executing ||
      this == PlanStatus.needsAttention;
  bool get isArchived => this == PlanStatus.archived;

  static PlanStatus fromWire(String raw) {
    for (final s in PlanStatus.values) {
      if (s.wire == raw) return s;
    }
    return PlanStatus.unknown;
  }
}

class PlanCardMeta extends Equatable {
  final int planId;
  final String slug;
  final String title;
  final String summary;
  final PlanStatus status;
  final int version;
  final int stepCount;
  final List<String> roles;
  final String? projectId;
  final String? project;
  final String? reapprovalReason;
  final bool deleted;

  /// What the card said when it was written; the Hub re-hydrates
  /// [status]/[version]/[stepCount] live, so a superseded card reads these.
  final PlanStatus? emittedStatus;
  final int? emittedVersion;
  final int? emittedStepCount;

  const PlanCardMeta({
    required this.planId,
    required this.slug,
    required this.title,
    this.summary = '',
    required this.status,
    this.version = 1,
    this.stepCount = 0,
    this.roles = const [],
    this.projectId,
    this.project,
    this.reapprovalReason,
    this.deleted = false,
    this.emittedStatus,
    this.emittedVersion,
    this.emittedStepCount,
  });

  factory PlanCardMeta.fromJson(Map<String, dynamic> json) {
    final emitted = json['emitted'] is Map<String, dynamic>
        ? json['emitted'] as Map<String, dynamic>
        : null;
    return PlanCardMeta(
      planId: (json['planId'] as num?)?.toInt() ?? 0,
      slug: json['slug'] as String? ?? '',
      title: json['title'] as String? ?? '',
      summary: json['summary'] as String? ?? '',
      status: PlanStatus.fromWire(json['status'] as String? ?? 'drafting'),
      version: (json['version'] as num?)?.toInt() ?? 1,
      stepCount: (json['stepCount'] as num?)?.toInt() ?? 0,
      roles: (json['roles'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      projectId: json['projectId'] as String?,
      project: json['project'] as String?,
      reapprovalReason: json['reapprovalReason'] as String?,
      deleted: json['deleted'] == true,
      emittedStatus: emitted == null
          ? null
          : PlanStatus.fromWire(emitted['status'] as String? ?? ''),
      emittedVersion: (emitted?['version'] as num?)?.toInt(),
      emittedStepCount: (emitted?['stepCount'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [
    planId,
    slug,
    title,
    summary,
    status,
    version,
    stepCount,
    roles,
    projectId,
    project,
    reapprovalReason,
    deleted,
    emittedStatus,
    emittedVersion,
    emittedStepCount,
  ];
}

class PlanChangeReceiptMeta extends Equatable {
  final int planId;
  final String slug;
  final int version;
  final String changeSummary;
  final List<String> updatedFields;
  final List<String> stepsChanged;
  final bool reapprovalRequired;

  const PlanChangeReceiptMeta({
    required this.planId,
    required this.slug,
    required this.version,
    required this.changeSummary,
    this.updatedFields = const [],
    this.stepsChanged = const [],
    this.reapprovalRequired = false,
  });

  factory PlanChangeReceiptMeta.fromJson(Map<String, dynamic> json) {
    return PlanChangeReceiptMeta(
      planId: (json['planId'] as num?)?.toInt() ?? 0,
      slug: json['slug'] as String? ?? '',
      version: (json['version'] as num?)?.toInt() ?? 1,
      changeSummary: json['changeSummary'] as String? ?? '',
      updatedFields: (json['updatedFields'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      stepsChanged: (json['stepsChanged'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      reapprovalRequired: json['reapprovalRequired'] == true,
    );
  }

  @override
  List<Object?> get props => [
    planId,
    slug,
    version,
    changeSummary,
    updatedFields,
    stepsChanged,
    reapprovalRequired,
  ];
}

class PlanActivityEntry extends Equatable {
  final int id;
  final int planId;
  final String turnId;
  final String kind;
  final String text;
  final int at;

  const PlanActivityEntry({
    required this.id,
    required this.planId,
    required this.turnId,
    required this.kind,
    required this.text,
    required this.at,
  });

  factory PlanActivityEntry.fromJson(Map<String, dynamic> json) {
    return PlanActivityEntry(
      id: (json['id'] as num?)?.toInt() ?? 0,
      planId: (json['planId'] as num?)?.toInt() ?? 0,
      turnId: json['turnId'] as String? ?? '',
      kind: json['kind'] as String? ?? '',
      text: json['text'] as String? ?? '',
      at: (json['at'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [id, planId, turnId, kind, text, at];
}

class PlanStepInput extends Equatable {
  final String stepKey;
  final String title;
  final String description;
  final String? role;
  final List<String> dependsOn;

  const PlanStepInput({
    required this.stepKey,
    required this.title,
    this.description = '',
    this.role,
    this.dependsOn = const [],
  });

  Map<String, dynamic> toJson() => {
    'stepKey': stepKey,
    'title': title,
    'description': description,
    if (role != null && role!.trim().isNotEmpty) 'role': role!.trim(),
    if (dependsOn.isNotEmpty) 'dependsOn': dependsOn,
  };

  @override
  List<Object?> get props => [stepKey, title, description, role, dependsOn];
}

class PlanStepView extends Equatable {
  final int id;
  final String stepKey;
  final int order;
  final String title;
  final String description;
  final String? role;
  final List<String> dependsOn;
  final String? ticketId;
  final TicketPhase? ticketPhase;
  final String? ticketTitle;

  const PlanStepView({
    required this.id,
    required this.stepKey,
    required this.order,
    required this.title,
    this.description = '',
    this.role,
    this.dependsOn = const [],
    this.ticketId,
    this.ticketPhase,
    this.ticketTitle,
  });

  bool get isBound => ticketId != null && ticketId!.isNotEmpty;

  factory PlanStepView.fromJson(Map<String, dynamic> json) {
    final rawPhase = json['ticketPhase'] as String?;
    return PlanStepView(
      id: (json['id'] as num?)?.toInt() ?? 0,
      stepKey: json['stepKey'] as String? ?? '',
      order: (json['order'] as num?)?.toInt() ?? 0,
      title: json['title'] as String? ?? '',
      description: json['description'] as String? ?? '',
      role: json['role'] as String?,
      dependsOn: (json['dependsOn'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      ticketId: json['ticketId'] as String?,
      ticketPhase: rawPhase != null ? TicketPhase.fromWire(rawPhase) : null,
      ticketTitle: json['ticketTitle'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    id,
    stepKey,
    order,
    title,
    description,
    role,
    dependsOn,
    ticketId,
    ticketPhase,
    ticketTitle,
  ];
}

class PlanRoleTaskRef extends Equatable {
  final String ticketId;
  final String title;
  final TicketPhase phase;
  final String? stepKey;

  const PlanRoleTaskRef({
    required this.ticketId,
    required this.title,
    required this.phase,
    this.stepKey,
  });

  factory PlanRoleTaskRef.fromJson(Map<String, dynamic> json) {
    return PlanRoleTaskRef(
      ticketId: json['ticketId'] as String? ?? '',
      title: json['title'] as String? ?? '',
      phase: TicketPhase.fromWire(json['phase'] as String? ?? 'idle'),
      stepKey: json['stepKey'] as String?,
    );
  }

  @override
  List<Object?> get props => [ticketId, title, phase, stepKey];
}

class PlanRoleSummary extends Equatable {
  final String role;
  final bool isAuthor;
  final bool isExecutor;
  final List<PlanRoleTaskRef> tasks;

  const PlanRoleSummary({
    required this.role,
    this.isAuthor = false,
    this.isExecutor = false,
    this.tasks = const [],
  });

  factory PlanRoleSummary.fromJson(Map<String, dynamic> json) {
    return PlanRoleSummary(
      role: json['role'] as String? ?? '',
      isAuthor: json['isAuthor'] as bool? ?? false,
      isExecutor: json['isExecutor'] as bool? ?? false,
      tasks: (json['tasks'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(PlanRoleTaskRef.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [role, isAuthor, isExecutor, tasks];
}

class PlanTimelineEntry extends Equatable {
  final int seq;
  final int at;
  final String kind;
  final String? ticketId;
  final Map<String, dynamic> data;

  const PlanTimelineEntry({
    required this.seq,
    required this.at,
    required this.kind,
    this.ticketId,
    this.data = const {},
  });

  factory PlanTimelineEntry.fromJson(Map<String, dynamic> json) {
    return PlanTimelineEntry(
      seq: (json['seq'] as num?)?.toInt() ?? 0,
      at: (json['at'] as num?)?.toInt() ?? 0,
      kind: json['kind'] as String? ?? '',
      ticketId: json['ticketId'] as String?,
      data: (json['data'] as Map<String, dynamic>?) ?? const {},
    );
  }

  @override
  List<Object?> get props => [seq, at, kind, ticketId, data];
}

class PlanSummary extends Equatable {
  final int id;
  final String slug;
  final String title;
  final String summary;
  final PlanStatus status;
  final String? projectId;
  final String? project;
  final String? authorRole;
  final String? orchestratorRoleId;
  final String? orchestratorRole;
  final String? sessionId;
  final bool sessionActive;
  final String? pendingReapprovalReason;
  final String? planningTicketId;
  final String initiator;
  final int version;
  final bool syncToProjectFile;
  final int stepCount;
  final int expandedStepCount;
  final int completedTaskCount;
  final int totalTaskCount;
  final int backlogTaskCount;
  final int needsAttentionCount;
  final int artifactCount;
  final List<String> roles;
  final int createdAt;
  final int updatedAt;
  final int? archivedAt;
  final int? snoozedUntil;

  const PlanSummary({
    required this.id,
    required this.slug,
    required this.title,
    this.summary = '',
    required this.status,
    this.projectId,
    this.project,
    this.authorRole,
    this.orchestratorRoleId,
    this.orchestratorRole,
    this.sessionId,
    this.sessionActive = false,
    this.pendingReapprovalReason,
    this.planningTicketId,
    this.initiator = '',
    this.version = 1,
    this.syncToProjectFile = false,
    this.stepCount = 0,
    this.expandedStepCount = 0,
    this.completedTaskCount = 0,
    this.totalTaskCount = 0,
    this.backlogTaskCount = 0,
    this.needsAttentionCount = 0,
    this.artifactCount = 0,
    this.roles = const [],
    this.createdAt = 0,
    this.updatedAt = 0,
    this.archivedAt,
    this.snoozedUntil,
  });

  bool isSnoozedAt(int nowMs) => snoozedUntil != null && snoozedUntil! > nowMs;
  bool get isSnoozed => isSnoozedAt(DateTime.now().millisecondsSinceEpoch);

  bool get hasUnexpandedSteps => stepCount > expandedStepCount;

  factory PlanSummary.fromJson(Map<String, dynamic> json) {
    return PlanSummary(
      id: (json['id'] as num?)?.toInt() ?? 0,
      slug: json['slug'] as String? ?? '',
      title: json['title'] as String? ?? '',
      summary: json['summary'] as String? ?? '',
      status: PlanStatus.fromWire(json['status'] as String? ?? 'drafting'),
      projectId: json['projectId'] as String?,
      project: json['project'] as String?,
      authorRole: json['authorRole'] as String?,
      orchestratorRoleId: json['orchestratorRoleId'] as String?,
      orchestratorRole: json['orchestratorRole'] as String?,
      sessionId: json['sessionId'] as String?,
      sessionActive: json['sessionActive'] as bool? ?? false,
      pendingReapprovalReason: json['pendingReapprovalReason'] as String?,
      planningTicketId: json['planningTicketId'] as String?,
      initiator: json['initiator'] as String? ?? '',
      version: (json['version'] as num?)?.toInt() ?? 1,
      syncToProjectFile: json['syncToProjectFile'] as bool? ?? false,
      stepCount: (json['stepCount'] as num?)?.toInt() ?? 0,
      expandedStepCount: (json['expandedStepCount'] as num?)?.toInt() ?? 0,
      completedTaskCount: (json['completedTaskCount'] as num?)?.toInt() ?? 0,
      totalTaskCount: (json['totalTaskCount'] as num?)?.toInt() ?? 0,
      backlogTaskCount: (json['backlogTaskCount'] as num?)?.toInt() ?? 0,
      needsAttentionCount: (json['needsAttentionCount'] as num?)?.toInt() ?? 0,
      artifactCount: (json['artifactCount'] as num?)?.toInt() ?? 0,
      roles: (json['roles'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      archivedAt: (json['archivedAt'] as num?)?.toInt(),
      snoozedUntil: (json['snoozedUntil'] as num?)?.toInt(),
    );
  }

  /// Compares only the [PlanSummary] fields, ignoring subclass `runtimeType`
  /// (e.g. [PlanDetailView] vs [PlanSummary]) and detail-only fields.
  bool hasSameSummaryFields(PlanSummary other) {
    if (identical(this, other)) return true;
    return id == other.id &&
        slug == other.slug &&
        title == other.title &&
        summary == other.summary &&
        status == other.status &&
        projectId == other.projectId &&
        project == other.project &&
        authorRole == other.authorRole &&
        orchestratorRoleId == other.orchestratorRoleId &&
        orchestratorRole == other.orchestratorRole &&
        sessionId == other.sessionId &&
        sessionActive == other.sessionActive &&
        pendingReapprovalReason == other.pendingReapprovalReason &&
        planningTicketId == other.planningTicketId &&
        initiator == other.initiator &&
        version == other.version &&
        syncToProjectFile == other.syncToProjectFile &&
        stepCount == other.stepCount &&
        expandedStepCount == other.expandedStepCount &&
        completedTaskCount == other.completedTaskCount &&
        totalTaskCount == other.totalTaskCount &&
        backlogTaskCount == other.backlogTaskCount &&
        needsAttentionCount == other.needsAttentionCount &&
        artifactCount == other.artifactCount &&
        _stringListsEqual(roles, other.roles) &&
        createdAt == other.createdAt &&
        updatedAt == other.updatedAt &&
        archivedAt == other.archivedAt &&
        snoozedUntil == other.snoozedUntil;
  }

  static bool _stringListsEqual(List<String> a, List<String> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  List<Object?> get props => [
    id,
    slug,
    title,
    summary,
    status,
    projectId,
    project,
    authorRole,
    orchestratorRoleId,
    orchestratorRole,
    sessionId,
    sessionActive,
    pendingReapprovalReason,
    planningTicketId,
    initiator,
    version,
    syncToProjectFile,
    stepCount,
    expandedStepCount,
    completedTaskCount,
    totalTaskCount,
    backlogTaskCount,
    needsAttentionCount,
    artifactCount,
    roles,
    createdAt,
    updatedAt,
    archivedAt,
    snoozedUntil,
  ];
}

class PlanDetailView extends PlanSummary {
  final String bodyMarkdown;
  final String? completionSummary;
  final int? completedAt;
  final int? durationMs;
  final List<PlanStepView> steps;
  final List<TicketSummary> tasks;
  final List<DeliverableView> artifacts;
  final List<DeliverableView> stepReports;
  final List<PlanRoleSummary> roleDetails;
  final List<PlanTimelineEntry> timeline;
  final List<ResolvedPlanHookView> hooks;
  final List<HookRunView> hookRuns;
  final List<PlanTargetView> targets;
  final Map<String, String> hookVars;

  const PlanDetailView({
    required super.id,
    required super.slug,
    required super.title,
    super.summary,
    required super.status,
    super.projectId,
    super.project,
    super.authorRole,
    super.orchestratorRoleId,
    super.orchestratorRole,
    super.sessionId,
    super.sessionActive = false,
    super.pendingReapprovalReason,
    super.planningTicketId,
    super.initiator,
    super.version,
    super.syncToProjectFile,
    super.stepCount,
    super.expandedStepCount,
    super.completedTaskCount,
    super.totalTaskCount,
    super.backlogTaskCount,
    super.needsAttentionCount,
    super.artifactCount,
    super.roles,
    super.createdAt,
    super.updatedAt,
    super.archivedAt,
    super.snoozedUntil,
    this.bodyMarkdown = '',
    this.completionSummary,
    this.completedAt,
    this.durationMs,
    this.steps = const [],
    this.tasks = const [],
    this.artifacts = const [],
    this.stepReports = const [],
    this.roleDetails = const [],
    this.timeline = const [],
    this.hooks = const [],
    this.hookRuns = const [],
    this.targets = const [],
    this.hookVars = const {},
  });

  @override
  bool get hasUnexpandedSteps => steps.isNotEmpty
      ? steps.any((s) => !s.isBound)
      : super.hasUnexpandedSteps;

  factory PlanDetailView.fromJson(Map<String, dynamic> json) {
    final base = PlanSummary.fromJson(json);
    return PlanDetailView(
      id: base.id,
      slug: base.slug,
      title: base.title,
      summary: base.summary,
      status: base.status,
      projectId: base.projectId,
      project: base.project,
      authorRole: base.authorRole,
      orchestratorRoleId: base.orchestratorRoleId,
      orchestratorRole: base.orchestratorRole,
      sessionId: base.sessionId,
      sessionActive: base.sessionActive,
      pendingReapprovalReason: base.pendingReapprovalReason,
      planningTicketId: base.planningTicketId,
      initiator: base.initiator,
      version: base.version,
      syncToProjectFile: base.syncToProjectFile,
      stepCount: base.stepCount,
      expandedStepCount: base.expandedStepCount,
      completedTaskCount: base.completedTaskCount,
      totalTaskCount: base.totalTaskCount,
      backlogTaskCount: base.backlogTaskCount,
      needsAttentionCount: base.needsAttentionCount,
      artifactCount: base.artifactCount,
      roles: base.roles,
      createdAt: base.createdAt,
      updatedAt: base.updatedAt,
      archivedAt: base.archivedAt,
      snoozedUntil: base.snoozedUntil,
      bodyMarkdown: json['bodyMarkdown'] as String? ?? '',
      completionSummary: json['completionSummary'] as String?,
      completedAt: (json['completedAt'] as num?)?.toInt(),
      durationMs: (json['durationMs'] as num?)?.toInt(),
      steps: (json['steps'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(PlanStepView.fromJson)
          .toList(),
      tasks: (json['tasks'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(TicketSummary.fromJson)
          .toList(),
      artifacts: (json['artifacts'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(DeliverableView.fromJson)
          .toList(),
      stepReports: (json['stepReports'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(DeliverableView.fromJson)
          .toList(),
      roleDetails: (json['roleDetails'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(PlanRoleSummary.fromJson)
          .toList(),
      timeline: (json['timeline'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(PlanTimelineEntry.fromJson)
          .toList(),
      hooks: (json['hooks'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ResolvedPlanHookView.fromJson)
          .toList(),
      hookRuns: (json['hookRuns'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(HookRunView.fromJson)
          .toList(),
      targets: (json['targets'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(PlanTargetView.fromJson)
          .toList(),
      hookVars: json['hookVars'] is Map
          ? (json['hookVars'] as Map).map(
              (k, v) => MapEntry(k.toString(), v?.toString() ?? ''),
            )
          : const {},
    );
  }

  @override
  List<Object?> get props => [
    ...super.props,
    bodyMarkdown,
    completionSummary,
    completedAt,
    durationMs,
    steps,
    tasks,
    artifacts,
    stepReports,
    roleDetails,
    timeline,
    hooks,
    hookRuns,
    targets,
    hookVars,
  ];
}

class PlanExportResult extends Equatable {
  final int planId;
  final String slug;
  final String markdown;
  final String suggestedFilename;
  final String? writtenPath;

  const PlanExportResult({
    required this.planId,
    required this.slug,
    required this.markdown,
    required this.suggestedFilename,
    this.writtenPath,
  });

  factory PlanExportResult.fromJson(Map<String, dynamic> json) {
    return PlanExportResult(
      planId: (json['planId'] as num?)?.toInt() ?? 0,
      slug: json['slug'] as String? ?? '',
      markdown: json['markdown'] as String? ?? '',
      suggestedFilename: json['suggestedFilename'] as String? ?? 'plan.md',
      writtenPath: json['writtenPath'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    planId,
    slug,
    markdown,
    suggestedFilename,
    writtenPath,
  ];
}

class PlanExecuteResult extends Equatable {
  final PlanDetailView plan;
  final List<String> createdTicketIds;
  final List<String> startedTicketIds;
  final List<String> backlogTicketIds;

  const PlanExecuteResult({
    required this.plan,
    this.createdTicketIds = const [],
    this.startedTicketIds = const [],
    this.backlogTicketIds = const [],
  });

  factory PlanExecuteResult.fromJson(Map<String, dynamic> json) {
    return PlanExecuteResult(
      plan: PlanDetailView.fromJson(
        json['plan'] as Map<String, dynamic>? ?? const {},
      ),
      createdTicketIds: (json['createdTicketIds'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      startedTicketIds: (json['startedTicketIds'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      backlogTicketIds: (json['backlogTicketIds'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
    plan,
    createdTicketIds,
    startedTicketIds,
    backlogTicketIds,
  ];
}
