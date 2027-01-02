import 'package:equatable/equatable.dart';

import 'image_attachment.dart';
import 'plan_models.dart';
import 'ticket_models.dart';

/// A clickable workspace UI action chip persisted on a main-session message.
class UiActionLink extends Equatable {
  final String kind;
  final String label;
  final Map<String, dynamic> payload;

  const UiActionLink({
    required this.kind,
    required this.label,
    this.payload = const {},
  });

  factory UiActionLink.fromJson(Map<String, dynamic> json) {
    final rawPayload = json['payload'];
    return UiActionLink(
      kind: json['kind'] as String? ?? '',
      label: json['label'] as String? ?? '',
      payload: rawPayload is Map<String, dynamic>
          ? Map<String, dynamic>.from(rawPayload)
          : const {},
    );
  }

  UiActionEvent toEvent({String? actionId}) => UiActionEvent(
    actionId: actionId ?? 'link-${kind.hashCode}-${label.hashCode}',
    kind: kind,
    label: label,
    payload: payload,
    at: DateTime.now().millisecondsSinceEpoch,
  );

  @override
  List<Object?> get props => [kind, label, payload];
}

/// Live workspace UI action pushed by the Hub over `/api/v1/ws` to the
/// originating `clientSessionId`.
class UiActionEvent extends Equatable {
  final String actionId;
  final String? clientSessionId;
  final String kind;
  final String? label;
  final Map<String, dynamic> payload;
  final int at;

  const UiActionEvent({
    required this.actionId,
    this.clientSessionId,
    required this.kind,
    this.label,
    this.payload = const {},
    required this.at,
  });

