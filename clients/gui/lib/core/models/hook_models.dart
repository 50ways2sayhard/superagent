import 'package:equatable/equatable.dart';

class HookCommandActionView extends Equatable {
  final String type;
  final String command;
  final String cwd;
  final int timeoutMs;

  const HookCommandActionView({
    this.type = 'command',
    required this.command,
    this.cwd = 'project',
    this.timeoutMs = 60000,
  });

  factory HookCommandActionView.fromJson(Map<String, dynamic> json) {
    return HookCommandActionView(
      type: json['type'] as String? ?? 'command',
      command: json['command'] as String? ?? '',
      cwd: json['cwd'] as String? ?? 'project',
      timeoutMs: (json['timeoutMs'] ?? json['timeout_ms'] as num?) is num
          ? ((json['timeoutMs'] ?? json['timeout_ms']) as num).toInt()
          : 60000,
    );
  }

  Map<String, dynamic> toJson() => {
    'type': type,
    'command': command,
    'cwd': cwd,
    'timeoutMs': timeoutMs,
  };

  @override
  List<Object?> get props => [type, command, cwd, timeoutMs];
}

class HookConfigView extends Equatable {
  final String id;
  final String name;
  final bool enabled;
  final String scope; // global | project
  final String? projectId;
  final String? project;
  final List<String> on; // plan.completed | plan.cancelled
  final int priority;
  final HookCommandActionView action;
  final String visibility; // silent | summary | on_failure
  final Map<String, String> vars;

  const HookConfigView({
    required this.id,
    required this.name,
    this.enabled = true,
    this.scope = 'project',
    this.projectId,
    this.project,
    this.on = const ['plan.completed'],
    this.priority = 100,
    required this.action,
    this.visibility = 'summary',
    this.vars = const {},
  });

  factory HookConfigView.fromJson(Map<String, dynamic> json) {
    final actionRaw = json['action'];
    final action = actionRaw is Map<String, dynamic>
        ? HookCommandActionView.fromJson(actionRaw)
        : HookCommandActionView.fromJson(json);
    final rawVars = json['vars'];
    final vars = <String, String>{};
    if (rawVars is Map) {
      for (final entry in rawVars.entries) {
        vars[entry.key.toString()] = entry.value?.toString() ?? '';
      }
    }
    return HookConfigView(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      enabled: json['enabled'] as bool? ?? true,
      scope: json['scope'] as String? ?? 'project',
      projectId: (json['projectId'] ?? json['project_id']) as String?,
      project: json['project'] as String?,
      on: (json['on'] as List<dynamic>? ?? const ['plan.completed'])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      priority: (json['priority'] as num?)?.toInt() ?? 100,
      action: action,
      visibility: json['visibility'] as String? ?? 'summary',
      vars: vars,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'enabled': enabled,
    'scope': scope,
    if (scope == 'project' && projectId != null && projectId!.isNotEmpty)
      'projectId': projectId,
    if (scope == 'project' && project != null && project!.isNotEmpty)
      'project': project,
    'on': on,
    'priority': priority,
    'action': action.toJson(),
    'visibility': visibility,
    if (vars.isNotEmpty) 'vars': vars,
  };

  HookConfigView copyWith({
    String? id,
    String? name,
    bool? enabled,
    String? scope,
    String? projectId,
    bool clearProject = false,
    String? project,
    List<String>? on,
    int? priority,
    HookCommandActionView? action,
    String? visibility,
    Map<String, String>? vars,
  }) {
    return HookConfigView(
      id: id ?? this.id,
      name: name ?? this.name,
      enabled: enabled ?? this.enabled,
      scope: scope ?? this.scope,
      projectId: clearProject ? null : (projectId ?? this.projectId),
      project: clearProject ? null : (project ?? this.project),
      on: on ?? this.on,
      priority: priority ?? this.priority,
      action: action ?? this.action,
      visibility: visibility ?? this.visibility,
      vars: vars ?? this.vars,
    );
  }

  @override
  List<Object?> get props => [
    id,
    name,
    enabled,
    scope,
    projectId,
    project,
    on,
    priority,
    action,
    visibility,
    vars,
  ];
}

class ResolvedPlanHookView extends Equatable {
  final String id;
  final String name;
  final String sourceScope; // global | project | plan
  final bool overridden;
  final bool enabled;
  final List<String> on;
  final int priority;
  final String command;
  final String cwd;
  final int timeoutMs;
  final String visibility;
  final Map<String, String> vars;
  final String origin; // user | agent
  final bool approved;
  final bool requiresApproval;
  final String? projectId;
  final String? project;

