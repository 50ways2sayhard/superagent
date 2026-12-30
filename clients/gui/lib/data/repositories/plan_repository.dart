import '../../core/models/hub_models.dart';
import '../../core/protocol/superagent_client.dart';

/// Narrow repository port for Plan Mode CRUD, execution, messaging, and activity.
abstract interface class PlanRepository {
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
  Future<HookRunView> retryHookRun(String runId);
  Future<HookRunLogView> hookRunLog(String runId, {int? tailBytes});
  Future<PlanDetailView> archivePlan(Object planRef);
  Future<PlanDetailView> unarchivePlan(Object planRef);
  Future<void> deletePlan(Object planRef);
  Future<PlanExportResult> exportPlan(
    Object planRef, {
    bool writeToProject = false,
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
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    int? limit,
    String? to,
    int waitMs = 0,
  });
  Future<void> setSnooze({
    required String targetKind,
    required String targetId,
    int? snoozedUntil,
  });
}

class TransportPlanRepository implements PlanRepository {
  final SuperAgentTransport _transport;

  const TransportPlanRepository(this._transport);

  @override
  Future<List<PlanSummary>> plans({
    String? project,
    String? status,
    bool includeArchived = false,
  }) => _transport.plans(
    project: project,
    status: status,
    includeArchived: includeArchived,
  );

  @override
  Future<PlanDetailView> planDetail(
    Object planRef, {
    bool includeArtifactBodies = false,
  }) => _transport.planDetail(
    planRef,
    includeArtifactBodies: includeArtifactBodies,
  );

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
  }) => _transport.createPlan(
    title: title,
    slug: slug,
    summary: summary,
    bodyMarkdown: bodyMarkdown,
    project: project,
    orchestratorRoleId: orchestratorRoleId,
    orchestratorRole: orchestratorRole,
    syncToProjectFile: syncToProjectFile,
    steps: steps,
  );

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
  }) => _transport.updatePlan(
    planRef,
    title: title,
    slug: slug,
    summary: summary,
    bodyMarkdown: bodyMarkdown,
    project: project,
    clearProject: clearProject,
    orchestratorRoleId: orchestratorRoleId,
    orchestratorRole: orchestratorRole,
    clearOrchestratorRole: clearOrchestratorRole,
    syncToProjectFile: syncToProjectFile,
    steps: steps,
  );

  @override
  Future<PlanExecuteResult> executePlan(
    Object planRef, {
    String mode = 'auto',
    List<String>? stepKeys,
    Map<String, String>? roleOverrides,
  }) => _transport.executePlan(
    planRef,
    mode: mode,
    stepKeys: stepKeys,
    roleOverrides: roleOverrides,
  );

  @override
  Future<({PlanDetailView plan, List<String> startedTicketIds})>
  startPlanBacklog(Object planRef, {List<String>? ticketIds}) =>
      _transport.startPlanBacklog(planRef, ticketIds: ticketIds);

  @override
  Future<PlanDetailView> acceptPlan(
    Object planRef, {
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  }) => _transport.acceptPlan(
    planRef,
    skipHookIds: skipHookIds,
    approvedPlanHookIds: approvedPlanHookIds,
  );

  @override
  Future<PlanDetailView> cancelPlan(
    Object planRef, {
    bool stopRunningTickets = false,
    String? reason,
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  }) => _transport.cancelPlan(
    planRef,
    stopRunningTickets: stopRunningTickets,
    reason: reason,
    skipHookIds: skipHookIds,
    approvedPlanHookIds: approvedPlanHookIds,
  );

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
  }) => _transport.savePlanHook(
    planRef: planRef,
    hookId: hookId,
    kind: kind,
    baseHookId: baseHookId,
    name: name,
    enabled: enabled,
    on: on,
    priority: priority,
    command: command,
    cwd: cwd,
    timeoutMs: timeoutMs,
    visibility: visibility,
    vars: vars,
  );

  @override
  Future<({bool deleted, List<ResolvedPlanHookView> hooks})> deletePlanHook({
    required Object planRef,
    required String hookId,
  }) => _transport.deletePlanHook(planRef: planRef, hookId: hookId);

  @override
  Future<({PlanTargetView target, List<PlanTargetView> targets})>
  savePlanTarget({
    required Object planRef,
    required String key,
    required String path,
    String kind = 'workspace',
    String? note,
  }) => _transport.savePlanTarget(
    planRef: planRef,
    key: key,
    path: path,
    kind: kind,
    note: note,
  );

  @override
  Future<({bool removed, List<PlanTargetView> targets})> deletePlanTarget({
    required Object planRef,
    required String key,
  }) => _transport.deletePlanTarget(planRef: planRef, key: key);

  @override
  Future<HookRunView> retryHookRun(String runId) =>
      _transport.retryHookRun(runId);

  @override
  Future<HookRunLogView> hookRunLog(String runId, {int? tailBytes}) =>
      _transport.hookRunLog(runId, tailBytes: tailBytes);

  @override
  Future<PlanDetailView> archivePlan(Object planRef) =>
      _transport.archivePlan(planRef);

  @override
  Future<PlanDetailView> unarchivePlan(Object planRef) =>
      _transport.unarchivePlan(planRef);

  @override
  Future<void> deletePlan(Object planRef) => _transport.deletePlan(planRef);

  @override
  Future<PlanExportResult> exportPlan(
    Object planRef, {
    bool writeToProject = false,
  }) => _transport.exportPlan(planRef, writeToProject: writeToProject);

  @override
  Future<({int planId, String sessionId, int messageId})> sendPlanMessage({
    required Object planRef,
    required String text,
    String? requestId,
    int? replyToId,
    List<ImageAttachmentView> images = const [],
  }) => _transport.sendPlanMessage(
    planRef: planRef,
    text: text,
    requestId: requestId,
    replyToId: replyToId,
    images: images,
  );

  @override
  Future<List<PlanActivityEntry>> listPlanActivity(
    Object planRef, {
    int after = 0,
  }) => _transport.listPlanActivity(planRef, after: after);

  @override
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    int? limit,
    String? to,
    int waitMs = 0,
  }) => _transport.conversation(
    after: after,
    before: before,
    limit: limit,
    to: to,
    waitMs: waitMs,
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
}
