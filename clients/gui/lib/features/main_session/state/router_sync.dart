import '../../../core/models/hub_models.dart';
import '../../../data/repositories/ticket_repository.dart';
import '../../tickets/state/ticket_merge.dart';
import 'service_notice.dart';

/// Keeps the main session's router cards and per-ticket live activity in step
/// with the Hub.
///
/// Remembers, for this session, which ended tickets already had their one
/// final activity catch-up pull, so ended cards capture trailing steps once
/// and then stop polling. Call [reset] when the session changes and
/// [markLive] when a ticket is reopened.
class RouterSync {
  static const int defaultMaxConcurrency = 6;

  final int maxConcurrency;
  final Set<String> _finalActivityPolled = <String>{};
  final Map<String, int> _entryMessageCursors = <String, int>{};

  RouterSync({this.maxConcurrency = defaultMaxConcurrency}) {
    if (maxConcurrency <= 0) {
      throw ArgumentError.value(
        maxConcurrency,
        'maxConcurrency',
        'must be greater than 0',
      );
    }
  }

  /// Forgets all final-catch-up state and per-entry cursors (new connection or
  /// disconnect).
  void reset() {
    _finalActivityPolled.clear();
    _entryMessageCursors.clear();
  }

  /// A reopened ticket is working again and needs a fresh final catch-up.
  void markLive(String ticketId) => _finalActivityPolled.remove(ticketId);

  /// Drops cached per-entry message cursors for request IDs that are no longer
  /// present in [activeRequestIds].
  void pruneEntryCursors(Iterable<String> activeRequestIds) {
    final active = activeRequestIds is Set<String>
        ? activeRequestIds
        : activeRequestIds.toSet();
    _entryMessageCursors.removeWhere((id, _) => !active.contains(id));
  }

  /// Runs [task] over [items] with at most [maxConcurrency] in-flight futures
  /// and returns results in the original order of [items].
  Future<List<R>> _mapBounded<T, R>(
    List<T> items,
    Future<R> Function(T item) task,
  ) async {
    if (items.isEmpty) return const [];
    final results = List<R?>.filled(items.length, null);
    var nextIndex = 0;
    final workerCount = items.length < maxConcurrency
        ? items.length
        : maxConcurrency;

    Future<void> worker() async {
      while (true) {
        final index = nextIndex;
        if (index >= items.length) return;
        nextIndex = index + 1;
        results[index] = await task(items[index]);
      }
    }

    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
    return [for (final r in results) r as R];
  }

  /// Fetches incremental live activity for working tickets (and tickets that
  /// just transitioned out of `working` on this tick) appearing in the
  /// main-session `conversation` stream that weren't already polled this tick.
  Future<
    ({
      List<TicketSummary> tickets,
      Map<String, List<TicketActivity>> activities,
    })
  >
  pollConversationWorkingTickets(
    TicketRepository active,
    List<TicketSummary> tickets,
    List<ConversationItemView> conversationItems,
    Map<String, List<TicketActivity>> activities, {
    Set<String> alreadyPolledTicketIds = const {},
    Set<String> extraTicketIds = const {},
  }) async {
    if (conversationItems.isEmpty && extraTicketIds.isEmpty) {
      return (tickets: tickets, activities: activities);
    }
    final ticketsById = {for (final t in tickets) t.id: t};
    final candidateIds = <String>{};
    for (final item in conversationItems) {
      final tid = item.ticketId;
      if (tid == null || alreadyPolledTicketIds.contains(tid)) continue;
      if (ticketsById[tid]?.phase.isWorking == true) {
        candidateIds.add(tid);
      }
    }
    for (final tid in extraTicketIds) {
      if (!alreadyPolledTicketIds.contains(tid) &&
          ticketsById.containsKey(tid)) {
        candidateIds.add(tid);
      }
    }
    if (candidateIds.isEmpty) {
      return (tickets: tickets, activities: activities);
    }
    final orderedIds = candidateIds.toList(growable: false);
    final snapshots = await _mapBounded<String, TicketUpdatesSnapshot?>(
      orderedIds,
      (tid) async {
        try {
          return await active.updates(
            ref: tid,
            after: 0,
            activityAfter: activityCursorFor(activities, tid),
            waitMs: 0,
            includeMessages: false,
          );
        } catch (_) {
          return null;
        }
      },
    );
    var nextTickets = tickets;
    var nextActivities = activities;
    for (var i = 0; i < orderedIds.length; i++) {
      final snap = snapshots[i];
      if (snap == null) continue;
      final tid = orderedIds[i];
      if (snap.activity.isNotEmpty) {
        nextActivities = mergeTicketActivities(
          nextActivities,
          tid,
          snap.activity,
        );
      }
      final current = ticketsById[tid];
      final nextPhase = snap.phase ?? current?.phase;
      if (nextPhase?.isInactive == true) {
        _finalActivityPolled.add(tid);
      } else if (nextPhase?.isWorking == true) {
        _finalActivityPolled.remove(tid);
      }
      if (snap.phase != null &&
          current != null &&
          snap.phase != current.phase) {
        final updated = ticketWithPhase(
          current,
          snap.phase!,
          snap.endedReason,
          archivedReason: snap.archivedReason,
        );
        ticketsById[tid] = updated;
        nextTickets = [for (final x in nextTickets) x.id == tid ? updated : x];
      }
    }
    return (tickets: nextTickets, activities: nextActivities);
  }