  const ResolvedPlanHookView({
    required this.id,
    required this.name,
    required this.sourceScope,
    this.overridden = false,
    this.enabled = true,
    this.on = const ['plan.completed'],
    this.priority = 100,
    required this.command,
    this.cwd = 'project',
    this.timeoutMs = 60000,
    this.visibility = 'summary',
    this.vars = const {},
    this.origin = 'user',
    this.approved = true,
    this.requiresApproval = false,
    this.projectId,
    this.project,
  });

  factory ResolvedPlanHookView.fromJson(Map<String, dynamic> json) {
    final rawVars = json['vars'];
    final vars = <String, String>{};
    if (rawVars is Map) {
      for (final entry in rawVars.entries) {
        vars[entry.key.toString()] = entry.value?.toString() ?? '';
      }
    }
    return ResolvedPlanHookView(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      sourceScope: json['sourceScope'] as String? ?? 'project',
      overridden: json['overridden'] as bool? ?? false,
      enabled: json['enabled'] as bool? ?? true,
      on: (json['on'] as List<dynamic>? ?? const ['plan.completed'])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      priority: (json['priority'] as num?)?.toInt() ?? 100,
      command: json['command'] as String? ?? '',
      cwd: json['cwd'] as String? ?? 'project',
      timeoutMs: (json['timeoutMs'] as num?)?.toInt() ?? 60000,
      visibility: json['visibility'] as String? ?? 'summary',
      vars: vars,
      origin: json['origin'] as String? ?? 'user',
      approved: json['approved'] as bool? ?? true,
      requiresApproval: json['requiresApproval'] as bool? ?? false,
      projectId: json['projectId'] as String?,
      project: json['project'] as String?,
    );
  }

  String get sourceScopeLabel => switch (sourceScope) {
    'global' => '全局',
    'plan' => '计划',
    _ => '项目',
  };

  @override
  List<Object?> get props => [
    id,
    name,
    sourceScope,
    overridden,
    enabled,
    on,
    priority,
    command,
    cwd,
    timeoutMs,
    visibility,
    vars,
    origin,
    approved,
    requiresApproval,
    projectId,
    project,
  ];
}

class PlanTargetView extends Equatable {
  final int id;
  final int planId;
  final String key;
  final String path;
  final String kind; // workspace | temp | output
  final String? note;
  final String createdBy;
  final int createdAt;
  final int updatedAt;

