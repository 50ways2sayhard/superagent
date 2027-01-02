import '../../core/models/hub_models.dart';
import '../../core/protocol/superagent_client.dart';

/// Narrow repository port for Ticket lifecycle, detail polling, deliverables,
/// diagnostics (`trace` / `why` / `run` / `context`), and snooze.
abstract interface class TicketRepository {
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
  Future<TicketCheckpointsSnapshot> checkpoints(String ticketId);
  Future<TicketCheckpointDiff> checkpointDiff({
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
  Future<TicketTodosSnapshot> todos(String ticketId);
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> createTodo({
    required String ticketId,
    required String content,
    String? status,
  });
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> updateTodo({
    required String ticketId,
    required String id,
    String? content,
    String? status,
  });
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> toggleTodo({
    required String ticketId,
    required String id,
  });
  Future<List<TicketTodoItem>> deleteTodo({
    required String ticketId,
    required String id,
  });
  Future<TicketSummary?> updateTicketDeps({
    required String ticketId,
    required List<String> dependsOn,
  });
  Future<TicketSummary?> startTicket(String ticketId);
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
  Future<List<DeliverableView>> deliverables({
    String? ticketId,
    int? planId,
    String? project,
    String? query,
    int? limit,
    bool? includeBody,
    int? reportId,
  });
  Future<void> setSnooze({
    required String targetKind,
    required String targetId,
    int? snoozedUntil,
  });
  Future<TranscriptExportResult> exportTicket(
    String ticketId, {
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  });
}

class TransportTicketRepository implements TicketRepository {
  final SuperAgentTransport _transport;

  const TransportTicketRepository(this._transport);

  @override
  Future<List<TicketSummary>> tickets({
    bool includeArchived = false,
    List<String>? ticketIds,
  }) => _transport.tickets(
    includeArchived: includeArchived,
    ticketIds: ticketIds,
  );

  @override
  Future<TicketConversation> messages(String ticketId) =>
      _transport.messages(ticketId);

  @override
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  }) => _transport.updates(
    ref: ref,
    after: after,
    activityAfter: activityAfter,
    waitMs: waitMs,
    includeInputs: includeInputs,
    includeMessages: includeMessages,
    inputsAfter: inputsAfter,
  );

  @override
  Future<AskResult> ask({
    required String text,
    required String requestId,
    String? scope,
  }) => _transport.ask(text: text, requestId: requestId, scope: scope);

  @override
  Future<ExternalIssueListResult> listExternalIssues({
    String source = 'all',
    String? project,
    String? query,
    int? limit,
    bool refresh = false,
  }) => _transport.listExternalIssues(
    source: source,
    project: project,
    query: query,
    limit: limit,
    refresh: refresh,
  );