  /// Fetches the current snapshot for the ask behind one router-history
  /// entry and rebuilds it: resolved ticket, newest reply (skipping a
  /// trailing "was closed" service notice so the result stays visible),
  /// live run activity, or the routing outcome. Also exposes the ticket's
  /// phase so callers can keep the tickets list fresh.
  Future<
    ({
      RouterChatEntry entry,
      TicketPhase? phase,
      String? endedReason,
      String? archivedReason,
      List<TicketActivity> activity,
      bool existsOnHub,
    })
  >
  _entryUpdate(
    TicketRepository active,
    RouterChatEntry item, {
    int? activityAfter = 0,
  }) async {
    try {
      final lastCursor = _entryMessageCursors[item.requestId] ?? 0;
      final snap = await active.updates(
        ref: item.triggerId ?? 'cli:ask:${item.requestId}',
        after: lastCursor,
        activityAfter: activityAfter,
        waitMs: 0,
      );
      var nextCursor = snap.cursor;
      if (snap.messages.isNotEmpty && snap.messages.last.id > nextCursor) {
        nextCursor = snap.messages.last.id;
      }
      if (nextCursor > lastCursor) {
        _entryMessageCursors[item.requestId] = nextCursor;
      }
      final resolvedId = snap.ticketId ?? item.ticketId;
      final existsOnHub =
          snap.ticketId != null ||
          (snap.outcome != null && snap.outcome != 'unknown');
      String? resolvedPreview =
          item.replyPreview != null &&
              !isAckOrServiceNotice(item.replyPreview!, resolvedId)
          ? item.replyPreview
          : null;
      for (var i = snap.messages.length - 1; i >= 0; i--) {
        final body = snap.messages[i].body;
        if (isAckOrServiceNotice(body, resolvedId)) {
          continue;
        }
        resolvedPreview = body;
        break;
      }
      final resolvedError =
          resolvedId != null ||
              snap.outcome == 'queued' ||
              snap.outcome == 'accepted' ||
              snap.outcome == 'unknown'
          ? null
          : (formatOutcomeError(snap, ticketId: resolvedId) ??
                item.outcomeError);
      return (
        entry: RouterChatEntry(
          requestId: item.requestId,
          triggerId: item.triggerId,
          text: item.text,
          scope: item.scope,
          disposition: (resolvedId == null && snap.outcome == 'handled_direct')
              ? 'handled_direct'
              : item.disposition,
          ticketId: resolvedId,
          replyToId: item.replyToId,
          replyPreview: resolvedPreview,
          outcomeError: resolvedError,
          at: item.at,
        ),
        phase: snap.phase,
        endedReason: snap.endedReason,
        archivedReason: snap.archivedReason,
        activity: snap.activity,
        existsOnHub: existsOnHub,
      );
    } catch (_) {
      return (
        entry: item,
        phase: null,
        endedReason: null,
        archivedReason: null,
        activity: const <TicketActivity>[],
        existsOnHub: true,
      );
    }
  }

  bool _isPendingSend(RouterChatEntry item) =>
      item.disposition == 'sending' ||
      (item.triggerId?.startsWith('pending:') ?? false);

