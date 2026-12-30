import 'package:equatable/equatable.dart';

import 'fs_models.dart';

class ContextSectionView extends Equatable {
  final String id;
  final String label;
  final int tokens;
  final String text;

  const ContextSectionView({
    required this.id,
    required this.label,
    required this.tokens,
    required this.text,
  });

  factory ContextSectionView.fromJson(Map<String, dynamic> json) {
    return ContextSectionView(
      id: json['id'] as String? ?? '',
      label: json['label'] as String? ?? '',
      tokens: (json['tokens'] as num?)?.toInt() ?? 0,
      text: json['text'] as String? ?? '',
    );
  }

  @override
  List<Object?> get props => [id, label, tokens, text];
}

class ContextZoneView extends Equatable {
  final int totalTokens;
  final List<ContextSectionView> sections;

  const ContextZoneView({this.totalTokens = 0, this.sections = const []});

  factory ContextZoneView.fromJson(Map<String, dynamic> json) {
    final raw = json['sections'] as List<dynamic>? ?? const [];
    return ContextZoneView(
      totalTokens: (json['totalTokens'] as num?)?.toInt() ?? 0,
      sections: raw
          .whereType<Map<String, dynamic>>()
          .map(ContextSectionView.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [totalTokens, sections];
}

class ContextCacheStatsView extends Equatable {
  final int cacheReadTokens;
  final int cacheWriteTokens;
  final double hitRate;

  const ContextCacheStatsView({
    this.cacheReadTokens = 0,
    this.cacheWriteTokens = 0,
    this.hitRate = 0,
  });

  factory ContextCacheStatsView.fromJson(Map<String, dynamic> json) {
    return ContextCacheStatsView(
      cacheReadTokens: (json['cacheReadTokens'] as num?)?.toInt() ?? 0,
      cacheWriteTokens: (json['cacheWriteTokens'] as num?)?.toInt() ?? 0,
      hitRate: (json['hitRate'] as num?)?.toDouble() ?? 0,
    );
  }

  @override
  List<Object?> get props => [cacheReadTokens, cacheWriteTokens, hitRate];
}

class SessionContextView extends Equatable {
  final String target;
  final String? role;
  final String? provider;
  final String? modelId;
  final int contextWindow;
  final int estimatedTokens;
  final double utilizationRatio;
  final ContextZoneView stable;
  final ContextZoneView adaptive;
  final ContextCacheStatsView? cacheStats;

  const SessionContextView({
    required this.target,
    this.role,
    this.provider,
    this.modelId,
    this.contextWindow = 128000,
    this.estimatedTokens = 0,
    this.utilizationRatio = 0,
    this.stable = const ContextZoneView(),
    this.adaptive = const ContextZoneView(),
    this.cacheStats,
  });

  factory SessionContextView.fromJson(Map<String, dynamic> json) {
    final model = json['model'] is Map<String, dynamic>
        ? json['model'] as Map<String, dynamic>
        : null;
    final stableRaw = json['stable'];
    final adaptiveRaw = json['adaptive'];
    final cacheRaw = json['cacheStats'];
    return SessionContextView(
      target: json['target'] as String? ?? 'main',
      role: json['role'] as String?,
      provider: model?['provider'] as String?,
      modelId: model?['modelId'] as String?,
      contextWindow: (json['contextWindow'] as num?)?.toInt() ?? 128000,
      estimatedTokens: (json['estimatedTokens'] as num?)?.toInt() ?? 0,
      utilizationRatio: (json['utilizationRatio'] as num?)?.toDouble() ?? 0,
      stable: stableRaw is Map<String, dynamic>
          ? ContextZoneView.fromJson(stableRaw)
          : const ContextZoneView(),
      adaptive: adaptiveRaw is Map<String, dynamic>
          ? ContextZoneView.fromJson(adaptiveRaw)
          : const ContextZoneView(),
      cacheStats: cacheRaw is Map<String, dynamic>
          ? ContextCacheStatsView.fromJson(cacheRaw)
          : null,
    );
  }

  @override
  List<Object?> get props => [
    target,
    role,
    provider,
    modelId,
    contextWindow,
    estimatedTokens,
    utilizationRatio,
    stable,
    adaptive,
    cacheStats,
  ];
}

class DeliverableView extends Equatable {
  final int reportId;
  final String ticketId;
  final String? ticketTitle;
  final String assignmentId;
  final String? role;
  final String? projectId;
  final String? project;
  final int? planId;
  final String? planSlug;
  final String? planTitle;
  final String? sourceSessionKind;
  final String status;
  final String? kind;
  final bool curated;
  final String? artifactKey;
  final String? filePath;
  final String? title;
  final String? body;
  final bool? _hasBody;
  final List<String> links;
  final List<String> files;
  final List<GitDiffTarget> diffTargets;
  final String? pr;
  final int at;

  bool get hasBody => _hasBody ?? (body != null && body!.trim().isNotEmpty);
  bool get hasDiffTargets => diffTargets.isNotEmpty;

  const DeliverableView({
    required this.reportId,
    required this.ticketId,
    this.ticketTitle,
    required this.assignmentId,
    this.role,
    this.projectId,
    this.project,
    this.planId,
    this.planSlug,
    this.planTitle,
    this.sourceSessionKind,
    required this.status,
    this.kind,
    this.curated = false,
    this.artifactKey,
    this.filePath,
    this.title,
    this.body,
    bool? hasBody,
    this.links = const [],
    this.files = const [],
    this.diffTargets = const [],
    this.pr,
    required this.at,
    // ignore: prefer_initializing_formals
  }) : _hasBody = hasBody;

  factory DeliverableView.fromJson(Map<String, dynamic> json) {
    final rawLinks = json['links'] as List<dynamic>? ?? const [];
    final rawFiles = json['files'] as List<dynamic>? ?? const [];
    final rawDiffTargets = json['diffTargets'] as List<dynamic>? ?? const [];
    final rawSource = json['sourceSession'];
    final sourceSessionKind = rawSource is Map<String, dynamic>
        ? rawSource['kind'] as String?
        : rawSource is Map
        ? rawSource['kind']?.toString()
        : null;
    final rawPlanSlug =
        json['planSlug'] as String? ??
        (rawSource is Map ? rawSource['planSlug']?.toString() : null);
    final rawPlanId =
        json['planId'] as num? ??
        (rawSource is Map ? rawSource['planId'] as num? : null);
    final body = json['body'] as String?;
    final hasBody = json['hasBody'] is bool
        ? json['hasBody'] as bool
        : (body != null && body.trim().isNotEmpty);
    return DeliverableView(
      reportId: (json['reportId'] as num?)?.toInt() ?? 0,
      ticketId: json['ticketId'] as String? ?? '',
      ticketTitle: json['ticketTitle'] as String?,
      assignmentId: json['assignmentId'] as String? ?? '',
      role: json['role'] as String?,
      projectId: json['projectId'] as String?,
      project: json['project'] as String?,
      planId: rawPlanId?.toInt(),
      planSlug: rawPlanSlug,
      planTitle: json['planTitle'] as String?,
      sourceSessionKind: sourceSessionKind,
      status: json['status'] as String? ?? 'ready',
      kind: json['kind'] as String?,
      curated: json['curated'] == true,
      artifactKey: json['artifactKey'] as String?,
      filePath: json['filePath'] as String?,
      title: json['title'] as String?,
      body: body,
      hasBody: hasBody,
      links: rawLinks
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList(),
      files: rawFiles
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList(),
      diffTargets: rawDiffTargets
          .whereType<Map<String, dynamic>>()
          .map(GitDiffTarget.fromJson)
          .where((t) => t.repoPath.isNotEmpty)
          .toList(),
      pr: json['pr'] as String?,
      at: (json['at'] as num?)?.toInt() ?? 0,
    );
  }

  DeliverableView copyWithBody(String? body, {bool? hasBody}) {
    return DeliverableView(
      reportId: reportId,
      ticketId: ticketId,
      ticketTitle: ticketTitle,
      assignmentId: assignmentId,
      role: role,
      projectId: projectId,
      project: project,
      planId: planId,
      planSlug: planSlug,
      planTitle: planTitle,
      sourceSessionKind: sourceSessionKind,
      status: status,
      kind: kind,
      curated: curated,
      artifactKey: artifactKey,
      filePath: filePath,
      title: title,
      body: body,
      hasBody: hasBody ?? (body != null && body.trim().isNotEmpty),
      links: links,
      files: files,
      diffTargets: diffTargets,
      pr: pr,
      at: at,
    );
  }

  bool get isPlanScopedTicketId => ticketId.trim().startsWith('plan:');

  String? get resolvedPlanSlug {
    final s = planSlug?.trim();
    if (s != null && s.isNotEmpty) return s;
    if (isPlanScopedTicketId) {
      final tail = ticketId.trim().substring('plan:'.length).trim();
      return tail.isEmpty ? null : tail;
    }
    return null;
  }

  bool get hasSourceTicket {
    if (sourceSessionKind == 'plan') return false;
    final trimmed = ticketId.trim();
    return trimmed.isNotEmpty && !isPlanScopedTicketId;
  }

  bool get hasSourcePlan =>
      planId != null ||
      (resolvedPlanSlug != null && resolvedPlanSlug!.isNotEmpty);

  bool get canJumpToSource => hasSourceTicket || hasSourcePlan;

  List<String> get allFilePaths {
    final out = <String>[];
    final fp = filePath?.trim();
    if (fp != null && fp.isNotEmpty) {
      out.add(fp);
    }
    for (final f in files) {
      final trimmed = f.trim();
      if (trimmed.isNotEmpty && !out.contains(trimmed)) {
        out.add(trimmed);
      }
    }
    return out;
  }

  @override
  List<Object?> get props => [
    reportId,
    ticketId,
    ticketTitle,
    assignmentId,
    role,
    projectId,
    project,
    planId,
    planSlug,
    planTitle,
    sourceSessionKind,
    status,
    kind,
    curated,
    artifactKey,
    filePath,
    title,
    body,
    hasBody,
    links,
    files,
    pr,
    at,
  ];
}

class RunTimingBreakdown extends Equatable {
  final int generationMs;
  final int readSearchMs;
  final int commandMs;
  final int toolMs;
  final int totalMs;

  const RunTimingBreakdown({
    this.generationMs = 0,
    this.readSearchMs = 0,
    this.commandMs = 0,
    this.toolMs = 0,
    this.totalMs = 0,
  });

  factory RunTimingBreakdown.fromJson(Map<String, dynamic> json) {
    return RunTimingBreakdown(
      generationMs: (json['generationMs'] as num?)?.toInt() ?? 0,
      readSearchMs: (json['readSearchMs'] as num?)?.toInt() ?? 0,
      commandMs: (json['commandMs'] as num?)?.toInt() ?? 0,
      toolMs: (json['toolMs'] as num?)?.toInt() ?? 0,
      totalMs: (json['totalMs'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [
    generationMs,
    readSearchMs,
    commandMs,
    toolMs,
    totalMs,
  ];
}

class RunEffectEntry extends Equatable {
  final String kind;
  final String target;
  final bool failed;
  final int count;

  const RunEffectEntry({
    required this.kind,
    required this.target,
    this.failed = false,
    this.count = 1,
  });

  factory RunEffectEntry.fromJson(Map<String, dynamic> json) {
    return RunEffectEntry(
      kind: json['kind'] as String? ?? 'tool',
      target: json['target'] as String? ?? '',
      failed: json['failed'] as bool? ?? false,
      count: (json['count'] as num?)?.toInt() ?? 1,
    );
  }

  @override
  List<Object?> get props => [kind, target, failed, count];
}

class RunStepEntry extends Equatable {
  final int index;
  final String kind;
  final String label;
  final int? durationMs;
  final bool failed;

  const RunStepEntry({
    required this.index,
    required this.kind,
    required this.label,
    this.durationMs,
    this.failed = false,
  });

  factory RunStepEntry.fromJson(Map<String, dynamic> json) {
    return RunStepEntry(
      index: (json['index'] as num?)?.toInt() ?? 0,
      kind: json['kind'] as String? ?? 'tool',
      label: json['label'] as String? ?? '',
      durationMs: (json['durationMs'] as num?)?.toInt(),
      failed: json['failed'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [index, kind, label, durationMs, failed];
}

class RunAnalysisView extends Equatable {
  final RunTimingBreakdown timingBreakdown;
  final List<RunEffectEntry> effects;
  final List<RunStepEntry> steps;
  final int stepCount;

  const RunAnalysisView({
    required this.timingBreakdown,
    this.effects = const [],
    this.steps = const [],
    this.stepCount = 0,
  });

  factory RunAnalysisView.fromJson(Map<String, dynamic> json) {
    final timingRaw = json['timingBreakdown'];
    final effectsRaw = json['effects'] as List<dynamic>? ?? const [];
    final stepsRaw = json['steps'] as List<dynamic>? ?? const [];
    return RunAnalysisView(
      timingBreakdown: timingRaw is Map<String, dynamic>
          ? RunTimingBreakdown.fromJson(timingRaw)
          : const RunTimingBreakdown(),
      effects: effectsRaw
          .whereType<Map<String, dynamic>>()
          .map(RunEffectEntry.fromJson)
          .toList(),
      steps: stepsRaw
          .whereType<Map<String, dynamic>>()
          .map(RunStepEntry.fromJson)
          .toList(),
      stepCount: (json['stepCount'] as num?)?.toInt() ?? stepsRaw.length,
    );
  }

  @override
  List<Object?> get props => [timingBreakdown, effects, steps, stepCount];
}

class RunStreamLine extends Equatable {
  final int seq;
  final int? at;
  final String kind;
  final String summary;
  final String? detail;
  final String raw;

  const RunStreamLine({
    required this.seq,
    this.at,
    required this.kind,
    required this.summary,
    this.detail,
    required this.raw,
  });

  factory RunStreamLine.fromJson(Map<String, dynamic> json) {
    return RunStreamLine(
      seq: (json['seq'] as num?)?.toInt() ?? 0,
      at: (json['at'] as num?)?.toInt(),
      kind: json['kind'] as String? ?? 'raw',
      summary: json['summary'] as String? ?? '',
      detail: json['detail'] as String?,
      raw: json['raw'] as String? ?? '',
    );
  }

  @override
  List<Object?> get props => [seq, at, kind, summary, detail, raw];
}

class RunStreamChunk extends Equatable {
  final String assignmentId;
  final bool running;
  final bool restricted;
  final String? restrictionReason;
  final List<RunStreamLine> events;
  final String stderr;
  final int nextOffset;
  final int nextStderrOffset;
  final int totalBytes;
  final int totalStderrBytes;
  final bool hasMore;

  const RunStreamChunk({
    required this.assignmentId,
    this.running = false,
    this.restricted = false,
    this.restrictionReason,
    this.events = const [],
    this.stderr = '',
    this.nextOffset = 0,
    this.nextStderrOffset = 0,
    this.totalBytes = 0,
    this.totalStderrBytes = 0,
    this.hasMore = false,
  });

  factory RunStreamChunk.fromJson(Map<String, dynamic> json) {
    final eventsRaw = json['events'] as List<dynamic>? ?? const [];
    return RunStreamChunk(
      assignmentId: json['assignmentId'] as String? ?? '',
      running: json['running'] as bool? ?? false,
      restricted: json['restricted'] as bool? ?? false,
      restrictionReason: json['restrictionReason'] as String?,
      events: eventsRaw
          .whereType<Map<String, dynamic>>()
          .map(RunStreamLine.fromJson)
          .toList(),
      stderr: json['stderr'] as String? ?? '',
      nextOffset: (json['nextOffset'] as num?)?.toInt() ?? 0,
      nextStderrOffset: (json['nextStderrOffset'] as num?)?.toInt() ?? 0,
      totalBytes: (json['totalBytes'] as num?)?.toInt() ?? 0,
      totalStderrBytes: (json['totalStderrBytes'] as num?)?.toInt() ?? 0,
      hasMore: json['hasMore'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    assignmentId,
    running,
    restricted,
    restrictionReason,
    events,
    stderr,
    nextOffset,
    nextStderrOffset,
    totalBytes,
    totalStderrBytes,
    hasMore,
  ];
}

class TraceEntryView extends Equatable {
  final int seq;
  final int at;
  final String kind;
  final String? triggerId;
  final String? ticketId;
  final String? assignmentId;
  final String? ref;
  final Map<String, dynamic> data;
  final List<String> files;
  final RunAnalysisView? analysis;
  final bool running;

  const TraceEntryView({
    required this.seq,
    required this.at,
    required this.kind,
    this.triggerId,
    this.ticketId,
    this.assignmentId,
    this.ref,
    this.data = const {},
    this.files = const [],
    this.analysis,
    this.running = false,
  });

  factory TraceEntryView.fromJson(Map<String, dynamic> json) {
    final filesRaw = json['files'] as List<dynamic>? ?? const [];
    final analysisRaw = json['analysis'];
    return TraceEntryView(
      seq: (json['seq'] as num?)?.toInt() ?? 0,
      at: (json['at'] as num?)?.toInt() ?? 0,
      kind: json['kind'] as String? ?? 'unknown',
      triggerId: json['triggerId'] as String?,
      ticketId: json['ticketId'] as String?,
      assignmentId: json['assignmentId'] as String?,
      ref: json['ref'] as String?,
      data: json['data'] is Map<String, dynamic>
          ? json['data'] as Map<String, dynamic>
          : const {},
      files: filesRaw.whereType<String>().toList(),
      analysis: analysisRaw is Map<String, dynamic>
          ? RunAnalysisView.fromJson(analysisRaw)
          : null,
      running: json['running'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    seq,
    at,
    kind,
    triggerId,
    ticketId,
    assignmentId,
    ref,
    data,
    files,
    analysis,
    running,
  ];
}

class WhyExplanation extends Equatable {
  final String ref;
  final String outcome;
  final String? triggerId;
  final String? reason;
  final String? detail;
  final String? note;
  final String? ticketId;

  const WhyExplanation({
    required this.ref,
    required this.outcome,
    this.triggerId,
    this.reason,
    this.detail,
    this.note,
    this.ticketId,
  });

  factory WhyExplanation.fromJson(Map<String, dynamic> json) {
    return WhyExplanation(
      ref: json['ref'] as String? ?? '',
      outcome: json['outcome'] as String? ?? 'unknown',
      triggerId: json['triggerId'] as String?,
      reason: json['reason'] as String?,
      detail: json['detail'] as String?,
      note: json['note'] as String?,
      ticketId: json['ticketId'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    ref,
    outcome,
    triggerId,
    reason,
    detail,
    note,
    ticketId,
  ];
}

class DecisionLogEntryView extends Equatable {
  final int id;
  final String kind;
  final String topic;
  final String quote;
  final String by;
  final String? scope;
  final String? ticketId;
  final int at;

  const DecisionLogEntryView({
    required this.id,
    required this.kind,
    required this.topic,
    required this.quote,
    required this.by,
    this.scope,
    this.ticketId,
    required this.at,
  });

  factory DecisionLogEntryView.fromJson(Map<String, dynamic> json) {
    return DecisionLogEntryView(
      id: (json['id'] as num?)?.toInt() ?? 0,
      kind: json['kind'] as String? ?? 'decided',
      topic: json['topic'] as String? ?? '',
      quote: json['quote'] as String? ?? '',
      by: json['by'] as String? ?? '',
      scope: json['scope'] as String?,
      ticketId: json['ticketId'] as String?,
      at: (json['at'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [id, kind, topic, quote, by, scope, ticketId, at];
}

class MemoryPromotionProposal extends Equatable {
  final String targetScopeKind;
  final String targetScopeId;
  final String key;
  final String abstractText;
  final String? content;
  final String? reason;
  final String proposedBy;
  final int proposedAt;

  const MemoryPromotionProposal({
    required this.targetScopeKind,
    this.targetScopeId = '',
    required this.key,
    required this.abstractText,
    this.content,
    this.reason,
    this.proposedBy = 'agent',
    this.proposedAt = 0,
  });

  String get targetScopeTag =>
      targetScopeKind == 'global' || targetScopeId.isEmpty
      ? targetScopeKind
      : '$targetScopeKind:$targetScopeId';

  factory MemoryPromotionProposal.fromJson(Map<String, dynamic> json) {
    final content = (json['content'] as String?)?.trim();
    final reason = (json['reason'] as String?)?.trim();
    return MemoryPromotionProposal(
      targetScopeKind: json['targetScopeKind'] as String? ?? 'global',
      targetScopeId: json['targetScopeId'] as String? ?? '',
      key: json['key'] as String? ?? '',
      abstractText: json['abstract'] as String? ?? '',
      content: content != null && content.isNotEmpty ? content : null,
      reason: reason != null && reason.isNotEmpty ? reason : null,
      proposedBy: json['proposedBy'] as String? ?? 'agent',
      proposedAt: (json['proposedAt'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [
    targetScopeKind,
    targetScopeId,
    key,
    abstractText,
    content,
    reason,
    proposedBy,
    proposedAt,
  ];
}

class MemoryStandardKeyInfo extends Equatable {
  final String key;
  final String domain;
  final String label;
  final String description;

  const MemoryStandardKeyInfo({
    required this.key,
    required this.domain,
    required this.label,
    required this.description,
  });

  factory MemoryStandardKeyInfo.fromJson(Map<String, dynamic> json) {
    return MemoryStandardKeyInfo(
      key: json['key'] as String? ?? '',
      domain: json['domain'] as String? ?? '',
      label: json['label'] as String? ?? '',
      description: json['description'] as String? ?? '',
    );
  }

  @override
  List<Object?> get props => [key, domain, label, description];
}

class MemoryEntryView extends Equatable {
  final int id;
  final String horizon; // 'short' | 'long'
  final String scopeKind; // 'global' | 'project' | 'role' | 'plan' | 'worker'
  final String scopeId;
  final String trust; // 'confirmed' | 'note'
  final String key;
  final String abstractText;
  final String? content;
  final bool hasContent;
  final String
  status; // 'active' | 'superseded' | 'archived' | 'promoted' | 'deleted'
  final String sourceKind;
  final String? sourceRef;
  final int? promotedToId;
  final MemoryPromotionProposal? promotionProposal;
  final String createdBy;
  final int createdAt;
  final int updatedAt;
  final int? expiresAt;

  const MemoryEntryView({
    required this.id,
    required this.horizon,
    required this.scopeKind,
    this.scopeId = '',
    required this.trust,
    required this.key,
    required this.abstractText,
    this.content,
    bool? hasContent,
    this.status = 'active',
    this.sourceKind = 'human',
    this.sourceRef,
    this.promotedToId,
    this.promotionProposal,
    this.createdBy = 'human',
    this.createdAt = 0,
    this.updatedAt = 0,
    this.expiresAt,
  }) : hasContent = hasContent ?? (content != null && content != '');

  String get scopeTag => scopeKind == 'global' || scopeId.isEmpty
      ? scopeKind
      : '$scopeKind:$scopeId';
  bool get isConfirmed => trust == 'confirmed';
  bool get isShort => horizon == 'short';
  bool get hasPendingPromotion =>
      promotionProposal != null && status != 'promoted' && status != 'deleted';

  factory MemoryEntryView.fromJson(Map<String, dynamic> json) {
    final content = (json['content'] as String?)?.trim();
    final normalizedContent = content != null && content.isNotEmpty
        ? content
        : null;
    final rawHasContent = json['hasContent'];
    final hasContent = rawHasContent is bool
        ? rawHasContent
        : normalizedContent != null;
    final rawProposal = json['promotionProposal'];
    return MemoryEntryView(
      id: (json['id'] as num?)?.toInt() ?? 0,
      horizon: json['horizon'] as String? ?? 'long',
      scopeKind: json['scopeKind'] as String? ?? 'global',
      scopeId: json['scopeId'] as String? ?? '',
      trust: json['trust'] as String? ?? 'confirmed',
      key: json['key'] as String? ?? '',
      abstractText: json['abstract'] as String? ?? '',
      content: normalizedContent,
      hasContent: hasContent,
      status: json['status'] as String? ?? 'active',
      sourceKind: json['sourceKind'] as String? ?? 'human',
      sourceRef: json['sourceRef'] as String?,
      promotedToId: (json['promotedToId'] as num?)?.toInt(),
      promotionProposal: rawProposal is Map<String, dynamic>
          ? MemoryPromotionProposal.fromJson(rawProposal)
          : null,
      createdBy: json['createdBy'] as String? ?? 'human',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      expiresAt: (json['expiresAt'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [
    id,
    horizon,
    scopeKind,
    scopeId,
    trust,
    key,
    abstractText,
    content,
    hasContent,
    status,
    sourceKind,
    sourceRef,
    promotedToId,
    promotionProposal,
    createdBy,
    createdAt,
    updatedAt,
    expiresAt,
  ];
}

class MemoriesResponse {
  final List<MemoryEntryView> memories;
  final List<MemoryStandardKeyInfo> standardKeys;

  const MemoriesResponse({
    this.memories = const [],
    this.standardKeys = const [],
  });
}

class TicketUsageItem extends Equatable {
  final String ticketId;
  final String? title;
  final int runs;
  final int durationMs;
  final int inputTokens;
  final int outputTokens;
  final double costUsd;

  const TicketUsageItem({
    required this.ticketId,
    this.title,
    required this.runs,
    required this.durationMs,
    required this.inputTokens,
    required this.outputTokens,
    required this.costUsd,
  });

  factory TicketUsageItem.fromJson(Map<String, dynamic> json) {
    return TicketUsageItem(
      ticketId: json['ticketId'] as String? ?? '',
      title: json['title'] as String?,
      runs: (json['runs'] as num?)?.toInt() ?? 0,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      inputTokens: (json['inputTokens'] as num?)?.toInt() ?? 0,
      outputTokens: (json['outputTokens'] as num?)?.toInt() ?? 0,
      costUsd: (json['costUsd'] as num?)?.toDouble() ?? 0.0,
    );
  }

  @override
  List<Object?> get props => [
    ticketId,
    title,
    runs,
    durationMs,
    inputTokens,
    outputTokens,
    costUsd,
  ];
}

class UsageSummaryView extends Equatable {
  final int runs;
  final int durationMs;
  final int inputTokens;
  final int outputTokens;
  final double costUsd;
  final List<TicketUsageItem> tickets;

  const UsageSummaryView({
    this.runs = 0,
    this.durationMs = 0,
    this.inputTokens = 0,
    this.outputTokens = 0,
    this.costUsd = 0.0,
    this.tickets = const [],
  });

  factory UsageSummaryView.fromJson(Map<String, dynamic> json) {
    final rawTickets = json['tickets'] as List<dynamic>? ?? const [];
    return UsageSummaryView(
      runs: (json['runs'] as num?)?.toInt() ?? 0,
      durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      inputTokens: (json['inputTokens'] as num?)?.toInt() ?? 0,
      outputTokens: (json['outputTokens'] as num?)?.toInt() ?? 0,
      costUsd: (json['costUsd'] as num?)?.toDouble() ?? 0.0,
      tickets: rawTickets
          .whereType<Map<String, dynamic>>()
          .map(TicketUsageItem.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
    runs,
    durationMs,
    inputTokens,
    outputTokens,
    costUsd,
    tickets,
  ];
}

class DebugDoctorCheck extends Equatable {
  final String id;
  final String severity; // 'ok' | 'warn' | 'fail'
  final String summary;
  final String? hint;
  final Map<String, dynamic>? details;

  const DebugDoctorCheck({
    required this.id,
    required this.severity,
    required this.summary,
    this.hint,
    this.details,
  });

  factory DebugDoctorCheck.fromJson(Map<String, dynamic> json) {
    final rawHint = (json['hint'] as String?)?.trim();
    final rawDetails = json['details'];
    Map<String, dynamic>? details;
    if (rawDetails is Map && rawDetails.isNotEmpty) {
      details = Map<String, dynamic>.from(rawDetails);
    }
    return DebugDoctorCheck(
      id: json['id'] as String? ?? '',
      severity: json['severity'] as String? ?? 'ok',
      summary: json['summary'] as String? ?? '',
      hint: rawHint == null || rawHint.isEmpty ? null : rawHint,
      details: details,
    );
  }

  @override
  List<Object?> get props => [id, severity, summary, hint, details];
}

class DebugDoctorView extends Equatable {
  final bool ok;
  final int code;
  final int checkedAt;
  final int okCount;
  final int warnCount;
  final int failCount;
  final List<DebugDoctorCheck> checks;

  const DebugDoctorView({
    this.ok = true,
    this.code = 0,
    this.checkedAt = 0,
    this.okCount = 0,
    this.warnCount = 0,
    this.failCount = 0,
    this.checks = const [],
  });

  factory DebugDoctorView.fromJson(Map<String, dynamic> json) {
    final summary = json['summary'] is Map<String, dynamic>
        ? json['summary'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final rawChecks = json['checks'] as List<dynamic>? ?? const [];
    return DebugDoctorView(
      ok: json['ok'] as bool? ?? true,
      code: (json['code'] as num?)?.toInt() ?? 0,
      checkedAt: (json['checkedAt'] as num?)?.toInt() ?? 0,
      okCount: (summary['ok'] as num?)?.toInt() ?? 0,
      warnCount: (summary['warn'] as num?)?.toInt() ?? 0,
      failCount: (summary['fail'] as num?)?.toInt() ?? 0,
      checks: rawChecks
          .whereType<Map<String, dynamic>>()
          .map(DebugDoctorCheck.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
    ok,
    code,
    checkedAt,
    okCount,
    warnCount,
    failCount,
    checks,
  ];
}

class DebugQueueCountsView extends Equatable {
  final int pending;
  final int retrying;
  final int dead;

  const DebugQueueCountsView({
    this.pending = 0,
    this.retrying = 0,
    this.dead = 0,
  });

  factory DebugQueueCountsView.fromJson(Map<String, dynamic> json) {
    return DebugQueueCountsView(
      pending: (json['pending'] as num?)?.toInt() ?? 0,
      retrying: (json['retrying'] as num?)?.toInt() ?? 0,
      dead: (json['dead'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [pending, retrying, dead];
}

class DebugQueueItemView extends Equatable {
  final String queue; // 'effect' | 'outbox'
  final int id;
  final String state; // 'pending' | 'retrying' | 'dead'
  final String? kind;
  final String? ticketId;
  final int attempts;
  final int overdueMs;
  final String? lastError;

  const DebugQueueItemView({
    required this.queue,
    required this.id,
    required this.state,
    this.kind,
    this.ticketId,
    this.attempts = 0,
    this.overdueMs = 0,
    this.lastError,
  });

  factory DebugQueueItemView.fromJson(Map<String, dynamic> json, String queue) {
    return DebugQueueItemView(
      queue: queue,
      id: (json['id'] as num?)?.toInt() ?? 0,
      state: json['state'] as String? ?? 'pending',
      kind: json['kind'] as String?,
      ticketId: json['ticketId'] as String?,
      attempts: (json['attempts'] as num?)?.toInt() ?? 0,
      overdueMs: (json['overdueMs'] as num?)?.toInt() ?? 0,
      lastError: json['lastError'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    queue,
    id,
    state,
    kind,
    ticketId,
    attempts,
    overdueMs,
    lastError,
  ];
}

class DebugQueuesView extends Equatable {
  final int now;
  final DebugQueueCountsView effectCounts;
  final DebugQueueCountsView outboxCounts;
  final List<DebugQueueItemView> effects;
  final List<DebugQueueItemView> outbox;

  const DebugQueuesView({
    this.now = 0,
    this.effectCounts = const DebugQueueCountsView(),
    this.outboxCounts = const DebugQueueCountsView(),
    this.effects = const [],
    this.outbox = const [],
  });

  factory DebugQueuesView.fromJson(Map<String, dynamic> json) {
    final counts = json['counts'] is Map<String, dynamic>
        ? json['counts'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final rawEffects = json['effects'] as List<dynamic>? ?? const [];
    final rawOutbox = json['outbox'] as List<dynamic>? ?? const [];
    return DebugQueuesView(
      now: (json['now'] as num?)?.toInt() ?? 0,
      effectCounts: counts['effect'] is Map<String, dynamic>
          ? DebugQueueCountsView.fromJson(
              counts['effect'] as Map<String, dynamic>,
            )
          : const DebugQueueCountsView(),
      outboxCounts: counts['outbox'] is Map<String, dynamic>
          ? DebugQueueCountsView.fromJson(
              counts['outbox'] as Map<String, dynamic>,
            )
          : const DebugQueueCountsView(),
      effects: rawEffects
          .whereType<Map<String, dynamic>>()
          .map((e) => DebugQueueItemView.fromJson(e, 'effect'))
          .toList(),
      outbox: rawOutbox
          .whereType<Map<String, dynamic>>()
          .map((e) => DebugQueueItemView.fromJson(e, 'outbox'))
          .toList(),
    );
  }

  @override
  List<Object?> get props => [now, effectCounts, outboxCounts, effects, outbox];
}

class DebugJournalView extends Equatable {
  final int total;
  final int limit;
  final List<TraceEntryView> entries;

  const DebugJournalView({
    this.total = 0,
    this.limit = 50,
    this.entries = const [],
  });

  factory DebugJournalView.fromJson(Map<String, dynamic> json) {
    final rawEntries = json['entries'] as List<dynamic>? ?? const [];
    return DebugJournalView(
      total: (json['total'] as num?)?.toInt() ?? 0,
      limit: (json['limit'] as num?)?.toInt() ?? 50,
      entries: rawEntries
          .whereType<Map<String, dynamic>>()
          .map(TraceEntryView.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [total, limit, entries];
}

class DebugBundleView extends Equatable {
  final String format; // 'json' | 'markdown'
  final String? markdown;
  final Map<String, dynamic>? bundle;

  const DebugBundleView({this.format = 'markdown', this.markdown, this.bundle});

  factory DebugBundleView.fromJson(Map<String, dynamic> json) {
    return DebugBundleView(
      format: json['format'] as String? ?? 'markdown',
      markdown: json['markdown'] as String?,
      bundle: json['bundle'] is Map<String, dynamic>
          ? json['bundle'] as Map<String, dynamic>
          : null,
    );
  }

  @override
  List<Object?> get props => [format, markdown, bundle];
}
