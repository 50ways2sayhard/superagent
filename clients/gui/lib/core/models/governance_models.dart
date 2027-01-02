import 'package:equatable/equatable.dart';
import 'package:timezone/timezone.dart' as tz;

import '../timezone/iana_timezone.dart';

/// Placeholder returned by the Hub API for stored profile environment values.
const String kProfileEnvMask = '••••••••';

class FleetProfileView extends Equatable {
  final String nodeId;
  final String id;
  final String agent;
  final String providerKind;
  final String providerName;
  final String? model;
  final String? effort;
  final String? permissionMode;
  final String? sandboxPolicy;
  final List<String> satisfies;
  final List<String> capabilities;
  final String? bin;
  final List<String> args;
  final String? piProvider;
  final int? maxConcurrent;
  final double? maxCostUsd;
  final int? maxTurns;
  final Map<String, String> env;
  final bool approved;
  final bool probeOk;

  const FleetProfileView({
    this.nodeId = 'local',
    required this.id,
    required this.agent,
    required this.providerKind,
    required this.providerName,
    this.model,
    this.effort,
    this.permissionMode,
    this.sandboxPolicy,
    this.satisfies = const [],
    this.capabilities = const [],
    this.bin,
    this.args = const [],
    this.piProvider,
    this.maxConcurrent,
    this.maxCostUsd,
    this.maxTurns,
    this.env = const {},
    this.approved = true,
    this.probeOk = true,
  });

  factory FleetProfileView.fromJson(Map<String, dynamic> json) {
    final rawSatisfies = json['satisfies'] as List<dynamic>? ?? const [];
    final rawCapabilities = json['capabilities'] as List<dynamic>? ?? const [];
    final rawArgs = json['args'] as List<dynamic>? ?? const [];
    final rawEnv = json['env'];
    final env = <String, String>{};
    if (rawEnv is Map) {
      for (final entry in rawEnv.entries) {
        final k = entry.key.toString().trim();
        if (k.isNotEmpty && entry.value != null) {
          env[k] = entry.value.toString();
        }
      }
    }
    final provider = json['provider'] is Map<String, dynamic>
        ? json['provider'] as Map<String, dynamic>
        : null;
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final trimmed = raw.trim();
      return trimmed.isEmpty ? null : trimmed;
    }

    int? optInt(dynamic raw) {
      if (raw is int) return raw;
      if (raw is num && raw.toInt() == raw) return raw.toInt();
      if (raw is String) return int.tryParse(raw.trim());
      return null;
    }

    double? optDouble(dynamic raw) {
      if (raw is num) return raw.toDouble();
      if (raw is String) return double.tryParse(raw.trim());
      return null;
    }

    return FleetProfileView(
      nodeId: json['nodeId'] as String? ?? 'local',
      id: (json['id'] as String? ?? '').trim(),
      agent: (json['agent'] as String? ?? '').trim(),
      providerKind:
          ((json['providerKind'] ?? provider?['kind']) as String? ?? '').trim(),
      providerName:
          ((json['providerName'] ?? provider?['name']) as String? ?? '').trim(),
      model: optStr(json['model']),
      effort: optStr(
        json['effort'] ?? json['thinkingLevel'] ?? json['thinking_level'],
      ),
      permissionMode: optStr(json['permissionMode'] ?? json['permission_mode']),
      sandboxPolicy: optStr(json['sandboxPolicy'] ?? json['sandbox_policy']),
      satisfies: rawSatisfies
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      capabilities: rawCapabilities
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      bin: optStr(json['bin']),
      args: rawArgs
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      piProvider: optStr(json['piProvider'] ?? json['pi_provider']),
      maxConcurrent: optInt(json['maxConcurrent'] ?? json['max_concurrent']),
      maxCostUsd: optDouble(json['maxCostUsd'] ?? json['max_cost_usd']),
      maxTurns: optInt(json['maxTurns'] ?? json['max_turns']),
      env: env,
      approved: json['approved'] as bool? ?? true,
      probeOk: json['probeOk'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'agent': agent,
    'provider': {'name': providerName, 'kind': providerKind},
    'satisfies': satisfies,
    if (capabilities.isNotEmpty) 'capabilities': capabilities,
    if (model != null && model!.trim().isNotEmpty) 'model': model!.trim(),
    if (effort != null && effort!.trim().isNotEmpty) 'effort': effort!.trim(),
    if (permissionMode != null && permissionMode!.trim().isNotEmpty)
      'permissionMode': permissionMode!.trim(),
    if (sandboxPolicy != null && sandboxPolicy!.trim().isNotEmpty)
      'sandboxPolicy': sandboxPolicy!.trim(),
    if (bin != null && bin!.trim().isNotEmpty) 'bin': bin!.trim(),
    if (args.isNotEmpty) 'args': args,
    if (piProvider != null && piProvider!.trim().isNotEmpty)
      'piProvider': piProvider!.trim(),
    if (maxConcurrent != null) 'maxConcurrent': maxConcurrent,
    if (maxCostUsd != null) 'maxCostUsd': maxCostUsd,
    if (maxTurns != null) 'maxTurns': maxTurns,
    if (env.isNotEmpty) 'env': env,
  };

  @override
  List<Object?> get props => [
    nodeId,
    id,
    agent,
    providerKind,
    providerName,
    model,
    effort,
    permissionMode,
    sandboxPolicy,
    satisfies,
    capabilities,
    bin,
    args,
    piProvider,
    maxConcurrent,
    maxCostUsd,
    maxTurns,
    env,
    approved,
    probeOk,
  ];
}

/// A configured role from `roles.yaml` returned by `/api/v1/roles`.
class RoleView extends Equatable {
  final String? id;
  final String name;
  final String? avatar;
  final String prompt;
  final String providerKind;
  final String providerName;
  final String modelId;
  final String? thinkingLevel;
  final List<String> workers;
  final List<String> skills;
  final List<String> mcpServers;
  final String collaboration;
  final int? maxRework;
  final bool? leadFirstAnswer;
  final int? maxLeadAnswers;

  const RoleView({
    this.id,
    required this.name,
    this.avatar,
    required this.prompt,
    required this.providerKind,
    required this.providerName,
    required this.modelId,
    this.thinkingLevel,
    this.workers = const [],
    this.skills = const [],
    this.mcpServers = const [],
    required this.collaboration,
    this.maxRework,
    this.leadFirstAnswer,
    this.maxLeadAnswers,
  });

  factory RoleView.fromJson(Map<String, dynamic> json) {
    final model = json['model'] is Map<String, dynamic>
        ? json['model'] as Map<String, dynamic>
        : null;
    final provider = model?['provider'] is Map<String, dynamic>
        ? model!['provider'] as Map<String, dynamic>
        : null;
    final rawWorkers = json['workers'] as List<dynamic>? ?? const [];
    final rawSkills = json['skills'] as List<dynamic>? ?? const [];
    final rawMcpServers =
        (json['mcpServers'] ?? json['mcp_servers']) as List<dynamic>? ??
        const [];
    final rawId = (json['id'] as String?)?.trim();
    final rawAvatar = (json['avatar'] as String?)?.trim();
    final rawThinking =
        ((json['thinkingLevel'] ?? json['thinking_level']) as String?)?.trim();
    final rawLeadFirst = json['leadFirstAnswer'] ?? json['lead_first_answer'];
    final rawMaxLeadAnswers =
        json['maxLeadAnswers'] ?? json['max_lead_answers'];
    return RoleView(
      id: rawId == null || rawId.isEmpty ? null : rawId,
      name: json['name'] as String? ?? '',
      avatar: rawAvatar == null || rawAvatar.isEmpty ? null : rawAvatar,
      prompt: json['prompt'] as String? ?? '',
      providerKind: provider?['kind'] as String? ?? '',
      providerName: provider?['name'] as String? ?? '',
      modelId: model?['modelId'] as String? ?? '',
      thinkingLevel: rawThinking == null || rawThinking.isEmpty
          ? null
          : rawThinking,
      workers: rawWorkers.map((e) => e.toString()).toList(),
      skills: rawSkills
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      mcpServers: rawMcpServers
          .map((e) => e.toString().trim().toLowerCase())
          .where((e) => e.isNotEmpty)
          .toList(),
      collaboration: json['collaboration'] as String? ?? 'solo',
      maxRework: (json['maxRework'] as num?)?.toInt(),
      leadFirstAnswer: rawLeadFirst is bool ? rawLeadFirst : null,
      maxLeadAnswers: (rawMaxLeadAnswers as num?)?.toInt(),
    );
  }

  Map<String, dynamic> toJson() => {
    if (id != null && id!.trim().isNotEmpty) 'id': id!.trim(),
    'name': name,
    if (avatar != null && avatar!.trim().isNotEmpty) 'avatar': avatar!.trim(),
    'prompt': prompt,
    'model': {
      'provider': {'name': providerName, 'kind': providerKind},
      'modelId': modelId,
    },
    if (thinkingLevel != null && thinkingLevel!.trim().isNotEmpty)
      'thinkingLevel': thinkingLevel!.trim(),
    'workers': workers,
    if (skills.isNotEmpty) 'skills': skills,
    if (mcpServers.isNotEmpty) 'mcpServers': mcpServers,
    'collaboration': collaboration,
    if (maxRework != null) 'maxRework': maxRework,
    if (leadFirstAnswer != null) 'leadFirstAnswer': leadFirstAnswer,
    if (maxLeadAnswers != null) 'maxLeadAnswers': maxLeadAnswers,
  };

  @override
  List<Object?> get props => [
    id,
    name,
    avatar,
    prompt,
    providerKind,
    providerName,
    modelId,
    thinkingLevel,
    workers,
    skills,
    mcpServers,
    collaboration,
    maxRework,
    leadFirstAnswer,
    maxLeadAnswers,
  ];
}

/// A configured project (local directory or remote git repo) returned by `/api/v1/projects`.
class ProjectView extends Equatable {
  final String? id;
  final String name;
  final String kind;
  final String? path;
  final String? gitUrl;
  final String? branch;
  final String? isolation;
  final String? baseBranch;
  final String? ownerRole;
  final String? description;
  final String? githubRepo;
  final String? resolvedGithubRepo;
  final String? linearTeamKey;

  const ProjectView({
    this.id,
    required this.name,
    required this.kind,
    this.path,
    this.gitUrl,
    this.branch,
    this.isolation,
    this.baseBranch,
    this.ownerRole,
    this.description,
    this.githubRepo,
    this.resolvedGithubRepo,
    this.linearTeamKey,
  });

  bool get isLocal => kind == 'local';
  bool get isGit => kind == 'git';
  String get location => isLocal ? (path ?? '') : (gitUrl ?? '');