  /// Drops cached Router cards whose trigger and ticket are absent from the Hub
  /// (for instance, after `hub.db` was reset), while preserving and refreshing
  /// cards that still belong to live/ended tickets on this Hub.
  Future<
    ({
      List<RouterChatEntry> history,
      List<TicketSummary> tickets,
      Map<String, List<TicketActivity>> activities,
      Set<String> polledTicketIds,
    })
  >
  reconcile(
    TicketRepository active,
    List<RouterChatEntry> stored,
    List<TicketSummary> tickets,
    Map<String, List<TicketActivity>> initialActivities,
  ) async {
    if (stored.isEmpty) {
      _entryMessageCursors.clear();
      return (
        history: const <RouterChatEntry>[],
        tickets: tickets,
        activities: initialActivities,
        polledTicketIds: const <String>{},
      );
    }
    var reconciledTickets = tickets;
    final ticketsById = {for (final t in tickets) t.id: t};
    final ticketIds = ticketsById.keys.toSet();
    final unverifiedTicketIds = <String>{};
    final missingStoredIds = <String>[];
    final seenMissingStored = <String>{};
    for (final item in stored) {
      if (_isPendingSend(item)) continue;
      final id = item.ticketId;
      if (id != null &&
          !ticketsById.containsKey(id) &&
          seenMissingStored.add(id)) {
        missingStoredIds.add(id);
      }
    }
    if (missingStoredIds.isNotEmpty) {
      try {
        final fetchedMissing = await active.tickets(
          ticketIds: missingStoredIds,
        );
        if (fetchedMissing.isNotEmpty) {
          final merged = List<TicketSummary>.of(reconciledTickets);
          for (final t in fetchedMissing) {
            final idx = merged.indexWhere((x) => x.id == t.id);
            if (idx >= 0) {
              merged[idx] = t;
            } else {
              merged.add(t);
            }
            ticketsById[t.id] = t;
            ticketIds.add(t.id);
          }
          reconciledTickets = merged;
        }
      } catch (_) {
        // Transient hydration failure: preserve unverified stored entries
        // (matching _entryUpdate's catch behavior) rather than pruning them or
        // aborting _onSynced.
        unverifiedTicketIds.addAll(missingStoredIds);
      }
    }
    final keepAsIs = <int>{};
    final toFetch = <({int index, RouterChatEntry item, int activityAfter})>[];
    for (var i = 0; i < stored.length; i++) {
      final item = stored[i];
      if (_isPendingSend(item)) {
        keepAsIs.add(i);
        continue;
      }
      if (item.ticketId == null && item.outcomeError != null) {
        continue;
      }
      if (item.ticketId != null &&
          !ticketIds.contains(item.ticketId) &&
          !unverifiedTicketIds.contains(item.ticketId)) {
        continue;
      }
      final inactive =
          item.ticketId != null &&
          item.replyPreview != null &&
          !isAckOrServiceNotice(item.replyPreview!, item.ticketId) &&
          (ticketsById[item.ticketId]?.phase.isInactive ?? false);
      final needsFinalCatchUp =
          inactive &&
          initialActivities.containsKey(item.ticketId) &&
          !_finalActivityPolled.contains(item.ticketId);
      if (inactive && !needsFinalCatchUp) {
        _finalActivityPolled.add(item.ticketId!);
        keepAsIs.add(i);
        continue;
      }
      toFetch.add((
        index: i,
        item: item,
        activityAfter: activityCursorFor(initialActivities, item.ticketId),
      ));
    }

    final fetchedResults = await _mapBounded(
      toFetch,
      (job) => _entryUpdate(active, job.item, activityAfter: job.activityAfter),
    );
    final fetchedByIndex = {
      for (var j = 0; j < toFetch.length; j++)
        toFetch[j].index: fetchedResults[j],
    };
    final missingResolvedIds = <String>[];
    final seenMissingResolved = <String>{};
    for (final r in fetchedResults) {
      final id = r.entry.ticketId;
      if (id != null &&
          !ticketsById.containsKey(id) &&
          seenMissingResolved.add(id)) {
        missingResolvedIds.add(id);
      }
    }
    if (missingResolvedIds.isNotEmpty) {
      try {
        final fetchedMissing = await active.tickets(
          ticketIds: missingResolvedIds,
        );
        if (fetchedMissing.isNotEmpty) {
          final merged = List<TicketSummary>.of(reconciledTickets);
          for (final t in fetchedMissing) {
            final idx = merged.indexWhere((x) => x.id == t.id);
            if (idx >= 0) {
              merged[idx] = t;
            } else {
              merged.add(t);
            }
            ticketsById[t.id] = t;
            ticketIds.add(t.id);
          }
          reconciledTickets = merged;
        }
        unverifiedTicketIds.removeAll(missingResolvedIds);
      } catch (_) {
        unverifiedTicketIds.addAll(missingResolvedIds);
      }
    }

    final out = <RouterChatEntry>[];
    var activities = initialActivities;
    final polledTicketIds = <String>{};
    for (var i = 0; i < stored.length; i++) {
      final item = stored[i];
      if (keepAsIs.contains(i)) {
        out.add(item);
        continue;
      }
      final r = fetchedByIndex[i];
      if (r == null) {
        continue;
      }
      if (!r.existsOnHub &&
          (item.ticketId == null ||
              (!ticketIds.contains(item.ticketId) &&
                  !unverifiedTicketIds.contains(item.ticketId)))) {
        continue;
      }
      if (r.entry.ticketId != null &&
          !ticketIds.contains(r.entry.ticketId) &&
          !unverifiedTicketIds.contains(r.entry.ticketId)) {
        continue;
      }
      if (r.entry.ticketId == null && r.entry.outcomeError != null) {
        continue;
      }
      final resolvedId = r.entry.ticketId;
      if (resolvedId != null) {
        polledTicketIds.add(resolvedId);
        if (r.activity.isNotEmpty) {
          activities = mergeTicketActivities(
            activities,
            resolvedId,
            r.activity,
          );
        }
        final resolvedPhase = r.phase ?? ticketsById[resolvedId]?.phase;
        if (resolvedPhase?.isInactive == true) {
          _finalActivityPolled.add(resolvedId);
        } else if (resolvedPhase?.isWorking == true) {
          _finalActivityPolled.remove(resolvedId);
        }
      }
      out.add(r.entry);
    }
    pruneEntryCursors({for (final item in out) item.requestId});
    return (
      history: out,
      tickets: reconciledTickets,
      activities: activities,
      polledTicketIds: polledTicketIds,
    );
  }

