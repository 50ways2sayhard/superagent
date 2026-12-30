import '../../../core/models/hub_models.dart';

/// Copy of [t] with a new [phase] (and ended/archived metadata, when given).
TicketSummary ticketWithPhase(
  TicketSummary t,
  TicketPhase phase,
  String? endedReason, {
  String? archivedBy,
  int? archivedAt,
  String? archivedReason,
  String? statusReason,
  bool clearStatusReason = false,
  int? retryAt,
}) => TicketSummary(
  id: t.id,
  shortName: t.shortName,
  title: t.title,
  scope: t.scope,
  projectId: t.projectId,
  project: t.project,
  source: t.source,
  role: t.role,
  worker: t.worker,
  phase: phase,
  follows: t.follows,
  endedReason: phase.isInactive ? (endedReason ?? t.endedReason) : null,
  archivedBy: phase == TicketPhase.archived
      ? (archivedBy ?? t.archivedBy)
      : null,
  archivedAt: phase == TicketPhase.archived
      ? (archivedAt ?? t.archivedAt)
      : null,
  archivedReason: phase == TicketPhase.archived
      ? (archivedReason ?? t.archivedReason)
      : null,
  statusReason: clearStatusReason ? null : (statusReason ?? t.statusReason),
  retryAt: phase == TicketPhase.idle ? (retryAt ?? t.retryAt) : null,
  retryAttempt: phase == TicketPhase.idle ? t.retryAttempt : null,
  dependsOn: t.dependsOn,
  blocks: t.blocks,
  usageSummary: t.usageSummary,
  latestActivity: t.latestActivity,
  activityCount: t.activityCount,
  planId: t.planId,
  planStepId: t.planStepId,
  createdAt: t.createdAt,
  updatedAt: t.updatedAt,
  snoozedUntil: phase.needsPerson ? t.snoozedUntil : null,
);

/// Returns true when [a] and [b] contain the exact same activities in order.
bool activityListsEqual(List<TicketActivity> a, List<TicketActivity> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Upserts [incoming] activities by `id` into [existing], returning an
/// unmodifiable sorted list (or [existing] unchanged when nothing differs).
List<TicketActivity> upsertActivityList(
  List<TicketActivity> existing,
  List<TicketActivity> incoming, {
  bool replace = false,
}) {
  if (incoming.isEmpty && !replace) return existing;
  final base = replace ? const <TicketActivity>[] : existing;
  final byId = <int, TicketActivity>{for (final a in base) a.id: a};
  for (final a in incoming) {
    byId[a.id] = a;
  }
  final merged = byId.values.toList()..sort((a, b) => a.id.compareTo(b.id));
  if (activityListsEqual(existing, merged)) return existing;
  return List<TicketActivity>.unmodifiable(merged);
}

/// Merges [incoming] activity into [ticketId]'s list (upserted by id, sorted);
/// returns [current] unchanged when nothing changed so callers can use `identical`.
Map<String, List<TicketActivity>> mergeTicketActivities(
  Map<String, List<TicketActivity>> current,
  String ticketId,
  List<TicketActivity> incoming, {
  bool replace = false,
}) {
  if (incoming.isEmpty && !replace) return current;
  final existing = current[ticketId] ?? const <TicketActivity>[];
  final merged = upsertActivityList(existing, incoming, replace: replace);
  if (merged.isEmpty) {
    if (!current.containsKey(ticketId)) return current;
    final copy = Map<String, List<TicketActivity>>.of(current)
      ..remove(ticketId);
    return Map<String, List<TicketActivity>>.unmodifiable(copy);
  }
  final prev = current[ticketId];
  if (prev != null && activityListsEqual(prev, merged)) {
    return current;
  }
  return Map<String, List<TicketActivity>>.unmodifiable({
    ...current,
    ticketId: merged,
  });
}

/// Id of the newest cached activity for [ticketId], or 0.
int activityCursorFor(
  Map<String, List<TicketActivity>> activities,
  String? ticketId,
) {
  if (ticketId == null) return 0;
  final list = activities[ticketId];
  return (list == null || list.isEmpty) ? 0 : list.last.id;
}

/// Highest numeric `input:<id>` cursor present in [inputs], or 0.
int inputCursorFor(List<TicketInput> inputs) {
  var maxId = 0;
  for (final input in inputs) {
    if (!input.id.startsWith('input:')) continue;
    final parsed = int.tryParse(input.id.substring('input:'.length));
    if (parsed != null && parsed > maxId) {
      maxId = parsed;
    }
  }
  return maxId;
}

/// Merges [incoming] inputs by `id` into [existing], returning an unmodifiable
/// list sorted by timestamp (or [existing] unchanged when nothing differs).
List<TicketInput> upsertInputList(
  List<TicketInput> existing,
  List<TicketInput> incoming,
) {
  if (incoming.isEmpty) return existing;
  final byId = <String, TicketInput>{
    for (final item in existing) item.id: item,
  };
  var changed = false;
  for (final item in incoming) {
    final prev = byId[item.id];
    if (prev != item) {
      byId[item.id] = item;
      changed = true;
    }
  }
  if (!changed) return existing;
  final merged = byId.values.toList()..sort((a, b) => a.at.compareTo(b.at));
  return List<TicketInput>.unmodifiable(merged);
}

/// Highest numeric `seq` present in [trace], or 0.
int traceCursorFor(List<TraceEntryView> trace) {
  var maxSeq = 0;
  for (final entry in trace) {
    if (entry.seq > maxSeq) {
      maxSeq = entry.seq;
    }
  }
  return maxSeq;
}

/// Merges [incoming] trace entries by `seq` into [existing], returning an
/// unmodifiable list sorted by `seq` (or [existing] unchanged when nothing differs).
List<TraceEntryView> upsertTraceList(
  List<TraceEntryView> existing,
  List<TraceEntryView> incoming, {
  bool replace = false,
}) {
  if (incoming.isEmpty && !replace) return existing;
  final base = replace ? const <TraceEntryView>[] : existing;
  final bySeq = <int, TraceEntryView>{for (final item in base) item.seq: item};
  for (final item in incoming) {
    bySeq[item.seq] = item;
  }
  final merged = bySeq.values.toList()..sort((a, b) => a.seq.compareTo(b.seq));
  if (existing.length == merged.length) {
    var same = true;
    for (var i = 0; i < existing.length; i++) {
      if (existing[i] != merged[i]) {
        same = false;
        break;
      }
    }
    if (same) return existing;
  }
  return List<TraceEntryView>.unmodifiable(merged);
}