  factory UiActionEvent.fromJson(Map<String, dynamic> json) {
    final rawPayload = json['payload'];
    return UiActionEvent(
      actionId: json['actionId'] as String? ?? '',
      clientSessionId: json['clientSessionId'] as String?,
      kind: json['kind'] as String? ?? '',
      label: json['label'] as String?,
      payload: rawPayload is Map<String, dynamic>
          ? Map<String, dynamic>.from(rawPayload)
          : const {},
      at: (json['at'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [
    actionId,
    clientSessionId,
    kind,
    label,
    payload,
    at,
  ];
}

/// A `hub.changed` invalidation pushed by the Hub over `/api/v1/ws` whenever
/// server-side state mutates (tickets, plans, roles, projects, cron, ...).
/// Clients use it to refresh the affected data instead of restarting.
class HubChangeEvent extends Equatable {
  final String kind;
  final String? ticketId;
  final int? planId;
  final String? hookRunId;
  final int? memoryId;
  final String? proposalId;
  final String? questionId;
  final String? to;
  final TicketActivity? activity;

  const HubChangeEvent({
    required this.kind,
    this.ticketId,
    this.planId,
    this.hookRunId,
    this.memoryId,
    this.proposalId,
    this.questionId,
    this.to,
    this.activity,
  });

  factory HubChangeEvent.fromJson(Map<String, dynamic> json) {
    final rawActivity = json['activity'];
    return HubChangeEvent(
      kind: json['kind'] as String? ?? '',
      ticketId: json['ticketId'] as String?,
      planId: (json['planId'] as num?)?.toInt(),
      hookRunId: json['hookRunId'] as String?,
      memoryId: (json['memoryId'] as num?)?.toInt(),
      proposalId: json['proposalId'] as String?,
      questionId: json['questionId'] as String?,
      to: json['to'] as String?,
      activity: rawActivity is Map<String, dynamic>
          ? TicketActivity.fromJson(rawActivity)
          : null,
    );
  }

  @override
  List<Object?> get props => [
    kind,
    ticketId,
    planId,
    hookRunId,
    memoryId,
    proposalId,
    questionId,
    to,
    activity,
  ];
}

/// One structured diff entry shown inside a conversational control proposal card.
class ControlProposalDiffItem extends Equatable {
  final String field;
  final String? before;
  final String? after;
  final String? snippet;

  const ControlProposalDiffItem({
    required this.field,
    this.before,
    this.after,
    this.snippet,
  });

  factory ControlProposalDiffItem.fromJson(Map<String, dynamic> json) {
    return ControlProposalDiffItem(
      field: json['field'] as String? ?? '',
      before: json['before'] as String?,
      after: json['after'] as String?,
      snippet: json['snippet'] as String?,
    );
  }

  @override
  List<Object?> get props => [field, before, after, snippet];
}

/// Structured diff & impact warnings for a conversational control proposal.
class ControlProposalDiff extends Equatable {
  final List<ControlProposalDiffItem> items;
  final List<String> warnings;

  const ControlProposalDiff({this.items = const [], this.warnings = const []});

  factory ControlProposalDiff.fromJson(Map<String, dynamic> json) {
    return ControlProposalDiff(
      items: (json['items'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ControlProposalDiffItem.fromJson)
          .toList(),
      warnings: (json['warnings'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .where((s) => s.trim().isNotEmpty)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [items, warnings];
}

/// Interactive confirmation card metadata for an L2 (or strict-mode L1)
/// conversational control proposal.
class ControlProposalCardMeta extends Equatable {
  final String proposalId;
  final String domain;
  final String action;
  final String riskLevel;
  final String status;
  final String summary;
  final ControlProposalDiff diff;
  final String? sourceTicketId;
  final int createdAt;
  final int expiresAt;
  final int? resolvedAt;
  final String? resolvedBy;

  const ControlProposalCardMeta({
    required this.proposalId,
    required this.domain,
    required this.action,
    required this.riskLevel,
    required this.status,
    required this.summary,
    this.diff = const ControlProposalDiff(),
    this.sourceTicketId,
    this.createdAt = 0,
    this.expiresAt = 0,
    this.resolvedAt,
    this.resolvedBy,
  });

  bool get isPending => status == 'pending';
  bool get isDestructive => action == 'delete';
  bool get isTerminalCommand => domain == 'terminal' && action == 'run_command';

  ControlProposalCardMeta copyWith({
    String? status,
    int? resolvedAt,
    String? resolvedBy,
  }) {
    return ControlProposalCardMeta(
      proposalId: proposalId,
      domain: domain,
      action: action,
      riskLevel: riskLevel,
      status: status ?? this.status,
      summary: summary,
      diff: diff,
      sourceTicketId: sourceTicketId,
      createdAt: createdAt,
      expiresAt: expiresAt,
      resolvedAt: resolvedAt ?? this.resolvedAt,
      resolvedBy: resolvedBy ?? this.resolvedBy,
    );
  }

  factory ControlProposalCardMeta.fromJson(Map<String, dynamic> json) {
    final rawDiff = json['diff'];
    return ControlProposalCardMeta(
      proposalId: (json['proposalId'] ?? json['id']) as String? ?? '',
      domain: json['domain'] as String? ?? '',
      action: json['action'] as String? ?? '',
      riskLevel: json['riskLevel'] as String? ?? 'L2',
      status: json['status'] as String? ?? 'pending',
      summary: json['summary'] as String? ?? '',
      diff: rawDiff is Map<String, dynamic>
          ? ControlProposalDiff.fromJson(rawDiff)
          : const ControlProposalDiff(),
      sourceTicketId:
          json['sourceTicketId'] as String? ??
          (rawDiff is Map<String, dynamic>
              ? rawDiff['sourceTicketId'] as String?
              : null),
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      expiresAt: (json['expiresAt'] as num?)?.toInt() ?? 0,
      resolvedAt: (json['resolvedAt'] as num?)?.toInt(),
      resolvedBy: json['resolvedBy'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    proposalId,
    domain,
    action,
    riskLevel,
    status,
    summary,
    diff,
    sourceTicketId,
    createdAt,
    expiresAt,
    resolvedAt,
    resolvedBy,
  ];
}

/// Compact single-line receipt for an applied L1/L2 conversational control action.
class ControlActionReceipt extends Equatable {
  final String domain;
  final String action;
  final String? target;
  final String summary;
  final String? proposalId;
  final String? navSection;

  const ControlActionReceipt({
    required this.domain,
    required this.action,
    this.target,
    required this.summary,
    this.proposalId,
    this.navSection,
  });

  factory ControlActionReceipt.fromJson(Map<String, dynamic> json) {
    return ControlActionReceipt(
      domain: json['domain'] as String? ?? '',
      action: json['action'] as String? ?? '',
      target: json['target'] as String?,
      summary: json['summary'] as String? ?? '',
      proposalId: json['proposalId'] as String?,
      navSection: json['navSection'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    domain,
    action,
    target,
    summary,
    proposalId,
    navSection,
  ];
}

/// One selectable option inside a structured `ask_user_question` item.
class QuestionOptionMeta extends Equatable {
  final String key;
  final String? label;
  final String? description;

  const QuestionOptionMeta({required this.key, this.label, this.description});

  factory QuestionOptionMeta.fromJson(Map<String, dynamic> json) {
    final label = (json['label'] as String?)?.trim();
    final desc = (json['description'] as String?)?.trim();
    return QuestionOptionMeta(
      key: (json['key'] as String? ?? '').trim(),
      label: label != null && label.isNotEmpty ? label : null,
      description: desc != null && desc.isNotEmpty ? desc : null,
    );
  }

  @override
  List<Object?> get props => [key, label, description];
}

/// One question inside an `ask_user_question` card (1–5 questions per card).
class QuestionItemMeta extends Equatable {
  final String id;
  final String prompt;
  final bool multiSelect;
  final List<QuestionOptionMeta> options;
  final String? freeTextPlaceholder;

  const QuestionItemMeta({
    required this.id,
    required this.prompt,
    this.multiSelect = false,
    this.options = const [],
    this.freeTextPlaceholder,
  });

  factory QuestionItemMeta.fromJson(Map<String, dynamic> json) {
    final seenKeys = <String>{};
    final placeholder = (json['freeTextPlaceholder'] as String?)?.trim();
    return QuestionItemMeta(
      id: (json['id'] as String? ?? '').trim(),
      prompt: (json['prompt'] as String? ?? '').trim(),
      multiSelect: json['multiSelect'] as bool? ?? false,
      options: (json['options'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(QuestionOptionMeta.fromJson)
          .where((o) => o.key.isNotEmpty && seenKeys.add(o.key))
          .toList(),
      freeTextPlaceholder: placeholder != null && placeholder.isNotEmpty
          ? placeholder
          : null,
    );
  }

  @override
  List<Object?> get props => [
    id,
    prompt,
    multiSelect,
    options,
    freeTextPlaceholder,
  ];
}

/// User's submitted answer for one question item inside a [QuestionCardMeta].
class QuestionAnswerMeta extends Equatable {
  final String questionId;
  final List<String> selectedKeys;
  final String? text;

  const QuestionAnswerMeta({
    required this.questionId,
    this.selectedKeys = const [],
    this.text,
  });

  factory QuestionAnswerMeta.fromJson(Map<String, dynamic> json) {
    final text = (json['text'] as String?)?.trim();
    return QuestionAnswerMeta(
      questionId: (json['questionId'] as String? ?? '').trim(),
      selectedKeys: (json['selectedKeys'] as List<dynamic>? ?? const [])
          .map((e) => e.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList(),
      text: text != null && text.isNotEmpty ? text : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'questionId': questionId,
    if (selectedKeys.isNotEmpty) 'selectedKeys': selectedKeys,
    if (text != null && text!.trim().isNotEmpty) 'text': text!.trim(),
  };

  @override
  List<Object?> get props => [questionId, selectedKeys, text];
}

/// Optional instruction attached when answering a question card to remember the
/// user's choice into confirmed long- or plan-term memory.
class QuestionRememberOption extends Equatable {
  final String scopeKind; // 'global' | 'project' | 'role' | 'plan'
  final String? scopeId;
  final String? key;
  final String? abstractText;

  const QuestionRememberOption({
    required this.scopeKind,
    this.scopeId,
    this.key,
    this.abstractText,
  });

  Map<String, dynamic> toJson() => {
    'scopeKind': scopeKind,
    if (scopeId != null && scopeId!.trim().isNotEmpty)
      'scopeId': scopeId!.trim(),
    if (key != null && key!.trim().isNotEmpty) 'key': key!.trim(),
    if (abstractText != null && abstractText!.trim().isNotEmpty)
      'abstract': abstractText!.trim(),
  };

  @override
  List<Object?> get props => [scopeKind, scopeId, key, abstractText];
}

/// Interactive structured question card (`ask_user_question`) rendered in main or plan streams.
class QuestionCardMeta extends Equatable {
  final String questionId;
  final String callerKind; // 'router' | 'role' | 'plan'
  final String targetKind; // 'human' | 'router'
  final String? role;
  final String? ticketId;
  final int? planId;
  final String? planSlug;
  final String? title;
  final String? context;
  final List<String> relatedTicketIds;
  final List<QuestionItemMeta> questions;
  final String status; // 'pending' | 'answered' | 'dismissed' | 'declined'
  final List<QuestionAnswerMeta> answers;
  final String? declineReason;
  final String? answeredBy;
  final int? answeredAt;
  final int createdAt;
  final int? snoozedUntil;

  const QuestionCardMeta({
    required this.questionId,
    required this.callerKind,
    this.targetKind = 'human',
    this.role,
    this.ticketId,
    this.planId,
    this.planSlug,
    this.title,
    this.context,
    this.relatedTicketIds = const [],
    required this.questions,
    this.status = 'pending',
    this.answers = const [],
    this.declineReason,
    this.answeredBy,
    this.answeredAt,
    this.createdAt = 0,
    this.snoozedUntil,
  });

  bool get isPending => status == 'pending';
  bool get isAnswered => status == 'answered';
  bool get isDismissed => status == 'dismissed';
  bool get isDeclined => status == 'declined';
  bool isSnoozedAt(int nowMs) => snoozedUntil != null && snoozedUntil! > nowMs;
  bool get isSnoozed => isSnoozedAt(DateTime.now().millisecondsSinceEpoch);

  /// A question another agent answers: shown read-only, never with inputs.
  bool get isAgentTargeted => targetKind != 'human';

  QuestionCardMeta copyWith({
    String? status,
    List<QuestionAnswerMeta>? answers,
    String? answeredBy,
    int? answeredAt,
    int? snoozedUntil,
    bool clearSnoozedUntil = false,
  }) {
    return QuestionCardMeta(
      questionId: questionId,
      callerKind: callerKind,
      targetKind: targetKind,
      role: role,
      ticketId: ticketId,
      planId: planId,
      planSlug: planSlug,
      title: title,
      context: context,
      relatedTicketIds: relatedTicketIds,
      questions: questions,
      status: status ?? this.status,
      answers: answers ?? this.answers,
      declineReason: declineReason,
      answeredBy: answeredBy ?? this.answeredBy,
      answeredAt: answeredAt ?? this.answeredAt,
      createdAt: createdAt,
      snoozedUntil: clearSnoozedUntil
          ? null
          : (snoozedUntil ?? this.snoozedUntil),
    );
  }

  factory QuestionCardMeta.fromJson(Map<String, dynamic> json) {
    final title = (json['title'] as String?)?.trim();
    final context = (json['context'] as String?)?.trim();
    final seenRelated = <String>{};
    final relatedTicketIds =
        (json['relatedTicketIds'] as List<dynamic>? ?? const [])
            .map((e) => e.toString().trim())
            .where((s) => s.isNotEmpty && seenRelated.add(s))
            .toList();
    final declineReason = (json['declineReason'] as String?)?.trim();
    return QuestionCardMeta(
      questionId: (json['questionId'] ?? json['id']) as String? ?? '',
      callerKind: json['callerKind'] as String? ?? 'router',
      targetKind: json['targetKind'] as String? ?? 'human',
      role: json['role'] as String?,
      ticketId: json['ticketId'] as String?,
      planId: (json['planId'] as num?)?.toInt(),
      planSlug: json['planSlug'] as String?,
      title: title != null && title.isNotEmpty ? title : null,
      context: context != null && context.isNotEmpty ? context : null,
      relatedTicketIds: relatedTicketIds,
      questions: (json['questions'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(QuestionItemMeta.fromJson)
          .where((q) => q.id.isNotEmpty && q.prompt.isNotEmpty)
          .toList(),
      status: json['status'] as String? ?? 'pending',
      answers: (json['answers'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(QuestionAnswerMeta.fromJson)
          .where((a) => a.questionId.isNotEmpty)
          .toList(),
      answeredBy: json['answeredBy'] as String?,
      answeredAt: (json['answeredAt'] as num?)?.toInt(),
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      snoozedUntil: (json['snoozedUntil'] as num?)?.toInt(),
      declineReason: declineReason != null && declineReason.isNotEmpty
          ? declineReason
          : null,
    );
  }

  @override
  List<Object?> get props => [
    questionId,
    callerKind,
    targetKind,
    role,
    ticketId,
    planId,
    planSlug,
    title,
    context,
    relatedTicketIds,
    questions,
    status,
    answers,
    declineReason,
    answeredBy,
    answeredAt,
    createdAt,
    snoozedUntil,
  ];
}

/// Compact task entry & summary card rendered in the main session inbox.
class TaskCardMeta extends Equatable {
  final String ticketId;
  final String title;
  final String? role;
  final TicketPhase phase;
  final String event;
  final int? planId;
  final String? planSlug;
  final String? stepKey;
  final String? project;
  final String summary;
  final List<String> links;
  final bool needsPerson;
  final bool hasFullReport;

  const TaskCardMeta({
    required this.ticketId,
    required this.title,
    this.role,
    required this.phase,
    required this.event,
    this.planId,
    this.planSlug,
    this.stepKey,
    this.project,
    required this.summary,
    this.links = const [],
    this.needsPerson = false,
    this.hasFullReport = false,
  });

  factory TaskCardMeta.fromJson(Map<String, dynamic> json) {
    final phase = TicketPhase.fromWire(json['phase'] as String? ?? 'ended');
    return TaskCardMeta(
      ticketId: json['ticketId'] as String? ?? '',
      title: json['title'] as String? ?? '',
      role: json['role'] as String?,
      phase: phase,
      event: json['event'] as String? ?? 'ready',
      planId: (json['planId'] as num?)?.toInt(),
      planSlug: json['planSlug'] as String?,
      stepKey: json['stepKey'] as String?,
      project: json['project'] as String?,
      summary: json['summary'] as String? ?? '',
      links: (json['links'] as List<dynamic>? ?? const [])
          .map((e) => e.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList(),
      needsPerson: json['needsPerson'] as bool? ?? phase.needsPerson,
      hasFullReport: json['hasFullReport'] as bool? ?? false,
    );
  }

  @override
  List<Object?> get props => [
    ticketId,
    title,
    role,
    phase,
    event,
    planId,
    planSlug,
    stepKey,
    project,
    summary,
    links,
    needsPerson,
    hasFullReport,
  ];
}

/// Compact plan milestone summary notice rendered in the main session inbox.
class PlanNoticeMeta extends Equatable {
  final int planId;
  final String slug;
  final String title;
  final PlanStatus status;
  final String noticeKind;
  final String summary;
  final int completedTaskCount;
  final int totalTaskCount;
  final String? projectId;
  final String? project;
  final String? ticketId;
  final bool needsPerson;
  final String? reapprovalReason;
  final bool deleted;

  /// What the notice said when it was written; the Hub re-hydrates [status] and
  /// the counts live, so a superseded notice reads these.
  final PlanStatus? emittedStatus;
  final int? emittedCompletedTaskCount;
  final int? emittedTotalTaskCount;

  const PlanNoticeMeta({
    required this.planId,
    required this.slug,
    required this.title,
    required this.status,
    required this.noticeKind,
    required this.summary,
    this.completedTaskCount = 0,
    this.totalTaskCount = 0,
    this.projectId,
    this.project,
    this.ticketId,
    this.needsPerson = false,
    this.reapprovalReason,
    this.deleted = false,
    this.emittedStatus,
    this.emittedCompletedTaskCount,
    this.emittedTotalTaskCount,
  });

  factory PlanNoticeMeta.fromJson(Map<String, dynamic> json) {
    final noticeKind = json['noticeKind'] as String? ?? 'pending_acceptance';
    final emitted = json['emitted'] is Map<String, dynamic>
        ? json['emitted'] as Map<String, dynamic>
        : null;
    return PlanNoticeMeta(
      planId: (json['planId'] as num?)?.toInt() ?? 0,
      slug: json['slug'] as String? ?? '',
      title: json['title'] as String? ?? '',
      status: PlanStatus.fromWire(
        json['status'] as String? ?? 'pending_acceptance',
      ),
      noticeKind: noticeKind,
      summary: json['summary'] as String? ?? '',
      completedTaskCount: (json['completedTaskCount'] as num?)?.toInt() ?? 0,
      totalTaskCount: (json['totalTaskCount'] as num?)?.toInt() ?? 0,
      projectId: json['projectId'] as String?,
      project: json['project'] as String?,
      ticketId: json['ticketId'] as String?,
      needsPerson:
          json['needsPerson'] as bool? ??
          (noticeKind == 'pending_acceptance' ||
              noticeKind == 'attention' ||
              noticeKind == 'reapproval_required'),
      reapprovalReason: json['reapprovalReason'] as String?,
      deleted: json['deleted'] as bool? ?? false,
      emittedStatus: emitted == null
          ? null
          : PlanStatus.fromWire(emitted['status'] as String? ?? ''),
      emittedCompletedTaskCount: (emitted?['completedTaskCount'] as num?)
          ?.toInt(),
      emittedTotalTaskCount: (emitted?['totalTaskCount'] as num?)?.toInt(),
    );
  }

  @override
  List<Object?> get props => [
    planId,
    slug,
    title,
    status,
    noticeKind,
    summary,
    completedTaskCount,
    totalTaskCount,
    projectId,
    project,
    ticketId,
    needsPerson,
    reapprovalReason,
    deleted,
    emittedStatus,
    emittedCompletedTaskCount,
    emittedTotalTaskCount,
  ];
}

/// Explicit provenance tier for a conversation entry, distinguishing channel
/// owner direct speech from child-ticket reports, cross-channel forwarded
/// cards, and host-generated system notices.
enum ConversationOrigin {
  direct('direct'),
  childReport('child_report'),
  forwarded('forwarded'),
  system('system');

  final String wireValue;
  const ConversationOrigin(this.wireValue);

  static ConversationOrigin? tryParse(String? raw) => switch (raw) {
    'direct' => ConversationOrigin.direct,
    'child_report' => ConversationOrigin.childReport,
    'forwarded' => ConversationOrigin.forwarded,
    'system' => ConversationOrigin.system,
    _ => null,
  };
}

/// Structured provenance metadata accompanying non-direct conversation entries.
class ConversationReplyRef extends Equatable {
  final int id;
  final String author;
  final String preview;

  const ConversationReplyRef({
    required this.id,
    required this.author,
    required this.preview,
  });

  factory ConversationReplyRef.fromJson(Map<String, dynamic> json) {
    return ConversationReplyRef(
      id: (json['id'] as num?)?.toInt() ?? 0,
      author: json['author'] as String? ?? '',
      preview: json['preview'] as String? ?? '',
    );
  }

  @override
  List<Object?> get props => [id, author, preview];
}

class ConversationOriginMeta extends Equatable {
  final String? sourceKind;
  final String? ticketId;
  final String? stepKey;
  final String? stepTitle;
  final int? planId;
  final String? planSlug;
  final String? role;
  final int? reportId;

  /// The person message this reply answers, resolved by the hub from the ticket's inputs.
  final ConversationReplyRef? answersTo;
  final String? summary;

  const ConversationOriginMeta({
    this.sourceKind,
    this.ticketId,
    this.stepKey,
    this.stepTitle,
    this.planId,
    this.planSlug,
    this.role,
    this.reportId,
    this.answersTo,
    this.summary,
  });

  factory ConversationOriginMeta.fromJson(Map<String, dynamic> json) {
    return ConversationOriginMeta(
      sourceKind: json['sourceKind'] as String?,
      ticketId: json['ticketId'] as String?,
      stepKey: json['stepKey'] as String?,
      stepTitle: json['stepTitle'] as String?,
      planId: (json['planId'] as num?)?.toInt(),
      planSlug: json['planSlug'] as String?,
      role: json['role'] as String?,
      reportId: (json['reportId'] as num?)?.toInt(),
      answersTo: json['answersTo'] is Map<String, dynamic>
          ? ConversationReplyRef.fromJson(
              json['answersTo'] as Map<String, dynamic>,
            )
          : null,
      summary: json['summary'] as String?,
    );
  }

  @override
  List<Object?> get props => [
    sourceKind,
    ticketId,
    stepKey,
    stepTitle,
    planId,
    planSlug,
    role,
    reportId,
    answersTo,
    summary,
  ];
}

/// One bubble in the unified G7 main session stream (`person` / `role` / `router`).
class ConversationItemView extends Equatable {
  final int id;
  final String speaker;
  final String author;
  final ConversationOrigin? origin;
  final ConversationOriginMeta? originMeta;
  final String? triggerId;

  /// Originating trigger's source name (`gui` / `cli` / `github` / …), when the
  /// hub records it — used to pick the person bubble's avatar glyph.
  final String? source;
  final String? role;
  final String? ticketId;
  final int? planId;
  final int? replyToId;
  final ConversationReplyRef? replyTo;
  final String? to;
  final String? status;
  final String? verdict;
  final String text;
  final int at;

  /// Pasted images that traveled with the message, in order.
  final List<ImageAttachmentView> images;
  final PlanCardMeta? planCard;
  final PlanChangeReceiptMeta? planChangeReceipt;
  final TaskCardMeta? taskCard;
  final List<TaskCardMeta> taskCards;
  final PlanNoticeMeta? planNotice;
  final ControlProposalCardMeta? proposalCard;
  final List<ControlProposalCardMeta> proposalCards;
  final QuestionCardMeta? questionCard;
  final List<ControlActionReceipt> actionReceipts;
  final List<UiActionLink> uiLinks;

  const ConversationItemView({
    required this.id,
    required this.speaker,
    required this.author,
    this.origin,
    this.originMeta,
    this.triggerId,
    this.source,
    this.role,
    this.ticketId,
    this.planId,
    this.replyToId,
    this.replyTo,
    this.to,
    this.status,
    this.verdict,
    required this.text,
    required this.at,
    this.images = const [],
    this.planCard,
    this.planChangeReceipt,
    this.taskCard,
    this.taskCards = const [],
    this.planNotice,
    this.proposalCard,
    this.proposalCards = const [],
    this.questionCard,
    this.actionReceipts = const [],
    this.uiLinks = const [],
  });

  bool get isPerson => speaker == 'person';
  bool get isRole => speaker == 'role';
  bool get isRouter => speaker == 'router';

  /// Resolved provenance tier: honors explicit [origin] when present, falling
  /// back cleanly for legacy/test fixtures without an explicit field.
  ConversationOrigin get effectiveOrigin {
    if (origin != null) return origin!;
    if (isPerson) return ConversationOrigin.direct;
    if (planChangeReceipt != null) return ConversationOrigin.system;
    if (taskCard != null ||
        taskCards.isNotEmpty ||
        planNotice != null ||
        planCard != null ||
        (questionCard != null && questionCard!.callerKind != 'router')) {
      return ConversationOrigin.forwarded;
    }
    return ConversationOrigin.direct;
  }

  /// Deduplicated list of all task cards attached to this message.
  List<TaskCardMeta> get allTaskCards {
    if (taskCards.isNotEmpty) return taskCards;
    if (taskCard != null) return [taskCard!];
    return const [];
  }

  /// Deduplicated list of all proposal cards attached to this message.
  List<ControlProposalCardMeta> get allProposalCards {
    if (proposalCards.isNotEmpty) return proposalCards;
    if (proposalCard != null) return [proposalCard!];
    return const [];
  }

  ConversationItemView copyWith({
    ConversationOrigin? origin,
    bool clearTaskCards = false,
    ControlProposalCardMeta? proposalCard,
    List<ControlProposalCardMeta>? proposalCards,
    QuestionCardMeta? questionCard,
  }) {
    return ConversationItemView(
      id: id,
      speaker: speaker,
      author: author,
      origin: origin ?? this.origin,
      originMeta: originMeta,
      triggerId: triggerId,
      source: source,
      role: role,
      ticketId: ticketId,
      planId: planId,
      replyToId: replyToId,
      replyTo: replyTo,
      to: to,
      status: status,
      verdict: verdict,
      text: text,
      at: at,
      images: images,
      planCard: planCard,
      planChangeReceipt: planChangeReceipt,
      taskCard: clearTaskCards ? null : taskCard,
      taskCards: clearTaskCards ? const [] : taskCards,
      planNotice: planNotice,
      proposalCard: proposalCard ?? this.proposalCard,
      proposalCards: proposalCards ?? this.proposalCards,
      questionCard: questionCard ?? this.questionCard,
      actionReceipts: actionReceipts,
      uiLinks: uiLinks,
    );
  }

  factory ConversationItemView.fromJson(Map<String, dynamic> json) {
    return ConversationItemView(
      id: (json['id'] as num?)?.toInt() ?? 0,
      speaker: json['speaker'] as String? ?? 'router',
      author: json['author'] as String? ?? 'system',
      origin: ConversationOrigin.tryParse(json['origin'] as String?),
      originMeta: json['originMeta'] is Map<String, dynamic>
          ? ConversationOriginMeta.fromJson(
              json['originMeta'] as Map<String, dynamic>,
            )
          : null,
      triggerId: json['triggerId'] as String?,
      source: json['source'] as String?,
      role: json['role'] as String?,
      ticketId: json['ticketId'] as String?,
      planId: (json['planId'] as num?)?.toInt(),
      replyToId: (json['replyToId'] as num?)?.toInt(),
      replyTo: json['replyTo'] is Map<String, dynamic>
          ? ConversationReplyRef.fromJson(
              json['replyTo'] as Map<String, dynamic>,
            )
          : null,
      to: json['to'] as String?,
      status: json['status'] as String?,
      verdict: json['verdict'] as String?,
      text: json['text'] as String? ?? '',
      at: (json['at'] as num?)?.toInt() ?? 0,
      images: (json['images'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ImageAttachmentView.fromJson)
          .toList(),
      planCard: json['planCard'] is Map<String, dynamic>
          ? PlanCardMeta.fromJson(json['planCard'] as Map<String, dynamic>)
          : null,
      planChangeReceipt: json['planChangeReceipt'] is Map<String, dynamic>
          ? PlanChangeReceiptMeta.fromJson(
              json['planChangeReceipt'] as Map<String, dynamic>,
            )
          : null,
      taskCard: json['taskCard'] is Map<String, dynamic>
          ? TaskCardMeta.fromJson(json['taskCard'] as Map<String, dynamic>)
          : null,
      taskCards: (json['taskCards'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(TaskCardMeta.fromJson)
          .toList(),
      planNotice: json['planNotice'] is Map<String, dynamic>
          ? PlanNoticeMeta.fromJson(json['planNotice'] as Map<String, dynamic>)
          : null,
      proposalCard: json['proposalCard'] is Map<String, dynamic>
          ? ControlProposalCardMeta.fromJson(
              json['proposalCard'] as Map<String, dynamic>,
            )
          : null,
      proposalCards: (json['proposalCards'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ControlProposalCardMeta.fromJson)
          .toList(),
      questionCard: json['questionCard'] is Map<String, dynamic>
          ? QuestionCardMeta.fromJson(
              json['questionCard'] as Map<String, dynamic>,
            )
          : null,
      actionReceipts: (json['actionReceipts'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(ControlActionReceipt.fromJson)
          .toList(),
      uiLinks: (json['uiLinks'] as List<dynamic>? ?? const [])
          .whereType<Map<String, dynamic>>()
          .map(UiActionLink.fromJson)
          .toList(),
    );
  }

  @override
  List<Object?> get props => [
    id,
    speaker,
    author,
    origin,
    originMeta,
    triggerId,
    source,
    role,
    ticketId,
    planId,
    replyToId,
    replyTo,
    to,
    status,
    verdict,
    text,
    at,
    images,
    planCard,
    planChangeReceipt,
    taskCard,
    taskCards,
    planNotice,
    proposalCard,
    proposalCards,
    questionCard,
    actionReceipts,
    uiLinks,
  ];
}

class ConversationSnapshot extends Equatable {
  final List<ConversationItemView> items;
  final int cursor;
  final bool hasMore;
  final int remainingOlder;

  const ConversationSnapshot({
    this.items = const [],
    this.cursor = 0,
    this.hasMore = false,
    this.remainingOlder = 0,
  });

  factory ConversationSnapshot.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] as List<dynamic>? ?? const [];
    return ConversationSnapshot(
      items: rawItems
          .whereType<Map<String, dynamic>>()
          .map(ConversationItemView.fromJson)
          .toList(),
      cursor: (json['cursor'] as num?)?.toInt() ?? 0,
      hasMore: json['hasMore'] as bool? ?? false,
      remainingOlder: (json['remainingOlder'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [items, cursor, hasMore, remainingOlder];
}

class TranscriptExportResult extends Equatable {
  final String markdown;
  final String suggestedFilename;
  final int messageCount;
  final bool truncated;

  const TranscriptExportResult({
    required this.markdown,
    required this.suggestedFilename,
    required this.messageCount,
    this.truncated = false,
  });

  factory TranscriptExportResult.fromJson(Map<String, dynamic> json) {
    return TranscriptExportResult(
      markdown: json['markdown'] as String? ?? '',
      suggestedFilename:
          json['suggestedFilename'] as String? ?? 'transcript.md',
      messageCount: (json['messageCount'] as num?)?.toInt() ?? 0,
      truncated: json['truncated'] == true,
    );
  }

  @override
  List<Object?> get props => [
    markdown,
    suggestedFilename,
    messageCount,
    truncated,
  ];
}