  factory ProjectView.fromJson(Map<String, dynamic> json) {
    String? opt(String key, [String? alt]) {
      final raw = (json[key] ?? (alt != null ? json[alt] : null)) as String?;
      final trimmed = raw?.trim();
      return trimmed == null || trimmed.isEmpty ? null : trimmed;
    }

    return ProjectView(
      id: opt('id'),
      name: (json['name'] as String? ?? '').trim(),
      kind: (json['kind'] as String? ?? 'local').trim(),
      path: opt('path'),
      gitUrl: opt('gitUrl', 'git_url'),
      branch: opt('branch'),
      isolation: opt('isolation'),
      baseBranch: opt('baseBranch', 'base_branch'),
      ownerRole: opt('ownerRole', 'owner_role'),
      description: opt('description'),
      githubRepo: opt('githubRepo', 'github_repo'),
      resolvedGithubRepo: opt('resolvedGithubRepo', 'resolved_github_repo'),
      linearTeamKey: opt('linearTeamKey', 'linear_team_key'),
    );
  }

  Map<String, dynamic> toJson() => {
    if (id != null && id!.trim().isNotEmpty) 'id': id!.trim(),
    'name': name,
    'kind': kind,
    if (isLocal && path != null && path!.trim().isNotEmpty)
      'path': path!.trim(),
    if (isGit && gitUrl != null && gitUrl!.trim().isNotEmpty)
      'gitUrl': gitUrl!.trim(),
    if (isGit && branch != null && branch!.trim().isNotEmpty)
      'branch': branch!.trim(),
    if (isolation != null && isolation!.trim().isNotEmpty)
      'isolation': isolation!.trim(),
    if (baseBranch != null && baseBranch!.trim().isNotEmpty)
      'baseBranch': baseBranch!.trim(),
    if (ownerRole != null && ownerRole!.trim().isNotEmpty)
      'ownerRole': ownerRole!.trim(),
    if (description != null && description!.trim().isNotEmpty)
      'description': description!.trim(),
    if (githubRepo != null && githubRepo!.trim().isNotEmpty)
      'githubRepo': githubRepo!.trim(),
    if (linearTeamKey != null && linearTeamKey!.trim().isNotEmpty)
      'linearTeamKey': linearTeamKey!.trim(),
  };

  @override
  List<Object?> get props => [
    id,
    name,
    kind,
    path,
    gitUrl,
    branch,
    isolation,
    baseBranch,
    ownerRole,
    description,
    githubRepo,
    resolvedGithubRepo,
    linearTeamKey,
  ];
}

class ModelCatalogEntryView extends Equatable {
  final String id;
  final String? name;
  final int? contextWindow;

  const ModelCatalogEntryView({
    required this.id,
    this.name,
    this.contextWindow,
  });