  /// Polls the Hub once for every router card that can still change: each
  /// live ticket pulls incremental activity (tool calls, interim progress) and
  /// its newest reply so the main session reflects worker progress in real
  /// time. Ended cards with a final reply are left alone after one last
  /// catch-up pull. Activity for [openTicketId] is skipped because the open
  /// ticket's own poll fetches it.
  Future<
    ({
      List<RouterChatEntry> history,
      List<TicketSummary> tickets,
      Map<String, List<TicketActivity>> activities,
      Set<String> polledTicketIds,
      bool changed,
      String? newError,
    })
  >
  pollHistory(
    TicketRepository active, {
    required List<RouterChatEntry> history,
    required List<TicketSummary> tickets,
    required Map<String, List<TicketActivity>> activities,
    required Map<String, TicketSummary> previousTicketsById,
    required String? openTicketId,
  }) async {
    var polledTickets = tickets;
    var ticketsById = {for (final t in polledTickets) t.id: t};
    var polledActivities = activities;
    final polledTicketIds = <String>{};
    var updatedHistory = history;
    var routerChanged = false;
    String? newError;

    // Router-history cards poll alongside the open ticket: each live ticket
    // pulls incremental activity (tool calls, interim progress) and its newest
    // reply so the main session reflects worker progress in real time.
    if (history.isNotEmpty) {
      final toFetch =
          <
            ({
              int index,
              RouterChatEntry item,
              bool skipActivityFetch,
              int? activityAfter,
            })
          >[];
      for (var i = 0; i < history.length; i++) {
        final item = history[i];
        if (_isPendingSend(item)) {
          continue;
        }
        if (item.ticketId == null && item.outcomeError != null) {
          continue;
        }
        final t = item.ticketId == null ? null : ticketsById[item.ticketId];
        final needsFinalCatchUp =
            item.ticketId != null &&
            (t?.phase.isInactive ?? false) &&
            !_finalActivityPolled.contains(item.ticketId!) &&
            (polledActivities.containsKey(item.ticketId!) ||
                (previousTicketsById[item.ticketId!]?.phase.isWorking ??
                    false));
        if ((t?.phase.isInactive ?? false) &&
            !needsFinalCatchUp &&
            item.replyPreview != null &&
            !isAckOrServiceNotice(item.replyPreview!, item.ticketId)) {
          continue;
        }
        final skipActivityFetch =
            openTicketId != null && item.ticketId == openTicketId;
        toFetch.add((
          index: i,
          item: item,
          skipActivityFetch: skipActivityFetch,
          activityAfter: skipActivityFetch
              ? null
              : activityCursorFor(polledActivities, item.ticketId),
        ));
      }

      final fetchedResults = await _mapBounded(
        toFetch,
        (job) =>
            _entryUpdate(active, job.item, activityAfter: job.activityAfter),
      );
      final fetchedByIndex = {
        for (var j = 0; j < toFetch.length; j++)
          toFetch[j].index: (
            skipActivityFetch: toFetch[j].skipActivityFetch,
            result: fetchedResults[j],
          ),
      };

      final missingIds = <String>[];
      final seenMissing = <String>{};
      for (final r in fetchedResults) {
        final resolvedId = r.entry.ticketId;
        if (resolvedId != null &&
            !ticketsById.containsKey(resolvedId) &&
            seenMissing.add(resolvedId)) {
          missingIds.add(resolvedId);
        }
      }
      if (missingIds.isNotEmpty) {
        try {
          final fetchedMissing = await active.tickets(ticketIds: missingIds);
          if (fetchedMissing.isNotEmpty) {
            final merged = List<TicketSummary>.of(polledTickets);
            final nextById = Map<String, TicketSummary>.of(ticketsById);
            for (final t in fetchedMissing) {
              final existingIdx = merged.indexWhere((x) => x.id == t.id);
              if (existingIdx >= 0) {
                merged[existingIdx] = t;
              } else {
                merged.add(t);
              }
              nextById[t.id] = t;
            }
            polledTickets = merged;
            ticketsById = nextById;
          }
        } catch (_) {
          // Transient hydration failure: keep existing polledTickets rather
          // than throwing unhandled out of _onPolled.
        }
      }

      final nextHistory = <RouterChatEntry>[];
      for (var i = 0; i < history.length; i++) {
        final item = history[i];
        final fetched = fetchedByIndex[i];
        if (fetched == null) {
          nextHistory.add(item);
          continue;
        }
        final r = fetched.result;
        final skipActivityFetch = fetched.skipActivityFetch;
        if (r.entry != item) routerChanged = true;
        if (item.outcomeError == null && r.entry.outcomeError != null) {
          newError = r.entry.outcomeError;
        }
        nextHistory.add(r.entry);
        final resolvedId = r.entry.ticketId;
        if (resolvedId != null) {
          if (!skipActivityFetch) {
            polledTicketIds.add(resolvedId);
            if (r.activity.isNotEmpty) {
              polledActivities = mergeTicketActivities(
                polledActivities,
                resolvedId,
                r.activity,
              );
            }
          }
          final current = ticketsById[resolvedId];
          final nextPhase = r.phase ?? current?.phase;
          if (!skipActivityFetch) {
            if (nextPhase?.isInactive == true) {
              _finalActivityPolled.add(resolvedId);
            } else if (nextPhase?.isWorking == true) {
              _finalActivityPolled.remove(resolvedId);
            }
          }
          if (r.phase != null && current != null && r.phase != current.phase) {
            final updated = ticketWithPhase(
              current,
              r.phase!,
              r.endedReason,
              archivedReason: r.archivedReason,
            );
            ticketsById[resolvedId] = updated;
            polledTickets = [
              for (final x in polledTickets) x.id == resolvedId ? updated : x,
            ];
          }
        }
      }
      updatedHistory = nextHistory;
    }

    pruneEntryCursors({for (final item in updatedHistory) item.requestId});
    return (
      history: updatedHistory,
      tickets: polledTickets,
      activities: polledActivities,
      polledTicketIds: polledTicketIds,
      changed: routerChanged,
      newError: newError,
    );
  }
}