  @override
  Future<ExternalIssueItem> getExternalIssue({
    required String ref,
    String? source,
    String? project,
    bool refresh = false,
  }) => _transport.getExternalIssue(
    ref: ref,
    source: source,
    project: project,
    refresh: refresh,
  );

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
  }) => _transport.reply(
    ticketId: ticketId,
    text: text,
    requestId: requestId,
    replyToId: replyToId,
    to: to,
    images: images,
    permissionMode: permissionMode,
    sandboxPolicy: sandboxPolicy,
    effort: effort,
    clearPermissionMode: clearPermissionMode,
    clearSandboxPolicy: clearSandboxPolicy,
    clearEffort: clearEffort,
  );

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
  }) => _transport.reopen(
    ticketId: ticketId,
    text: text,
    requestId: requestId,
    replyToId: replyToId,
    to: to,
    images: images,
    permissionMode: permissionMode,
    sandboxPolicy: sandboxPolicy,
    effort: effort,
    clearPermissionMode: clearPermissionMode,
    clearSandboxPolicy: clearSandboxPolicy,
    clearEffort: clearEffort,
  );

  @override
  Future<void> stopTicket({required String ticketId, String? reason}) =>
      _transport.stopTicket(ticketId: ticketId, reason: reason);

  @override
  Future<List<TicketInput>> updateQueuedInput({
    required String ticketId,
    required String inputId,
    required String text,
  }) => _transport.updateQueuedInput(
    ticketId: ticketId,
    inputId: inputId,
    text: text,
  );

  @override
  Future<List<TicketInput>> cancelQueuedInput({
    required String ticketId,
    required String inputId,
  }) => _transport.cancelQueuedInput(ticketId: ticketId, inputId: inputId);

  @override
  Future<List<TicketInput>> interruptAndRedirectTicket({
    required String ticketId,
    String? reason,
  }) =>
      _transport.interruptAndRedirectTicket(ticketId: ticketId, reason: reason);

  @override
  Future<void> retryTicket({
    required String ticketId,
    bool fresh = false,
    String? profile,
  }) => _transport.retryTicket(
    ticketId: ticketId,
    fresh: fresh,
    profile: profile,
  );

  @override
  Future<void> closeTicket({required String ticketId, String? reason}) =>
      _transport.closeTicket(ticketId: ticketId, reason: reason);

  @override
  Future<void> archiveTicket({required String ticketId, String? reason}) =>
      _transport.archiveTicket(ticketId: ticketId, reason: reason);

  @override
  Future<void> unarchiveTicket({required String ticketId}) =>
      _transport.unarchiveTicket(ticketId: ticketId);

  @override
  Future<TicketCheckpointsSnapshot> checkpoints(String ticketId) =>
      _transport.ticketCheckpoints(ticketId);

  @override
  Future<TicketCheckpointDiff> checkpointDiff({
    required String ticketId,
    required String checkpointId,
  }) => _transport.ticketCheckpointDiff(
    ticketId: ticketId,
    checkpointId: checkpointId,
  );

  @override
  Future<TicketRewindResult> rewindTicket({
    required String ticketId,
    String? checkpointId,
  }) => _transport.rewindTicket(ticketId: ticketId, checkpointId: checkpointId);

  @override
  Future<TicketBranchResult> branchTicket({
    required String ticketId,
    String? checkpointId,
    String? name,
    String? prompt,
  }) => _transport.branchTicket(
    ticketId: ticketId,
    checkpointId: checkpointId,
    name: name,
    prompt: prompt,
  );

  @override
  Future<TicketTodosSnapshot> todos(String ticketId) =>
      _transport.ticketTodos(ticketId);

  @override
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> createTodo({
    required String ticketId,
    required String content,
    String? status,
  }) => _transport.createTicketTodo(
    ticketId: ticketId,
    content: content,
    status: status,
  );

  @override
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> updateTodo({
    required String ticketId,
    required String id,
    String? content,
    String? status,
  }) => _transport.updateTicketTodo(
    ticketId: ticketId,
    id: id,
    content: content,
    status: status,
  );

  @override
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> toggleTodo({
    required String ticketId,
    required String id,
  }) => _transport.toggleTicketTodo(ticketId: ticketId, id: id);

  @override
  Future<List<TicketTodoItem>> deleteTodo({
    required String ticketId,
    required String id,
  }) => _transport.deleteTicketTodo(ticketId: ticketId, id: id);

  @override
  Future<TicketSummary?> updateTicketDeps({
    required String ticketId,
    required List<String> dependsOn,
  }) => _transport.updateTicketDeps(ticketId: ticketId, dependsOn: dependsOn);

  @override
  Future<TicketSummary?> startTicket(String ticketId) =>
      _transport.startTicket(ticketId);

  @override
  Future<void> addFeedback({
    required String ref,
    required String label,
    String? note,
  }) => _transport.addFeedback(ref: ref, label: label, note: note);

  @override
  Future<List<TraceEntryView>> trace(String ref, {int? sinceSeq}) =>
      _transport.trace(ref, sinceSeq: sinceSeq);

  @override
  Future<WhyExplanation> why(String ref) => _transport.why(ref);

  @override
  Future<TraceEntryView> runArchive(String assignmentId) =>
      _transport.runArchive(assignmentId);

  @override
  Future<RunStreamChunk> runStream(
    String assignmentId, {
    int offset = 0,
    int stderrOffset = 0,
    int? maxBytes,
    int? maxLines,
  }) => _transport.runStream(
    assignmentId,
    offset: offset,
    stderrOffset: stderrOffset,
    maxBytes: maxBytes,
    maxLines: maxLines,
  );

  @override
  Future<SessionContextView> fetchContext({String target = 'main'}) =>
      _transport.fetchContext(target: target);

  @override
  Future<List<DeliverableView>> deliverables({
    String? ticketId,
    int? planId,
    String? project,
    String? query,
    int? limit,
    bool? includeBody,
    int? reportId,
  }) => _transport.deliverables(
    ticketId: ticketId,
    planId: planId,
    project: project,
    query: query,
    limit: limit,
    includeBody: includeBody,
    reportId: reportId,
  );

  @override
  Future<void> setSnooze({
    required String targetKind,
    required String targetId,
    int? snoozedUntil,
  }) => _transport.setSnooze(
    targetKind: targetKind,
    targetId: targetId,
    snoozedUntil: snoozedUntil,
  );

  @override
  Future<TranscriptExportResult> exportTicket(
    String ticketId, {
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  }) => _transport.exportTicket(
    ticketId,
    includeTimestamps: includeTimestamps,
    includeToolSummaries: includeToolSummaries,
  );
}