  factory ModelCatalogEntryView.fromJson(Map<String, dynamic> json) {
    return ModelCatalogEntryView(
      id: (json['id'] as String? ?? '').trim(),
      name: (json['name'] as String?)?.trim(),
      contextWindow: (json['contextWindow'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [id, name, contextWindow];
}

class ModelCatalogProviderView extends Equatable {
  final String id;
  final bool local;
  final List<ModelCatalogEntryView> models;

  const ModelCatalogProviderView({
    required this.id,
    this.local = false,
    this.models = const [],
  });

  factory ModelCatalogProviderView.fromJson(Map<String, dynamic> json) {
    final rawModels = json['models'] as List<dynamic>? ?? const [];
    return ModelCatalogProviderView(
      id: (json['id'] as String? ?? '').trim(),
      local: json['local'] == true,
      models: rawModels
          .whereType<Map<String, dynamic>>()
          .map(ModelCatalogEntryView.fromJson)
          .where((m) => m.id.isNotEmpty)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [id, local, models];
}

class ModelCatalogView extends Equatable {
  final List<ModelCatalogProviderView> providers;
  final String? defaultProvider;
  final String? defaultModelId;

  const ModelCatalogView({
    this.providers = const [],
    this.defaultProvider,
    this.defaultModelId,
  });

  List<String> modelIdsForProvider(String providerId) {
    for (final p in providers) {
      if (p.id == providerId) {
        return p.models.map((m) => m.id).toList();
      }
    }
    return const [];
  }

  List<String> localGatewayModelIds() {
    final out = <String>[];
    final seen = <String>{};
    for (final p in providers) {
      if (!p.local) continue;
      for (final m in p.models) {
        if (seen.add(m.id)) out.add(m.id);
      }
    }
    return out;
  }

  factory ModelCatalogView.fromJson(Map<String, dynamic> json) {
    final rawProviders = json['providers'] as List<dynamic>? ?? const [];
    final rawDefault = json['defaultModel'] is Map<String, dynamic>
        ? json['defaultModel'] as Map<String, dynamic>
        : null;
    return ModelCatalogView(
      providers: rawProviders
          .whereType<Map<String, dynamic>>()
          .map(ModelCatalogProviderView.fromJson)
          .where((p) => p.id.isNotEmpty)
          .toList(),
      defaultProvider: (rawDefault?['provider'] as String?)?.trim(),
      defaultModelId: (rawDefault?['modelId'] as String?)?.trim(),
    );
  }

  @override
  List<Object?> get props => [providers, defaultProvider, defaultModelId];
}

/// Active Main Session (`hub.yaml` `main_session.model`) configuration.
class MainSessionModelView extends Equatable {
  final String provider;
  final String modelId;
  final String? thinkingLevel;

  const MainSessionModelView({
    required this.provider,
    required this.modelId,
    this.thinkingLevel,
  });

  String get fullId => '$provider/$modelId';

  factory MainSessionModelView.fromJson(Map<String, dynamic> json) {
    final rawThinking =
        ((json['thinkingLevel'] ?? json['thinking_level']) as String?)?.trim();
    return MainSessionModelView(
      provider: (json['provider'] as String? ?? '').trim(),
      modelId: (json['modelId'] as String? ?? '').trim(),
      thinkingLevel: rawThinking == null || rawThinking.isEmpty
          ? null
          : rawThinking,
    );
  }

  Map<String, dynamic> toJson() => {
    'provider': provider,
    'modelId': modelId,
    if (thinkingLevel != null && thinkingLevel!.trim().isNotEmpty)
      'thinkingLevel': thinkingLevel!.trim(),
  };

  @override
  List<Object?> get props => [provider, modelId, thinkingLevel];
}

/// A scheduled Cron job returned by `/api/v1/cron`.
class CronJobView extends Equatable {
  final String job;
  final bool enabled;
  final String? prompt;
  final String? role;
  final String? projectId;
  final String? project;
  final String ticketMode; // 'per_run' | 'long_lived'
  final String targetKind; // 'ticket' | 'main' | 'plan'
  final int? targetPlanId;
  final List<String> at;
  final int? everyMs;
  final List<int> weekdays; // 0 (Sun) .. 6 (Sat)
  final String? timezone;
  final String? cron;
  final List<int> nextRuns;
  final int? lastRunAt;
  final String? lastTicketId;
  final String? lastTicketPhase;

  const CronJobView({
    required this.job,
    this.enabled = true,
    this.prompt,
    this.role,
    this.projectId,
    this.project,
    this.ticketMode = 'per_run',
    this.targetKind = 'ticket',
    this.targetPlanId,
    this.at = const [],
    this.everyMs,
    this.weekdays = const [],
    this.timezone,
    this.cron,
    this.nextRuns = const [],
    this.lastRunAt,
    this.lastTicketId,
    this.lastTicketPhase,
  });

  String get scheduleSummary {
    if (cron != null && cron!.trim().isNotEmpty) {
      return 'Cron: ${cron!.trim()}';
    }
    if (everyMs != null && everyMs! > 0) {
      final mins = (everyMs! / 60000).round();
      if (mins >= 60 && mins % 60 == 0) return '每 ${mins ~/ 60} 小时';
      if (mins >= 1) return '每 $mins 分钟';
      return '每 ${(everyMs! / 1000).round()} 秒';
    }
    final times = at.isEmpty ? '未设置' : at.join(', ');
    if (weekdays.isNotEmpty) {
      const names = ['日', '一', '二', '三', '四', '五', '六'];
      final days = weekdays
          .where((d) => d >= 0 && d <= 6)
          .map((d) => names[d])
          .join('、');
      return '每周$days $times';
    }
    return '每天 $times';
  }

  CronJobView copyWith({
    String? job,
    bool? enabled,
    String? prompt,
    bool clearPrompt = false,
    String? role,
    bool clearRole = false,
    String? projectId,
    String? project,
    bool clearProject = false,
    String? ticketMode,
    String? targetKind,
    int? targetPlanId,
    bool clearTargetPlanId = false,
    List<String>? at,
    int? everyMs,
    bool clearEveryMs = false,
    List<int>? weekdays,
    String? timezone,
    bool clearTimezone = false,
    String? cron,
    bool clearCron = false,
    List<int>? nextRuns,
    int? lastRunAt,
    String? lastTicketId,
    String? lastTicketPhase,
  }) {
    return CronJobView(
      job: job ?? this.job,
      enabled: enabled ?? this.enabled,
      prompt: clearPrompt ? null : (prompt ?? this.prompt),
      role: clearRole ? null : (role ?? this.role),
      projectId: clearProject ? null : (projectId ?? this.projectId),
      project: clearProject ? null : (project ?? this.project),
      ticketMode: ticketMode ?? this.ticketMode,
      targetKind: targetKind ?? this.targetKind,
      targetPlanId: clearTargetPlanId
          ? null
          : (targetPlanId ?? this.targetPlanId),
      at: at ?? this.at,
      everyMs: clearEveryMs ? null : (everyMs ?? this.everyMs),
      weekdays: weekdays ?? this.weekdays,
      timezone: clearTimezone ? null : (timezone ?? this.timezone),
      cron: clearCron ? null : (cron ?? this.cron),
      nextRuns: nextRuns ?? this.nextRuns,
      lastRunAt: lastRunAt ?? this.lastRunAt,
      lastTicketId: lastTicketId ?? this.lastTicketId,
      lastTicketPhase: lastTicketPhase ?? this.lastTicketPhase,
    );
  }

  factory CronJobView.fromJson(Map<String, dynamic> json) {
    String? opt(String key, [String? alt]) {
      final raw = (json[key] ?? (alt != null ? json[alt] : null)) as String?;
      final trimmed = raw?.trim();
      return trimmed == null || trimmed.isEmpty ? null : trimmed;
    }

    final rawAt = json['at'] as List<dynamic>? ?? const [];
    final rawWeekdays = json['weekdays'] as List<dynamic>? ?? const [];
    final rawNext = json['nextRuns'] as List<dynamic>? ?? const [];
    final rawEvery = json['every_ms'] ?? json['everyMs'];
    final rawTarget = json['target'] is Map<String, dynamic>
        ? json['target'] as Map<String, dynamic>
        : null;
    final rawTargetKind = (rawTarget?['kind'] as String?)?.trim();
    final targetKind = (rawTargetKind == 'main' || rawTargetKind == 'plan')
        ? rawTargetKind!
        : 'ticket';
    final targetPlanId = (rawTarget?['planId'] as num?)?.toInt();
    return CronJobView(
      job: (json['job'] as String? ?? '').trim(),
      enabled: json['enabled'] as bool? ?? true,
      prompt: opt('prompt'),
      role: opt('role'),
      projectId: opt('projectId', 'project_id'),
      project: opt('project'),
      ticketMode: opt('ticketMode', 'ticket_mode') ?? 'per_run',
      targetKind: targetKind,
      targetPlanId: targetPlanId,
      at: rawAt
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      everyMs: (rawEvery as num?)?.toInt(),
      weekdays:
          rawWeekdays
              .whereType<num>()
              .map((e) => e.toInt())
              .where((d) => d >= 0 && d <= 6)
              .toList()
            ..sort(),
      timezone: opt('timezone'),
      cron: opt('cron'),
      nextRuns: rawNext.whereType<num>().map((e) => e.toInt()).toList(),
      lastRunAt: (json['lastRunAt'] as num?)?.toInt(),
      lastTicketId: opt('lastTicketId'),
      lastTicketPhase: opt('lastTicketPhase'),
    );
  }

  Map<String, dynamic> toJson() => {
    'job': job,
    'enabled': enabled,
    if (prompt != null && prompt!.trim().isNotEmpty) 'prompt': prompt!.trim(),
    if (role != null && role!.trim().isNotEmpty) 'role': role!.trim(),
    if (projectId != null && projectId!.trim().isNotEmpty)
      'projectId': projectId!.trim(),
    if (project != null && project!.trim().isNotEmpty)
      'project': project!.trim(),
    'ticketMode': ticketMode,
    if (targetKind != 'ticket')
      'target': {
        'kind': targetKind,
        if (targetKind == 'plan' && targetPlanId != null)
          'planId': targetPlanId,
      },
    if (at.isNotEmpty) 'at': at,
    if (everyMs != null && everyMs! > 0) 'every_ms': everyMs,
    if (weekdays.isNotEmpty) 'weekdays': weekdays,
    if (timezone != null && timezone!.trim().isNotEmpty)
      'timezone': timezone!.trim(),
    if (cron != null && cron!.trim().isNotEmpty) 'cron': cron!.trim(),
  };

  @override
  List<Object?> get props => [
    job,
    enabled,
    prompt,
    role,
    projectId,
    project,
    ticketMode,
    targetKind,
    targetPlanId,
    at,
    everyMs,
    weekdays,
    timezone,
    cron,
    nextRuns,
    lastRunAt,
    lastTicketId,
    lastTicketPhase,
  ];
}

Set<int> _parseCronFieldLocal(
  String raw,
  int min,
  int max,
  String label, {
  bool wrapSeven = false,
}) {
  final out = <int>{};
  for (final part in raw.split(',')) {
    if (part.isEmpty) throw FormatException('$label 字段包含空项');
    final slash = part.split('/');
    if (slash.length > 2) throw FormatException('$label 步长语法错误: $part');
    final rangeStr = slash[0];
    final step = slash.length == 2 ? int.tryParse(slash[1]) : 1;
    if (step == null || step <= 0) {
      throw FormatException('$label 步长必须为正整数');
    }
    int start;
    int end;
    if (rangeStr == '*') {
      start = min;
      end = max;
    } else if (rangeStr.contains('-')) {
      final bounds = rangeStr.split('-');
      if (bounds.length != 2) throw FormatException('$label 范围语法错误: $rangeStr');
      final a = int.tryParse(bounds[0]);
      final b = int.tryParse(bounds[1]);
      if (a == null || b == null || a < min || b > max || a > b) {
        throw FormatException('$label 范围超出 [$min, $max]: $rangeStr');
      }
      start = a;
      end = b;
    } else {
      final v = int.tryParse(rangeStr);
      if (v == null || v < min || v > max) {
        throw FormatException('$label 数值超出 [$min, $max]: $rangeStr');
      }
      start = v;
      end = slash.length == 2 ? max : v;
    }
    for (var v = start; v <= end; v += step) {
      out.add(wrapSeven && v == 7 ? 0 : v);
    }
  }
  if (out.isEmpty) throw FormatException('$label 无匹配值');
  return out;
}

/// Computes a local preview of the next [count] trigger times for [job]
/// while editing in the GUI form.
///
/// When [job.timezone] is set, validates it against the bundled IANA database
/// and evaluates `cron` and `at` (`daily`/`weekly`) schedules in that timezone
/// using `TZDateTime` to match Hub `previewNextRuns` semantics.
({List<DateTime> runs, String? error}) previewCronNextRunsLocal(
  CronJobView job,
  DateTime now, {
  int count = 5,
}) {
  if (!job.enabled || count <= 0) return (runs: const [], error: null);
  final tzError = validateIanaTimezone(job.timezone);
  if (tzError != null) {
    return (runs: const [], error: tzError);
  }
  final location = resolveIanaLocation(job.timezone);
  final expr = job.cron?.trim();
  if (expr != null && expr.isNotEmpty) {
    final fields = expr.split(RegExp(r'\s+'));
    if (fields.length != 5) {
      return (runs: const [], error: 'Cron 表达式必须包含 5 段（分 时 日 月 周）');
    }
    try {
      final mins = _parseCronFieldLocal(fields[0], 0, 59, '分钟');
      final hours = _parseCronFieldLocal(fields[1], 0, 23, '小时');
      final doms = _parseCronFieldLocal(fields[2], 1, 31, '日期');
      final months = _parseCronFieldLocal(fields[3], 1, 12, '月份');
      final dows = _parseCronFieldLocal(fields[4], 0, 7, '星期', wrapSeven: true);
      final domWild = fields[2] == '*';
      final dowWild = fields[4] == '*';

      final out = <DateTime>[];
      final nowMs = now.millisecondsSinceEpoch;
      var cursorMs = (nowMs ~/ 60000) * 60000 + 60000;
      final limitMs = nowMs + 366 * 24 * 3600000;
      var guard = 0;
      while (out.length < count && cursorMs <= limitMs && guard++ < 600000) {
        final DateTime p = location != null
            ? tz.TZDateTime.fromMillisecondsSinceEpoch(location, cursorMs)
            : DateTime.fromMillisecondsSinceEpoch(cursorMs);
        final dow = p.weekday % 7;
        final dayOk =
            months.contains(p.month) &&
            ((!domWild && !dowWild)
                ? (doms.contains(p.day) || dows.contains(dow))
                : (doms.contains(p.day) && dows.contains(dow)));
        if (!dayOk) {
          final minsLeftToday = (23 - p.hour) * 60 + (60 - p.minute);
          cursorMs += (minsLeftToday > 1 ? minsLeftToday : 1) * 60000;
          continue;
        }
        if (!hours.contains(p.hour)) {
          final minsLeftHour = 60 - p.minute;
          cursorMs += (minsLeftHour > 1 ? minsLeftHour : 1) * 60000;
          continue;
        }
        if (mins.contains(p.minute)) {
          out.add(DateTime.fromMillisecondsSinceEpoch(cursorMs));
        }
        cursorMs += 60000;
      }
      return (runs: out, error: null);
    } on FormatException catch (e) {
      return (runs: const [], error: e.message);
    }
  }
  if (job.everyMs != null && job.everyMs! > 0) {
    final ms = job.everyMs!;
    final base = (now.millisecondsSinceEpoch ~/ ms) * ms;
    return (
      runs: [
        for (var k = 1; k <= count; k++)
          DateTime.fromMillisecondsSinceEpoch(base + k * ms),
      ],
      error: null,
    );
  }
  if (job.at.isEmpty) {
    return (runs: const [], error: '请至少配置触发时间、间隔或 Cron 表达式');
  }
  final parsedTimes = <(int, int)>[];
  for (final t in job.at) {
    final m = RegExp(r'^([01]\d|2[0-3]):([0-5]\d)$').firstMatch(t.trim());
    if (m == null) {
      return (runs: const [], error: '时间格式须为 HH:MM（收到：$t）');
    }
    parsedTimes.add((int.parse(m.group(1)!), int.parse(m.group(2)!)));
  }
  final allowedDays = job.weekdays.isEmpty ? null : job.weekdays.toSet();
  final candidates = <DateTime>[];
  final nowMs = now.millisecondsSinceEpoch;
  final DateTime today = location != null
      ? tz.TZDateTime.fromMillisecondsSinceEpoch(location, nowMs)
      : now.toLocal();
  for (var offset = 0; offset < 14 && candidates.length < count * 2; offset++) {
    final cal = DateTime.utc(today.year, today.month, today.day + offset);
    if (allowedDays != null && !allowedDays.contains(cal.weekday % 7)) {
      continue;
    }
    for (final (h, m) in parsedTimes) {
      final dtMs = location != null
          ? tz.TZDateTime(
              location,
              cal.year,
              cal.month,
              cal.day,
              h,
              m,
            ).millisecondsSinceEpoch
          : DateTime(cal.year, cal.month, cal.day, h, m).millisecondsSinceEpoch;
      if (dtMs > nowMs) {
        candidates.add(DateTime.fromMillisecondsSinceEpoch(dtMs));
      }
    }
  }
  candidates.sort();
  return (runs: candidates.take(count).toList(), error: null);
}

/// Summary of a machine-local Skill loaded by the Runner (`workers.yaml` `skills.local`, E8).
class LocalSkillSummaryView extends Equatable {
  final String name;
  final String version;
  final String bind; // 'always' | 'match'
  final String? whenCapability;
  final String report;
  final String? description;
  final Map<String, String> frontmatter;
  final List<String> files;

  const LocalSkillSummaryView({
    required this.name,
    required this.version,
    this.bind = 'always',
    this.whenCapability,
    this.report = 'name_and_hash',
    this.description,
    this.frontmatter = const {},
    this.files = const [],
  });

  factory LocalSkillSummaryView.fromJson(Map<String, dynamic> json) {
    final when = json['when'] is Map<String, dynamic>
        ? json['when'] as Map<String, dynamic>
        : null;
    final rawFm = json['frontmatter'] is Map
        ? (json['frontmatter'] as Map).map(
            (k, v) => MapEntry(k.toString(), v.toString()),
          )
        : const <String, String>{};
    final rawFiles = json['files'] as List<dynamic>? ?? const [];
    final rawDesc = (json['description'] as String?)?.trim();
    final rawCap = (when?['capability'] as String?)?.trim();
    return LocalSkillSummaryView(
      name: (json['name'] as String? ?? '').trim(),
      version: (json['version'] as String? ?? '').trim(),
      bind: (json['bind'] as String? ?? 'always').trim(),
      whenCapability: rawCap == null || rawCap.isEmpty ? null : rawCap,
      report: (json['report'] as String? ?? 'name_and_hash').trim(),
      description: rawDesc == null || rawDesc.isEmpty ? null : rawDesc,
      frontmatter: rawFm,
      files: rawFiles.map((e) => e.toString()).toList(),
    );
  }

  @override
  List<Object?> get props => [
    name,
    version,
    bind,
    whenCapability,
    report,
    description,
    frontmatter,
    files,
  ];
}

/// Content of a single file inside a local Skill directory (E8).
class SkillFileView extends Equatable {
  final String name;
  final String path;
  final String content;

  const SkillFileView({
    required this.name,
    required this.path,
    required this.content,
  });

  factory SkillFileView.fromJson(Map<String, dynamic> json) {
    return SkillFileView(
      name: (json['name'] as String? ?? '').trim(),
      path: (json['path'] as String? ?? '').trim(),
      content: json['content'] as String? ?? '',
    );
  }

  /// Splits leading YAML frontmatter (`--- ... ---`) from Markdown body.
  static ({Map<String, String> frontmatter, String body}) splitFrontmatter(
    String raw,
  ) {
    final m = RegExp(r'^---\r?\n([\s\S]*?)\r?\n---(?:\r?\n|$)').firstMatch(raw);
    if (m == null) return (frontmatter: const {}, body: raw);
    final fm = <String, String>{};
    for (final line in m.group(1)!.split(RegExp(r'\r?\n'))) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      final key = line.substring(0, idx).trim();
      final val = line.substring(idx + 1).trim();
      if (key.isNotEmpty && val.isNotEmpty) fm[key] = val;
    }
    return (frontmatter: fm, body: raw.substring(m.end));
  }

  @override
  List<Object?> get props => [name, path, content];
}

/// Probe result for a local agent CLI runtime (`claude`, `codex`, `pi`, E8).
class RuntimeProbeView extends Equatable {
  final String agent;
  final String bin;
  final bool available;
  final String? version;
  final String? authStatus; // 'authenticated' | 'unauthenticated' | 'unknown'
  final String? authDetail;
  final String? error;

  const RuntimeProbeView({
    required this.agent,
    required this.bin,
    required this.available,
    this.version,
    this.authStatus,
    this.authDetail,
    this.error,
  });

  String get displayLabel => switch (agent) {
    'claude_code' => 'Claude Code',
    'codex' => 'Codex',
    'pi' => 'Pi',
    _ => agent,
  };

  bool get isAuthenticated => available && authStatus == 'authenticated';

  bool get isUnauthenticated => available && authStatus == 'unauthenticated';

  bool get isAuthUnknown => available && authStatus == 'unknown';

  /// CLI login command matching `src/hub/inspect/doctor.ts` (`loginRemediationForAgent`).
  String? get loginCommand => switch (agent) {
    'claude_code' => 'claude auth login',
    'codex' => 'codex login',
    _ => null,
  };

  /// Human-readable login/config guidance matching `src/hub/inspect/doctor.ts`.
  String get loginGuidance => switch (agent) {
    'claude_code' => '在终端运行 claude auth login（或配置 ANTHROPIC_API_KEY）',
    'codex' => '在终端运行 codex login（或配置 OPENAI_API_KEY）',
    'pi' =>
      '配置 ~/.pi/agent/models.json（或设置 ANTHROPIC_API_KEY / OPENAI_API_KEY）',
    _ => '请先完成 $agent 登录认证',
  };

  factory RuntimeProbeView.fromJson(Map<String, dynamic> json) {
    final rawVer = (json['version'] as String?)?.trim();
    final rawAuthStatus = (json['authStatus'] as String?)?.trim();
    final rawAuthDetail = (json['authDetail'] as String?)?.trim();
    final rawErr = (json['error'] as String?)?.trim();
    return RuntimeProbeView(
      agent: (json['agent'] as String? ?? '').trim(),
      bin: (json['bin'] as String? ?? '').trim(),
      available: json['available'] as bool? ?? false,
      version: rawVer == null || rawVer.isEmpty ? null : rawVer,
      authStatus: rawAuthStatus == null || rawAuthStatus.isEmpty
          ? null
          : rawAuthStatus,
      authDetail: rawAuthDetail == null || rawAuthDetail.isEmpty
          ? null
          : rawAuthDetail,
      error: rawErr == null || rawErr.isEmpty ? null : rawErr,
    );
  }

  @override
  List<Object?> get props => [
    agent,
    bin,
    available,
    version,
    authStatus,
    authDetail,
    error,
  ];
}

class IntegrationSecretStatusView extends Equatable {
  final bool configured;
  final String? hint;

  const IntegrationSecretStatusView({required this.configured, this.hint});

  factory IntegrationSecretStatusView.fromJson(Map<String, dynamic> json) {
    final rawHint = (json['hint'] as String?)?.trim();
    return IntegrationSecretStatusView(
      configured: json['configured'] as bool? ?? false,
      hint: rawHint == null || rawHint.isEmpty ? null : rawHint,
    );
  }

  @override
  List<Object?> get props => [configured, hint];
}

class McpToolSummaryView extends Equatable {
  final String name;
  final String? description;
  final bool? readOnlyHint;
  final bool? destructiveHint;

  const McpToolSummaryView({
    required this.name,
    this.description,
    this.readOnlyHint,
    this.destructiveHint,
  });

  factory McpToolSummaryView.fromJson(Map<String, dynamic> json) {
    final desc = (json['description'] as String?)?.trim();
    return McpToolSummaryView(
      name: (json['name'] as String? ?? '').trim(),
      description: desc == null || desc.isEmpty ? null : desc,
      readOnlyHint: json['readOnlyHint'] as bool?,
      destructiveHint: json['destructiveHint'] as bool?,
    );
  }

  @override
  List<Object?> get props => [name, description, readOnlyHint, destructiveHint];
}

class PluginDisplayMetaView extends Equatable {
  final String? label;
  final String? avatar;
  final String? accentColor;

  const PluginDisplayMetaView({this.label, this.avatar, this.accentColor});

  factory PluginDisplayMetaView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    return PluginDisplayMetaView(
      label: optStr(json['label']),
      avatar: optStr(json['avatar']),
      accentColor: optStr(json['accentColor']),
    );
  }

  Map<String, dynamic> toJson() => {
    if (label != null && label!.trim().isNotEmpty) 'label': label!.trim(),
    if (avatar != null && avatar!.trim().isNotEmpty) 'avatar': avatar!.trim(),
    if (accentColor != null && accentColor!.trim().isNotEmpty)
      'accentColor': accentColor!.trim(),
  };

  @override
  List<Object?> get props => [label, avatar, accentColor];
}

class PluginRuntimeMetaView extends Equatable {
  final String name;
  final String? version;
  final String sourceName;
  final bool? humanChannel;
  final PluginDisplayMetaView? display;
  final Map<String, dynamic> capabilities;

  const PluginRuntimeMetaView({
    required this.name,
    this.version,
    required this.sourceName,
    this.humanChannel,
    this.display,
    this.capabilities = const {},
  });

  factory PluginRuntimeMetaView.fromJson(Map<String, dynamic> json) {
    final rawVer = (json['version'] as String?)?.trim();
    final rawDisplay = json['display'] is Map<String, dynamic>
        ? PluginDisplayMetaView.fromJson(
            json['display'] as Map<String, dynamic>,
          )
        : null;
    final rawCaps = json['capabilities'] is Map<String, dynamic>
        ? Map<String, dynamic>.from(
            json['capabilities'] as Map<String, dynamic>,
          )
        : const <String, dynamic>{};
    return PluginRuntimeMetaView(
      name: (json['name'] as String? ?? '').trim(),
      version: rawVer == null || rawVer.isEmpty ? null : rawVer,
      sourceName: (json['sourceName'] as String? ?? '').trim(),
      humanChannel: json['humanChannel'] as bool?,
      display: rawDisplay,
      capabilities: rawCaps,
    );
  }

  bool get supportsChannel {
    final ch = capabilities['channel'];
    return ch is Map<String, dynamic> || ch == true;
  }

  bool get supportsNotices => capabilities['notices'] == true;
  bool get supportsWebhookTransform => capabilities['webhookTransform'] == true;

  List<String> get authModes {
    final rawAuth = capabilities['auth'];
    if (rawAuth is Map<String, dynamic>) {
      final rawModes = rawAuth['modes'];
      if (rawModes is List<dynamic>) {
        return rawModes
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList();
      }
    }
    return const [];
  }

  @override
  List<Object?> get props => [
    name,
    version,
    sourceName,
    humanChannel,
    display,
    capabilities,
  ];
}

class PluginConfigFieldOptionView extends Equatable {
  final String value;
  final String? label;

  const PluginConfigFieldOptionView({required this.value, this.label});

  factory PluginConfigFieldOptionView.fromJson(Map<String, dynamic> json) {
    final rawLabel = (json['label'] as String?)?.trim();
    return PluginConfigFieldOptionView(
      value: (json['value'] as String? ?? '').trim(),
      label: rawLabel == null || rawLabel.isEmpty ? null : rawLabel,
    );
  }

  @override
  List<Object?> get props => [value, label];
}

class PluginConfigFieldConditionView extends Equatable {
  final Object? equals;
  final bool hasEquals;
  final Object? notEquals;
  final bool hasNotEquals;
  final List<Object>? inValues;
  final List<Object>? notInValues;

  const PluginConfigFieldConditionView({
    this.equals,
    bool? hasEquals,
    this.notEquals,
    bool? hasNotEquals,
    this.inValues,
    this.notInValues,
  }) : hasEquals = hasEquals ?? (equals != null),
       hasNotEquals = hasNotEquals ?? (notEquals != null);

  static const Set<String> _validOperators = {
    'equals',
    'notEquals',
    'not',
    'in',
    'notIn',
  };

  static bool _isScalar(Object? raw) =>
      raw is String || (raw is num && raw.isFinite) || raw is bool;

  static List<Object>? _parseScalarList(Object? raw) {
    if (raw is! List<dynamic> || raw.isEmpty) return null;
    final out = <Object>[];
    for (final item in raw) {
      if (!_isScalar(item)) return null;
      out.add(item as Object);
    }
    return List.unmodifiable(out);
  }

  static PluginConfigFieldConditionView? tryFromJson(Object? raw) {
    if (_isScalar(raw)) {
      return PluginConfigFieldConditionView(equals: raw, hasEquals: true);
    }
    if (raw is List<dynamic>) {
      final list = _parseScalarList(raw);
      return list == null
          ? null
          : PluginConfigFieldConditionView(inValues: list);
    }
    if (raw is! Map<String, dynamic> || raw.isEmpty) return null;
    for (final op in raw.keys) {
      if (!_validOperators.contains(op)) return null;
    }
    Object? eqVal;
    var hasEq = false;
    if (raw.containsKey('equals')) {
      if (!_isScalar(raw['equals'])) return null;
      hasEq = true;
      eqVal = raw['equals'];
    }
    Object? neqVal;
    var hasNeq = false;
    if (raw.containsKey('notEquals')) {
      if (!_isScalar(raw['notEquals'])) return null;
      hasNeq = true;
      neqVal = raw['notEquals'];
    }
    if (raw.containsKey('not')) {
      if (!_isScalar(raw['not'])) return null;
      if (hasNeq && neqVal != raw['not']) return null;
      hasNeq = true;
      neqVal = raw['not'];
    }
    List<Object>? inList;
    if (raw.containsKey('in')) {
      inList = _parseScalarList(raw['in']);
      if (inList == null) return null;
    }
    List<Object>? notInList;
    if (raw.containsKey('notIn')) {
      notInList = _parseScalarList(raw['notIn']);
      if (notInList == null) return null;
    }
    if (!hasEq && !hasNeq && inList == null && notInList == null) {
      return null;
    }
    return PluginConfigFieldConditionView(
      equals: eqVal,
      hasEquals: hasEq,
      notEquals: neqVal,
      hasNotEquals: hasNeq,
      inValues: inList,
      notInValues: notInList,
    );
  }

  bool matches(Object? actual) {
    if (hasEquals && actual != equals) return false;
    if (hasNotEquals && actual == notEquals) return false;
    if (inValues != null && !inValues!.any((v) => v == actual)) return false;
    if (notInValues != null && notInValues!.any((v) => v == actual)) {
      return false;
    }
    return true;
  }

  @override
  List<Object?> get props => [
    equals,
    hasEquals,
    notEquals,
    hasNotEquals,
    inValues,
    notInValues,
  ];
}

class PluginConfigFieldPredicateView extends Equatable {
  final Map<String, PluginConfigFieldConditionView> conditions;

  const PluginConfigFieldPredicateView(this.conditions);

  static PluginConfigFieldPredicateView? tryFromJson(Object? raw) {
    if (raw is! Map<String, dynamic> || raw.isEmpty) return null;
    final out = <String, PluginConfigFieldConditionView>{};
    for (final entry in raw.entries) {
      final key = entry.key.trim();
      if (key.isEmpty) return null;
      final cond = PluginConfigFieldConditionView.tryFromJson(entry.value);
      if (cond == null) return null;
      out[key] = cond;
    }
    return out.isEmpty
        ? null
        : PluginConfigFieldPredicateView(Map.unmodifiable(out));
  }

  bool matches(Map<String, Object?> values) {
    for (final entry in conditions.entries) {
      if (!entry.value.matches(values[entry.key])) return false;
    }
    return true;
  }

  @override
  List<Object?> get props => [conditions];
}

class PluginConfigFieldView extends Equatable {
  final String key;
  final String label;
  final String
  type; // string | number | boolean | enum | string_list | secret | kv
  final bool requiredField;
  final String? description;
  final String? placeholder;
  final Object? defaultValue;
  final List<PluginConfigFieldOptionView> options;
  final String section; // basic | advanced
  final PluginConfigFieldPredicateView? visibleWhen;
  final PluginConfigFieldPredicateView? requiredWhen;

  const PluginConfigFieldView({
    required this.key,
    required this.label,
    required this.type,
    this.requiredField = false,
    this.description,
    this.placeholder,
    this.defaultValue,
    this.options = const [],
    this.section = 'basic',
    this.visibleWhen,
    this.requiredWhen,
  });

  bool isVisibleFor(Map<String, Object?> values) =>
      visibleWhen == null || visibleWhen!.matches(values);

  bool isRequiredFor(Map<String, Object?> values) =>
      requiredField || (requiredWhen != null && requiredWhen!.matches(values));

  factory PluginConfigFieldView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    final rawOptions = json['options'] as List<dynamic>? ?? const [];
    final options = <PluginConfigFieldOptionView>[];
    for (final item in rawOptions) {
      if (item is Map<String, dynamic>) {
        options.add(PluginConfigFieldOptionView.fromJson(item));
      } else if (item is String && item.trim().isNotEmpty) {
        options.add(PluginConfigFieldOptionView(value: item.trim()));
      }
    }
    return PluginConfigFieldView(
      key: (json['key'] as String? ?? '').trim(),
      label: (json['label'] as String? ?? '').trim(),
      type: (json['type'] as String? ?? 'string').trim(),
      requiredField: json['required'] == true,
      description: optStr(json['description']),
      placeholder: optStr(json['placeholder']),
      defaultValue: json['defaultValue'],
      options: options,
      section: (json['section'] as String?)?.trim() == 'advanced'
          ? 'advanced'
          : 'basic',
      visibleWhen: PluginConfigFieldPredicateView.tryFromJson(
        json['visibleWhen'],
      ),
      requiredWhen: PluginConfigFieldPredicateView.tryFromJson(
        json['requiredWhen'],
      ),
    );
  }

  @override
  List<Object?> get props => [
    key,
    label,
    type,
    requiredField,
    description,
    placeholder,
    defaultValue,
    options,
    section,
    visibleWhen,
    requiredWhen,
  ];
}

class VaultCredentialSummaryView extends Equatable {
  final bool configured;
  final String backend;
  final int? expiresAt;
  final bool expired;
  final bool hasRefreshToken;
  final String? accountId;
  final String? accountLabel;
  final String? scope;
  final int? updatedAt;

  const VaultCredentialSummaryView({
    this.configured = false,
    this.backend = 'file',
    this.expiresAt,
    this.expired = false,
    this.hasRefreshToken = false,
    this.accountId,
    this.accountLabel,
    this.scope,
    this.updatedAt,
  });

  factory VaultCredentialSummaryView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    return VaultCredentialSummaryView(
      configured: json['configured'] == true,
      backend: optStr(json['backend']) ?? 'file',
      expiresAt: (json['expiresAt'] as num?)?.toInt(),
      expired: json['expired'] == true,
      hasRefreshToken: json['hasRefreshToken'] == true,
      accountId: optStr(json['accountId']),
      accountLabel: optStr(json['accountLabel']),
      scope: optStr(json['scope']),
      updatedAt: (json['updatedAt'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [
    configured,
    backend,
    expiresAt,
    expired,
    hasRefreshToken,
    accountId,
    accountLabel,
    scope,
    updatedAt,
  ];
}

class PluginRemediationView extends Equatable {
  final List<String> missing;
  final String? installCommand;
  final String? loginCommand;
  final String? docUrl;
  final String? summary;

  const PluginRemediationView({
    this.missing = const [],
    this.installCommand,
    this.loginCommand,
    this.docUrl,
    this.summary,
  });

  factory PluginRemediationView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    final rawMissing = json['missing'] as List<dynamic>? ?? const [];
    return PluginRemediationView(
      missing: rawMissing
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      installCommand: optStr(json['installCommand']),
      loginCommand: optStr(json['loginCommand']),
      docUrl: optStr(json['docUrl']),
      summary: optStr(json['summary']),
    );
  }

  @override
  List<Object?> get props => [
    missing,
    installCommand,
    loginCommand,
    docUrl,
    summary,
  ];
}

class PluginPrerequisiteStatusView extends Equatable {
  final String id;
  final String label;
  final String kind;
  final String command;
  final bool optional;
  final String status; // ok | missing | version_mismatch | error
  final String? resolvedPath;
  final String? detectedVersion;
  final String? minVersion;
  final String? installCommand;
  final String? manualUrl;
  final String? detail;

  const PluginPrerequisiteStatusView({
    required this.id,
    required this.label,
    this.kind = 'binary',
    required this.command,
    this.optional = false,
    this.status = 'missing',
    this.resolvedPath,
    this.detectedVersion,
    this.minVersion,
    this.installCommand,
    this.manualUrl,
    this.detail,
  });

  factory PluginPrerequisiteStatusView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    return PluginPrerequisiteStatusView(
      id: (json['id'] as String? ?? '').trim(),
      label: (json['label'] as String? ?? '').trim(),
      kind: (json['kind'] as String? ?? 'binary').trim(),
      command: (json['command'] as String? ?? '').trim(),
      optional: json['optional'] == true,
      status: (json['status'] as String? ?? 'missing').trim(),
      resolvedPath: optStr(json['resolvedPath']),
      detectedVersion: optStr(json['detectedVersion']),
      minVersion: optStr(json['minVersion']),
      installCommand: optStr(json['installCommand']),
      manualUrl: optStr(json['manualUrl']),
      detail: optStr(json['detail']),
    );
  }

  @override
  List<Object?> get props => [
    id,
    label,
    kind,
    command,
    optional,
    status,
    resolvedPath,
    detectedVersion,
    minVersion,
    installCommand,
    manualUrl,
    detail,
  ];
}

class PluginSetupStepView extends Equatable {
  final String label;
  final String command;
  final List<String> args;
  final int? timeoutSec;

  const PluginSetupStepView({
    required this.label,
    required this.command,
    this.args = const [],
    this.timeoutSec,
  });

  String get commandLine => [command, ...args].join(' ');

  factory PluginSetupStepView.fromJson(Map<String, dynamic> json) {
    final rawArgs = json['args'] as List<dynamic>? ?? const [];
    final cmd = (json['command'] as String? ?? '').trim();
    final lbl = (json['label'] as String? ?? '').trim();
    return PluginSetupStepView(
      label: lbl.isEmpty ? cmd : lbl,
      command: cmd,
      args: rawArgs.map((e) => e.toString()).toList(),
      timeoutSec: (json['timeoutSec'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [label, command, args, timeoutSec];
}

class InstalledPluginView extends Equatable {
  final String id;
  final String name;
  final String? version;
  final String? description;
  final String? sourceName;
  final bool? humanChannel;
  final PluginDisplayMetaView? display;
  final String command;
  final List<String> args;
  final Map<String, String> env;
  final Map<String, bool> capabilities;
  final List<PluginConfigFieldView> configSchema;
  final String? compatibilityError;
  final String? installMode;
  final String? installSource;
  final String? authMode;
  final String? authLoginCommand;
  final String? authDescription;
  final List<PluginSetupStepView> setupSteps;
  final String? installLogPath;
  final List<PluginPrerequisiteStatusView> prerequisiteStatus;
  final String dir;

  const InstalledPluginView({
    required this.id,
    required this.name,
    this.version,
    this.description,
    this.sourceName,
    this.humanChannel,
    this.display,
    required this.command,
    this.args = const [],
    this.env = const {},
    this.capabilities = const {},
    this.configSchema = const [],
    this.compatibilityError,
    this.installMode,
    this.installSource,
    this.authMode,
    this.authLoginCommand,
    this.authDescription,
    this.setupSteps = const [],
    this.installLogPath,
    this.prerequisiteStatus = const [],
    this.dir = '',
  });

  int get missingPrerequisiteCount =>
      prerequisiteStatus.where((p) => p.status != 'ok' && !p.optional).length;

  factory InstalledPluginView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    final entry = json['entry'] is Map<String, dynamic>
        ? json['entry'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final rawArgs = entry['args'] as List<dynamic>? ?? const [];
    final rawEnv = entry['env'] is Map<String, dynamic>
        ? entry['env'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final env = <String, String>{};
    for (final e in rawEnv.entries) {
      if (e.value is String) env[e.key] = e.value as String;
    }
    final rawCaps = json['capabilities'] is Map<String, dynamic>
        ? json['capabilities'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final caps = <String, bool>{};
    for (final e in rawCaps.entries) {
      if (e.value is bool) caps[e.key] = e.value as bool;
    }
    final rawSchema = json['configSchema'] as List<dynamic>? ?? const [];
    final rawPrereqStatus =
        json['prerequisiteStatus'] as List<dynamic>? ?? const [];
    final rawInstallMeta = json['installMeta'] is Map<String, dynamic>
        ? json['installMeta'] as Map<String, dynamic>
        : null;
    final rawAuth = json['auth'] is Map<String, dynamic>
        ? json['auth'] as Map<String, dynamic>
        : null;
    final rawSetup = json['setup'] is Map<String, dynamic>
        ? json['setup'] as Map<String, dynamic>
        : null;
    final rawSteps = rawSetup?['steps'] as List<dynamic>? ?? const [];
    final display = json['display'] is Map<String, dynamic>
        ? PluginDisplayMetaView.fromJson(
            json['display'] as Map<String, dynamic>,
          )
        : null;
    return InstalledPluginView(
      id: (json['id'] as String? ?? '').trim(),
      name: (json['name'] as String? ?? '').trim(),
      version: optStr(json['version']),
      description: optStr(json['description']),
      sourceName: optStr(json['sourceName']),
      humanChannel: json['humanChannel'] as bool?,
      display: display,
      command: (entry['command'] as String? ?? '').trim(),
      args: rawArgs.map((e) => e.toString()).toList(),
      env: env,
      capabilities: caps,
      configSchema: rawSchema
          .whereType<Map<String, dynamic>>()
          .map(PluginConfigFieldView.fromJson)
          .toList(),
      compatibilityError: optStr(json['compatibilityError']),
      installMode: rawInstallMeta == null
          ? null
          : optStr(rawInstallMeta['mode']),
      installSource: rawInstallMeta == null
          ? null
          : optStr(rawInstallMeta['source']),
      authMode: rawAuth == null ? null : optStr(rawAuth['mode']),
      authLoginCommand: rawAuth == null
          ? null
          : optStr(rawAuth['loginCommand']),
      authDescription: rawAuth == null ? null : optStr(rawAuth['description']),
      setupSteps: rawSteps
          .whereType<Map<String, dynamic>>()
          .map(PluginSetupStepView.fromJson)
          .toList(),
      installLogPath: optStr(json['installLogPath']),
      prerequisiteStatus: rawPrereqStatus
          .whereType<Map<String, dynamic>>()
          .map(PluginPrerequisiteStatusView.fromJson)
          .toList(),
      dir: (json['dir'] as String? ?? '').trim(),
    );
  }

  @override
  List<Object?> get props => [
    id,
    name,
    version,
    description,
    sourceName,
    humanChannel,
    display,
    command,
    args,
    env,
    capabilities,
    configSchema,
    compatibilityError,
    installMode,
    installSource,
    authMode,
    authLoginCommand,
    authDescription,
    setupSteps,
    installLogPath,
    prerequisiteStatus,
    dir,
  ];
}

class PluginInstallPreviewView extends Equatable {
  final InstalledPluginView plugin;
  final String sourceKind;
  final String sourceRaw;
  final String mode;
  final String? compatibilityError;
  final List<PluginPrerequisiteStatusView> prerequisites;
  final List<PluginPrerequisiteStatusView> missingPrerequisites;
  final List<PluginSetupStepView> setupSteps;
  final bool alreadyInstalled;
  final String? existingVersion;
  final String? existingMode;

  const PluginInstallPreviewView({
    required this.plugin,
    this.sourceKind = 'local',
    this.sourceRaw = '',
    this.mode = 'managed',
    this.compatibilityError,
    this.prerequisites = const [],
    this.missingPrerequisites = const [],
    this.setupSteps = const [],
    this.alreadyInstalled = false,
    this.existingVersion,
    this.existingMode,
  });

  factory PluginInstallPreviewView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    final rawPlugin = json['plugin'] is Map<String, dynamic>
        ? json['plugin'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final rawSource = json['source'] is Map<String, dynamic>
        ? json['source'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final rawPrereqs = json['prerequisites'] as List<dynamic>? ?? const [];
    final rawMissing =
        json['missingPrerequisites'] as List<dynamic>? ?? const [];
    final rawSteps = json['setupSteps'] as List<dynamic>? ?? const [];
    return PluginInstallPreviewView(
      plugin: InstalledPluginView.fromJson(rawPlugin),
      sourceKind: optStr(rawSource['kind']) ?? 'local',
      sourceRaw: optStr(rawSource['raw']) ?? '',
      mode: optStr(json['mode']) ?? 'managed',
      compatibilityError: optStr(json['compatibilityError']),
      prerequisites: rawPrereqs
          .whereType<Map<String, dynamic>>()
          .map(PluginPrerequisiteStatusView.fromJson)
          .toList(),
      missingPrerequisites: rawMissing
          .whereType<Map<String, dynamic>>()
          .map(PluginPrerequisiteStatusView.fromJson)
          .toList(),
      setupSteps: rawSteps
          .whereType<Map<String, dynamic>>()
          .map(PluginSetupStepView.fromJson)
          .toList(),
      alreadyInstalled: json['alreadyInstalled'] == true,
      existingVersion: optStr(json['existingVersion']),
      existingMode: optStr(json['existingMode']),
    );
  }

  @override
  List<Object?> get props => [
    plugin,
    sourceKind,
    sourceRaw,
    mode,
    compatibilityError,
    prerequisites,
    missingPrerequisites,
    setupSteps,
    alreadyInstalled,
    existingVersion,
    existingMode,
  ];
}

class PluginStepLogView extends Equatable {
  final String label;
  final String command;
  final bool ok;
  final int? exitCode;
  final int durationMs;
  final String? stdout;
  final String? stderr;

  const PluginStepLogView({
    required this.label,
    required this.command,
    required this.ok,
    this.exitCode,
    this.durationMs = 0,
    this.stdout,
    this.stderr,
  });

  factory PluginStepLogView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    return PluginStepLogView(
      label: (json['label'] as String? ?? '').trim(),
      command: (json['command'] as String? ?? '').trim(),
      ok: json['ok'] == true,
      exitCode: (json['exitCode'] as num?)?.toInt(),
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      stdout: optStr(json['stdout']),
      stderr: optStr(json['stderr']),
    );
  }

  @override
  List<Object?> get props => [
    label,
    command,
    ok,
    exitCode,
    durationMs,
    stdout,
    stderr,
  ];
}

class PluginInstallResultView extends Equatable {
  final bool ok;
  final InstalledPluginView plugin;
  final String installedDir;
  final String mode;
  final bool updated;
  final bool unchanged;
  final bool rolledBack;
  final int? reloadedCount;
  final List<PluginPrerequisiteStatusView> prerequisites;
  final List<PluginStepLogView> logs;
  final String? installLogPath;
  final IntegrationTestResultView? selfCheck;
  final String? error;

  const PluginInstallResultView({
    required this.ok,
    required this.plugin,
    this.installedDir = '',
    this.mode = 'managed',
    this.updated = false,
    this.unchanged = false,
    this.rolledBack = false,
    this.reloadedCount,
    this.prerequisites = const [],
    this.logs = const [],
    this.installLogPath,
    this.selfCheck,
    this.error,
  });

  factory PluginInstallResultView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    final rawPlugin = json['plugin'] is Map<String, dynamic>
        ? json['plugin'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final rawPrereqs = json['prerequisites'] as List<dynamic>? ?? const [];
    final rawLogs = json['logs'] as List<dynamic>? ?? const [];
    final rawSelfCheck = json['selfCheck'] is Map<String, dynamic>
        ? IntegrationTestResultView.fromJson(
            json['selfCheck'] as Map<String, dynamic>,
          )
        : null;
    return PluginInstallResultView(
      ok: json['ok'] == true,
      plugin: InstalledPluginView.fromJson(rawPlugin),
      installedDir: (json['installedDir'] as String? ?? '').trim(),
      mode: optStr(json['mode']) ?? 'managed',
      updated: json['updated'] == true,
      unchanged: json['unchanged'] == true,
      rolledBack: json['rolledBack'] == true,
      reloadedCount: (json['reloadedCount'] as num?)?.toInt(),
      prerequisites: rawPrereqs
          .whereType<Map<String, dynamic>>()
          .map(PluginPrerequisiteStatusView.fromJson)
          .toList(),
      logs: rawLogs
          .whereType<Map<String, dynamic>>()
          .map(PluginStepLogView.fromJson)
          .toList(),
      installLogPath: optStr(json['installLogPath']),
      selfCheck: rawSelfCheck,
      error: optStr(json['error']),
    );
  }

  @override
  List<Object?> get props => [
    ok,
    plugin,
    installedDir,
    mode,
    updated,
    unchanged,
    rolledBack,
    reloadedCount,
    prerequisites,
    logs,
    installLogPath,
    selfCheck,
    error,
  ];
}

class PluginLogsView extends Equatable {
  final bool ok;
  final String id;
  final String? logPath;
  final String content;
  final bool truncated;
  final String? error;

  const PluginLogsView({
    required this.ok,
    required this.id,
    this.logPath,
    this.content = '',
    this.truncated = false,
    this.error,
  });

  factory PluginLogsView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    return PluginLogsView(
      ok: json['ok'] == true,
      id: (json['id'] as String? ?? '').trim(),
      logPath: optStr(json['logPath']),
      content: json['content'] as String? ?? '',
      truncated: json['truncated'] == true,
      error: optStr(json['error']),
    );
  }

  @override
  List<Object?> get props => [ok, id, logPath, content, truncated, error];
}

class IntegrationAuthBeginView extends Equatable {
  final bool ok;
  final String integrationId;
  final String? sessionId;
  final String mode;
  final String? verificationUrl;
  final String? verificationUrlComplete;
  final String? userCode;
  final double? intervalSec;
  final String? authorizationUrl;
  final String? redirectUri;
  final String? loginCommand;
  final int? expiresAt;
  final String? message;

  const IntegrationAuthBeginView({
    required this.ok,
    required this.integrationId,
    this.sessionId,
    this.mode = 'external_cli',
    this.verificationUrl,
    this.verificationUrlComplete,
    this.userCode,
    this.intervalSec,
    this.authorizationUrl,
    this.redirectUri,
    this.loginCommand,
    this.expiresAt,
    this.message,
  });

  factory IntegrationAuthBeginView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    return IntegrationAuthBeginView(
      ok: json['ok'] == true,
      integrationId: (json['integrationId'] as String? ?? '').trim(),
      sessionId: optStr(json['sessionId']),
      mode: optStr(json['mode']) ?? 'external_cli',
      verificationUrl: optStr(json['verificationUrl']),
      verificationUrlComplete: optStr(json['verificationUrlComplete']),
      userCode: optStr(json['userCode']),
      intervalSec: (json['intervalSec'] as num?)?.toDouble(),
      authorizationUrl: optStr(json['authorizationUrl']),
      redirectUri: optStr(json['redirectUri']),
      loginCommand: optStr(json['loginCommand']),
      expiresAt: (json['expiresAt'] as num?)?.toInt(),
      message: optStr(json['message']),
    );
  }

  @override
  List<Object?> get props => [
    ok,
    integrationId,
    sessionId,
    mode,
    verificationUrl,
    verificationUrlComplete,
    userCode,
    intervalSec,
    authorizationUrl,
    redirectUri,
    loginCommand,
    expiresAt,
    message,
  ];
}

class IntegrationAuthPollView extends Equatable {
  final bool ok;
  final String integrationId;
  final String sessionId;
  final String status; // pending | completed | expired | denied | error
  final double? intervalSec;
  final String? message;
  final VaultCredentialSummaryView? vault;

  const IntegrationAuthPollView({
    required this.ok,
    required this.integrationId,
    required this.sessionId,
    required this.status,
    this.intervalSec,
    this.message,
    this.vault,
  });

  factory IntegrationAuthPollView.fromJson(Map<String, dynamic> json) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    final rawVault = json['vault'] is Map<String, dynamic>
        ? VaultCredentialSummaryView.fromJson(
            json['vault'] as Map<String, dynamic>,
          )
        : null;
    return IntegrationAuthPollView(
      ok: json['ok'] == true,
      integrationId: (json['integrationId'] as String? ?? '').trim(),
      sessionId: (json['sessionId'] as String? ?? '').trim(),
      status: optStr(json['status']) ?? 'error',
      intervalSec: (json['intervalSec'] as num?)?.toDouble(),
      message: optStr(json['message']),
      vault: rawVault,
    );
  }

  @override
  List<Object?> get props => [
    ok,
    integrationId,
    sessionId,
    status,
    intervalSec,
    message,
    vault,
  ];
}

class IntegrationRuntimeStatusView extends Equatable {
  final String state;
  final String? detail;
  final int? lastCheckedAt;
  final String? lastError;
  final PluginRemediationView? remediation;
  final int? toolCount;
  final List<McpToolSummaryView> tools;
  final String? webhookUrl;
  final bool circuitOpen;
  final VaultCredentialSummaryView? vault;
  final PluginRuntimeMetaView? pluginMeta;

  const IntegrationRuntimeStatusView({
    this.state = 'idle',
    this.detail,
    this.lastCheckedAt,
    this.lastError,
    this.remediation,
    this.toolCount,
    this.tools = const [],
    this.webhookUrl,
    this.circuitOpen = false,
    this.vault,
    this.pluginMeta,
  });

  factory IntegrationRuntimeStatusView.fromJson(Map<String, dynamic> json) {
    final rawTools =
        (json['discoveredTools'] ?? json['tools']) as List<dynamic>? ??
        const [];
    final tools = rawTools
        .whereType<Map<String, dynamic>>()
        .map(McpToolSummaryView.fromJson)
        .toList();
    final rawDetail = (json['detail'] as String?)?.trim();
    final rawErr = (json['lastError'] as String?)?.trim();
    final rawRem = json['remediation'] is Map<String, dynamic>
        ? PluginRemediationView.fromJson(
            json['remediation'] as Map<String, dynamic>,
          )
        : null;
    final rawUrl = ((json['callbackUrl'] ?? json['webhookUrl']) as String?)
        ?.trim();
    final rawVault = json['vault'] is Map<String, dynamic>
        ? VaultCredentialSummaryView.fromJson(
            json['vault'] as Map<String, dynamic>,
          )
        : null;
    final rawPluginMeta = json['pluginMeta'] is Map<String, dynamic>
        ? PluginRuntimeMetaView.fromJson(
            json['pluginMeta'] as Map<String, dynamic>,
          )
        : null;
    return IntegrationRuntimeStatusView(
      state: (json['state'] as String? ?? 'idle').trim(),
      detail: rawDetail == null || rawDetail.isEmpty ? null : rawDetail,
      lastCheckedAt: (json['lastCheckedAt'] as num?)?.toInt(),
      lastError: rawErr == null || rawErr.isEmpty ? null : rawErr,
      remediation: rawRem,
      toolCount:
          (json['toolCount'] as num?)?.toInt() ??
          (tools.isNotEmpty ? tools.length : null),
      tools: tools,
      webhookUrl: rawUrl == null || rawUrl.isEmpty ? null : rawUrl,
      circuitOpen: json['circuitOpen'] == true,
      vault: rawVault,
      pluginMeta: rawPluginMeta,
    );
  }

  @override
  List<Object?> get props => [
    state,
    detail,
    lastCheckedAt,
    lastError,
    remediation,
    toolCount,
    tools,
    webhookUrl,
    circuitOpen,
    vault,
    pluginMeta,
  ];
}

class IntegrationView extends Equatable {
  final String id;
  final String kind; // 'mcp' | 'plugin'
  final String name;
  final bool enabled;
  final Map<String, dynamic> settings;
  final Map<String, IntegrationSecretStatusView> secretStatus;
  final IntegrationRuntimeStatusView status;

  const IntegrationView({
    required this.id,
    required this.kind,
    required this.name,
    this.enabled = true,
    this.settings = const {},
    this.secretStatus = const {},
    this.status = const IntegrationRuntimeStatusView(),
  });

  bool get isMcp => kind == 'mcp';
  bool get isPlugin => kind == 'plugin';
  String? get pluginSourceName {
    final raw = status.pluginMeta?.sourceName.trim();
    return (raw == null || raw.isEmpty) ? null : raw;
  }

  PluginDisplayMetaView? get effectiveDisplay {
    final base = status.pluginMeta?.display;
    final rawOverride = settings['display'];
    final override = rawOverride is Map<String, dynamic>
        ? PluginDisplayMetaView.fromJson(rawOverride)
        : null;
    if (base == null && override == null) return null;
    return PluginDisplayMetaView(
      label: override?.label ?? base?.label,
      avatar: override?.avatar ?? base?.avatar,
      accentColor: override?.accentColor ?? base?.accentColor,
    );
  }

  String get accessMode =>
      (settings['accessMode'] as String?)?.trim() == 'read_write'
      ? 'read_write'
      : 'read_only';
  String get transport =>
      (settings['transport'] as String?)?.trim() == 'http' ? 'http' : 'stdio';

  factory IntegrationView.fromJson(Map<String, dynamic> json) {
    final rawSettings = json['settings'] is Map<String, dynamic>
        ? Map<String, dynamic>.from(json['settings'] as Map<String, dynamic>)
        : <String, dynamic>{};
    final rawSecrets = json['secretStatus'] is Map<String, dynamic>
        ? json['secretStatus'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final secretStatus = <String, IntegrationSecretStatusView>{};
    for (final entry in rawSecrets.entries) {
      if (entry.value is Map<String, dynamic>) {
        secretStatus[entry.key] = IntegrationSecretStatusView.fromJson(
          entry.value as Map<String, dynamic>,
        );
      }
    }
    final rawStatus = json['status'] is Map<String, dynamic>
        ? IntegrationRuntimeStatusView.fromJson(
            json['status'] as Map<String, dynamic>,
          )
        : const IntegrationRuntimeStatusView();
    return IntegrationView(
      id: (json['id'] as String? ?? '').trim(),
      kind: (json['kind'] as String? ?? 'mcp').trim(),
      name: (json['name'] as String? ?? '').trim(),
      enabled: json['enabled'] as bool? ?? true,
      settings: rawSettings,
      secretStatus: secretStatus,
      status: rawStatus,
    );
  }

  Map<String, dynamic> toSaveJson() => {
    'id': id,
    'kind': kind,
    'name': name,
    'enabled': enabled,
    'settings': settings,
  };

  IntegrationView copyWith({
    String? id,
    String? kind,
    String? name,
    bool? enabled,
    Map<String, dynamic>? settings,
    Map<String, IntegrationSecretStatusView>? secretStatus,
    IntegrationRuntimeStatusView? status,
  }) {
    return IntegrationView(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      name: name ?? this.name,
      enabled: enabled ?? this.enabled,
      settings: settings ?? this.settings,
      secretStatus: secretStatus ?? this.secretStatus,
      status: status ?? this.status,
    );
  }

  @override
  List<Object?> get props => [
    id,
    kind,
    name,
    enabled,
    settings,
    secretStatus,
    status,
  ];
}

class IntegrationDriverView extends Equatable {
  final String kind;
  final String displayName;
  final String description;
  final List<String> modes;
  final bool supportsToolCall;
  final bool supportsWebhook;
  final List<String> secretFields;

  const IntegrationDriverView({
    required this.kind,
    required this.displayName,
    this.description = '',
    this.modes = const [],
    this.supportsToolCall = false,
    this.supportsWebhook = false,
    this.secretFields = const [],
  });

  factory IntegrationDriverView.fromJson(Map<String, dynamic> json) {
    final modes = (json['modes'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();
    final secretFields = (json['secretFields'] as List<dynamic>? ?? const [])
        .map((e) => e.toString())
        .toList();
    return IntegrationDriverView(
      kind: (json['kind'] as String? ?? '').trim(),
      displayName: (json['displayName'] as String? ?? '').trim(),
      description: (json['description'] as String? ?? '').trim(),
      modes: modes,
      supportsToolCall: json['supportsToolCall'] as bool? ?? false,
      supportsWebhook: json['supportsWebhook'] as bool? ?? false,
      secretFields: secretFields,
    );
  }

  @override
  List<Object?> get props => [
    kind,
    displayName,
    description,
    modes,
    supportsToolCall,
    supportsWebhook,
    secretFields,
  ];
}

class McpJsonImportEntryView extends Equatable {
  final String sourceKey;
  final String id;
  final String name;
  final String? transport; // 'stdio' | 'http' | null
  final String? normalizedFrom; // 'sse' | null
  final String endpoint;
  final List<String> envKeys;
  final List<String> headerKeys;
  final bool conflict;
  final String? existingKind;
  final String action; // 'create' | 'overwrite' | 'skip' | 'error'
  final String
  status; // 'preview' | 'imported' | 'overwritten' | 'skipped' | 'error'
  final List<String> notices;
  final String? error;

  const McpJsonImportEntryView({
    required this.sourceKey,
    required this.id,
    required this.name,
    this.transport,
    this.normalizedFrom,
    this.endpoint = '',
    this.envKeys = const [],
    this.headerKeys = const [],
    this.conflict = false,
    this.existingKind,
    required this.action,
    required this.status,
    this.notices = const [],
    this.error,
  });

  bool get isValid => action != 'error';
  bool get isFromSse => normalizedFrom == 'sse';

  factory McpJsonImportEntryView.fromJson(Map<String, dynamic> json) {
    return McpJsonImportEntryView(
      sourceKey: (json['sourceKey'] as String? ?? '').trim(),
      id: (json['id'] as String? ?? '').trim(),
      name: (json['name'] as String? ?? '').trim(),
      transport: (json['transport'] as String?)?.trim(),
      normalizedFrom: (json['normalizedFrom'] as String?)?.trim(),
      endpoint: (json['endpoint'] as String? ?? '').trim(),
      envKeys: (json['envKeys'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      headerKeys: (json['headerKeys'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      conflict: json['conflict'] as bool? ?? false,
      existingKind: (json['existingKind'] as String?)?.trim(),
      action: (json['action'] as String? ?? 'error').trim(),
      status: (json['status'] as String? ?? 'preview').trim(),
      notices: (json['notices'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      error: (json['error'] as String?)?.trim(),
    );
  }

  @override
  List<Object?> get props => [
    sourceKey,
    id,
    name,
    transport,
    normalizedFrom,
    endpoint,
    envKeys,
    headerKeys,
    conflict,
    existingKind,
    action,
    status,
    notices,
    error,
  ];
}

class McpJsonImportSummaryView extends Equatable {
  final int total;
  final int valid;
  final int invalid;
  final int conflicts;
  final int toCreate;
  final int toOverwrite;
  final int toSkip;
  final int imported;
  final int overwritten;
  final int skipped;
  final int failed;

  const McpJsonImportSummaryView({
    this.total = 0,
    this.valid = 0,
    this.invalid = 0,
    this.conflicts = 0,
    this.toCreate = 0,
    this.toOverwrite = 0,
    this.toSkip = 0,
    this.imported = 0,
    this.overwritten = 0,
    this.skipped = 0,
    this.failed = 0,
  });

  int get actionableCount => toCreate + toOverwrite;
  int get savedCount => imported + overwritten;

  factory McpJsonImportSummaryView.fromJson(Map<String, dynamic> json) {
    return McpJsonImportSummaryView(
      total: (json['total'] as num?)?.toInt() ?? 0,
      valid: (json['valid'] as num?)?.toInt() ?? 0,
      invalid: (json['invalid'] as num?)?.toInt() ?? 0,
      conflicts: (json['conflicts'] as num?)?.toInt() ?? 0,
      toCreate: (json['toCreate'] as num?)?.toInt() ?? 0,
      toOverwrite: (json['toOverwrite'] as num?)?.toInt() ?? 0,
      toSkip: (json['toSkip'] as num?)?.toInt() ?? 0,
      imported: (json['imported'] as num?)?.toInt() ?? 0,
      overwritten: (json['overwritten'] as num?)?.toInt() ?? 0,
      skipped: (json['skipped'] as num?)?.toInt() ?? 0,
      failed: (json['failed'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [
    total,
    valid,
    invalid,
    conflicts,
    toCreate,
    toOverwrite,
    toSkip,
    imported,
    overwritten,
    skipped,
    failed,
  ];
}

class McpJsonImportResultView extends Equatable {
  final bool ok;
  final bool dryRun;
  final String conflictMode;
  final bool valid;
  final McpJsonImportSummaryView summary;
  final List<McpJsonImportEntryView> entries;
  final List<IntegrationView>? integrations;

  const McpJsonImportResultView({
    required this.ok,
    required this.dryRun,
    required this.conflictMode,
    required this.valid,
    required this.summary,
    this.entries = const [],
    this.integrations,
  });

  factory McpJsonImportResultView.fromJson(Map<String, dynamic> json) {
    final rawEntries = json['entries'] as List<dynamic>? ?? const [];
    final rawIntegrations = json['integrations'] as List<dynamic>?;
    return McpJsonImportResultView(
      ok: json['ok'] as bool? ?? false,
      dryRun: json['dryRun'] as bool? ?? false,
      conflictMode: (json['conflictMode'] as String? ?? 'skip').trim(),
      valid: json['valid'] as bool? ?? false,
      summary: json['summary'] is Map<String, dynamic>
          ? McpJsonImportSummaryView.fromJson(
              json['summary'] as Map<String, dynamic>,
            )
          : const McpJsonImportSummaryView(),
      entries: rawEntries
          .whereType<Map<String, dynamic>>()
          .map(McpJsonImportEntryView.fromJson)
          .toList(),
      integrations: rawIntegrations
          ?.whereType<Map<String, dynamic>>()
          .map(IntegrationView.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
    ok,
    dryRun,
    conflictMode,
    valid,
    summary,
    entries,
    integrations,
  ];
}

class IntegrationTestResultView extends Equatable {
  final bool ok;
  final String summary;
  final List<McpToolSummaryView> tools;
  final String? webhookUrl;

  const IntegrationTestResultView({
    required this.ok,
    required this.summary,
    this.tools = const [],
    this.webhookUrl,
  });

  factory IntegrationTestResultView.fromJson(Map<String, dynamic> json) {
    final rawTools = json['tools'] as List<dynamic>? ?? const [];
    final rawUrl = (json['webhookUrl'] as String?)?.trim();
    return IntegrationTestResultView(
      ok: json['ok'] as bool? ?? false,
      summary: (json['summary'] as String? ?? '').trim(),
      tools: rawTools
          .whereType<Map<String, dynamic>>()
          .map(McpToolSummaryView.fromJson)
          .toList(),
      webhookUrl: rawUrl == null || rawUrl.isEmpty ? null : rawUrl,
    );
  }

  @override
  List<Object?> get props => [ok, summary, tools, webhookUrl];
}

/// Stable per-item key used by `GovernanceState.cancellingWatchKeys`.
String watchCancelKey({required String kind, required String id}) =>
    '${kind == 'wakeup' ? 'wakeup' : 'watch'}:$id';

class ExternalWatchView extends Equatable {
  final String id;
  final String ownerKind;
  final String ownerId;
  final String integrationId;
  final String mode; // 'mcp_poll' | 'webhook'
  final String label;
  final String triggerMode; // 'once' | 'recurring'
  final String status;
  final int intervalSec;
  final String? lastError;
  final int? lastPolledAt;
  final bool canCancel;

  const ExternalWatchView({
    required this.id,
    required this.ownerKind,
    required this.ownerId,
    required this.integrationId,
    required this.mode,
    required this.label,
    this.triggerMode = 'once',
    this.status = 'active',
    this.intervalSec = 60,
    this.lastError,
    this.lastPolledAt,
    this.canCancel = false,
  });

  String get cancelKey => watchCancelKey(kind: 'watch', id: id);

  factory ExternalWatchView.fromJson(Map<String, dynamic> json) {
    final rawErr = (json['lastError'] as String?)?.trim();
    return ExternalWatchView(
      id: (json['id'] as String? ?? '').trim(),
      ownerKind: (json['ownerKind'] as String? ?? '').trim(),
      ownerId: (json['ownerId'] as String? ?? '').trim(),
      integrationId: (json['integrationId'] as String? ?? '').trim(),
      mode: (json['mode'] as String? ?? 'mcp_poll').trim(),
      label: (json['label'] as String? ?? '').trim(),
      triggerMode: (json['triggerMode'] as String? ?? 'once').trim(),
      status: (json['status'] as String? ?? 'active').trim(),
      intervalSec: (json['intervalSec'] as num?)?.toInt() ?? 60,
      lastError: rawErr == null || rawErr.isEmpty ? null : rawErr,
      lastPolledAt: (json['lastPolledAt'] as num?)?.toInt(),
      canCancel: json['canCancel'] == true,
    );
  }

  @override
  List<Object?> get props => [
    id,
    ownerKind,
    ownerId,
    integrationId,
    mode,
    label,
    triggerMode,
    status,
    intervalSec,
    lastError,
    lastPolledAt,
    canCancel,
  ];
}

class ScheduledWakeupView extends Equatable {
  final String id;
  final String ownerKind;
  final String ownerId;
  final String wakeKey;
  final String about;
  final int wakeAt;
  final String status;
  final int autoChainCount;
  final bool canCancel;

  const ScheduledWakeupView({
    required this.id,
    required this.ownerKind,
    required this.ownerId,
    required this.wakeKey,
    required this.about,
    required this.wakeAt,
    this.status = 'pending',
    this.autoChainCount = 0,
    this.canCancel = false,
  });

  String get cancelKey => watchCancelKey(kind: 'wakeup', id: id);

  factory ScheduledWakeupView.fromJson(Map<String, dynamic> json) {
    return ScheduledWakeupView(
      id: (json['id'] as String? ?? '').trim(),
      ownerKind: (json['ownerKind'] as String? ?? '').trim(),
      ownerId: (json['ownerId'] as String? ?? '').trim(),
      wakeKey: (json['wakeKey'] as String? ?? '').trim(),
      about: (json['about'] as String? ?? '').trim(),
      wakeAt: (json['wakeAt'] as num?)?.toInt() ?? 0,
      status: (json['status'] as String? ?? 'pending').trim(),
      autoChainCount: (json['autoChainCount'] as num?)?.toInt() ?? 0,
      canCancel: json['canCancel'] == true,
    );
  }

  @override
  List<Object?> get props => [
    id,
    ownerKind,
    ownerId,
    wakeKey,
    about,
    wakeAt,
    status,
    autoChainCount,
    canCancel,
  ];
}

/// Slim plugin display entry returned by `governance/summary` for root
/// `SourceDisplayScope` without fetching full integrations or scanning plugins.
class GovernancePluginSourceDisplayView extends Equatable {
  final String source;
  final String label;
  final String? avatar;
  final String? accentColorHex;
  final bool? humanChannel;
  final String integrationId;

  const GovernancePluginSourceDisplayView({
    required this.source,
    required this.label,
    this.avatar,
    this.accentColorHex,
    this.humanChannel,
    required this.integrationId,
  });

  factory GovernancePluginSourceDisplayView.fromJson(
    Map<String, dynamic> json,
  ) {
    String? optStr(dynamic raw) {
      if (raw is! String) return null;
      final t = raw.trim();
      return t.isEmpty ? null : t;
    }

    final src = (json['source'] as String? ?? '').trim().toLowerCase();
    final id = (json['integrationId'] as String? ?? '').trim();
    return GovernancePluginSourceDisplayView(
      source: src,
      label: optStr(json['label']) ?? src,
      avatar: optStr(json['avatar']),
      accentColorHex: optStr(json['accentColorHex']),
      humanChannel: json['humanChannel'] is bool
          ? json['humanChannel'] as bool
          : null,
      integrationId: id,
    );
  }

  @override
  List<Object?> get props => [
    source,
    label,
    avatar,
    accentColorHex,
    humanChannel,
    integrationId,
  ];
}

/// Slim connect-time governance summary for sidebar badge counts, hooks
/// capability, and plugin display metadata.
class GovernanceSummaryView extends Equatable {
  final int cronCount;
  final int pendingWakeupCount;
  final int activeWatchCount;
  final bool hooksSupported;
  final List<GovernancePluginSourceDisplayView> pluginSources;

  const GovernanceSummaryView({
    this.cronCount = 0,
    this.pendingWakeupCount = 0,
    this.activeWatchCount = 0,
    this.hooksSupported = true,
    this.pluginSources = const [],
  });

  factory GovernanceSummaryView.fromJson(Map<String, dynamic> json) {
    final rawSources = json['pluginSources'] as List<dynamic>? ?? const [];
    return GovernanceSummaryView(
      cronCount: (json['cronCount'] as num?)?.toInt() ?? 0,
      pendingWakeupCount: (json['pendingWakeupCount'] as num?)?.toInt() ?? 0,
      activeWatchCount: (json['activeWatchCount'] as num?)?.toInt() ?? 0,
      hooksSupported: json['hooksSupported'] != false,
      pluginSources: rawSources
          .whereType<Map<String, dynamic>>()
          .map(GovernancePluginSourceDisplayView.fromJson)
          .where((s) => s.source.isNotEmpty)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
    cronCount,
    pendingWakeupCount,
    activeWatchCount,
    hooksSupported,
    pluginSources,
  ];
}