  const PlanTargetView({
    this.id = 0,
    required this.planId,
    required this.key,
    required this.path,
    this.kind = 'workspace',
    this.note,
    this.createdBy = '',
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  factory PlanTargetView.fromJson(Map<String, dynamic> json) {
    return PlanTargetView(
      id: (json['id'] as num?)?.toInt() ?? 0,
      planId: (json['planId'] as num?)?.toInt() ?? 0,
      key: json['key'] as String? ?? '',
      path: json['path'] as String? ?? '',
      kind: json['kind'] as String? ?? 'workspace',
      note: json['note'] as String?,
      createdBy: json['createdBy'] as String? ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }

  String get kindLabel => switch (kind) {
    'temp' => '临时目录',
    'output' => '输出目录',
    _ => '工作区',
  };

  @override
  List<Object?> get props => [
    id,
    planId,
    key,
    path,
    kind,
    note,
    createdBy,
    createdAt,
    updatedAt,
  ];
}

class HookRunView extends Equatable {
  final String id;
  final String hookId;
  final String hookName;
  final String sourceScope;
  final String event;
  final String entityType;
  final String entityId;
  final int? planId;
  final String? planSlug;
  final String? projectId;
  final String? project;
  final String command;
  final String cwd;
  final int timeoutMs;
  final String visibility;
  final String
  status; // pending | running | succeeded | failed | timed_out | skipped
  final int? exitCode;
  final int? durationMs;
  final String? summary;
  final String? error;
  final String? logPath;
  final String? contextPath;
  final String triggeredBy;
  final String? retryOfRunId;
  final int createdAt;
  final int? startedAt;
  final int? finishedAt;

  const HookRunView({
    required this.id,
    required this.hookId,
    required this.hookName,
    required this.sourceScope,
    required this.event,
    this.entityType = 'plan',
    required this.entityId,
    this.planId,
    this.planSlug,
    this.projectId,
    this.project,
    required this.command,
    required this.cwd,
    this.timeoutMs = 60000,
    this.visibility = 'summary',
    required this.status,
    this.exitCode,
    this.durationMs,
    this.summary,
    this.error,
    this.logPath,
    this.contextPath,
    this.triggeredBy = '',
    this.retryOfRunId,
    this.createdAt = 0,
    this.startedAt,
    this.finishedAt,
  });

  factory HookRunView.fromJson(Map<String, dynamic> json) {
    return HookRunView(
      id: json['id'] as String? ?? '',
      hookId: json['hookId'] as String? ?? '',
      hookName: json['hookName'] as String? ?? '',
      sourceScope: json['sourceScope'] as String? ?? 'project',
      event: json['event'] as String? ?? 'plan.completed',
      entityType: json['entityType'] as String? ?? 'plan',
      entityId: json['entityId'] as String? ?? '',
      planId: (json['planId'] as num?)?.toInt(),
      planSlug: json['planSlug'] as String?,
      projectId: json['projectId'] as String?,
      project: json['project'] as String?,
      command: json['command'] as String? ?? '',
      cwd: json['cwd'] as String? ?? '',
      timeoutMs: (json['timeoutMs'] as num?)?.toInt() ?? 60000,
      visibility: json['visibility'] as String? ?? 'summary',
      status: json['status'] as String? ?? 'pending',
      exitCode: (json['exitCode'] as num?)?.toInt(),
      durationMs: (json['durationMs'] as num?)?.toInt(),
      summary: json['summary'] as String?,
      error: json['error'] as String?,
      logPath: json['logPath'] as String?,
      contextPath: json['contextPath'] as String?,
      triggeredBy: json['triggeredBy'] as String? ?? '',
      retryOfRunId: json['retryOfRunId'] as String?,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      startedAt: (json['startedAt'] as num?)?.toInt(),
      finishedAt: (json['finishedAt'] as num?)?.toInt(),
    );
  }

  bool get canRetry =>
      status == 'succeeded' ||
      status == 'failed' ||
      status == 'timed_out' ||
      status == 'skipped';

  String get statusLabel => switch (status) {
    'pending' => '排队中',
    'running' => '执行中',
    'succeeded' => '成功',
    'failed' => '失败',
    'timed_out' => '超时',
    'skipped' => '已跳过',
    _ => status,
  };

  @override
  List<Object?> get props => [
    id,
    hookId,
    hookName,
    sourceScope,
    event,
    entityType,
    entityId,
    planId,
    planSlug,
    projectId,
    project,
    command,
    cwd,
    timeoutMs,
    visibility,
    status,
    exitCode,
    durationMs,
    summary,
    error,
    logPath,
    contextPath,
    triggeredBy,
    retryOfRunId,
    createdAt,
    startedAt,
    finishedAt,
  ];
}

class HookRunLogView extends Equatable {
  final String runId;
  final String logPath;
  final String content;
  final bool truncated;

  const HookRunLogView({
    required this.runId,
    required this.logPath,
    required this.content,
    this.truncated = false,
  });

  factory HookRunLogView.fromJson(Map<String, dynamic> json) {
    return HookRunLogView(
      runId: json['runId'] as String? ?? '',
      logPath: json['logPath'] as String? ?? '',
      content: json['content'] as String? ?? '',
      truncated: json['truncated'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [runId, logPath, content, truncated];
}

class HookTestResultView extends Equatable {
  final bool ok;
  final String hookId;
  final String hookName;
  final String event;
  final String cwd;
  final String status; // 'succeeded' | 'failed' | 'timed_out'
  final int? exitCode;
  final int durationMs;
  final bool timedOut;
  final String stdout;
  final String stderr;
  final String? summary;
  final String? error;

  const HookTestResultView({
    required this.ok,
    required this.hookId,
    required this.hookName,
    required this.event,
    required this.cwd,
    required this.status,
    this.exitCode,
    required this.durationMs,
    this.timedOut = false,
    this.stdout = '',
    this.stderr = '',
    this.summary,
    this.error,
  });

  factory HookTestResultView.fromJson(Map<String, dynamic> json) {
    final status = json['status'] as String? ?? 'failed';
    return HookTestResultView(
      ok: json['ok'] as bool? ?? (status == 'succeeded'),
      hookId: json['hookId'] as String? ?? '',
      hookName: json['hookName'] as String? ?? '',
      event: json['event'] as String? ?? 'plan.completed',
      cwd: json['cwd'] as String? ?? '',
      status: status,
      exitCode: (json['exitCode'] as num?)?.toInt(),
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      timedOut: json['timedOut'] as bool? ?? (status == 'timed_out'),
      stdout: json['stdout'] as String? ?? '',
      stderr: json['stderr'] as String? ?? '',
      summary: json['summary'] as String?,
      error: json['error'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    ok,
    hookId,
    hookName,
    event,
    cwd,
    status,
    exitCode,
    durationMs,
    timedOut,
    stdout,
    stderr,
    summary,
    error,
  ];
}
