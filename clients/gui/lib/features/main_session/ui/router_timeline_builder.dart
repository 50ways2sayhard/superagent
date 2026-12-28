import '../../../core/models/hub_models.dart';
import '../state/service_notice.dart';
import '../../conversation/state/conversation_timeline.dart';

/// Window parameters needed to slice a ticket's live activity stream for a
/// single timeline card or bubble without rebuilding the entire timeline plan.
class ActivityTurnWindow {
  final String ticketId;
  final int? turnStartAt;
  final int? replyAt;

  const ActivityTurnWindow({
    required this.ticketId,
    this.turnStartAt,
    this.replyAt,
  });
}

/// Quote metadata attached to a timeline bubble or history card.
class TimelineQuote {
  final String? author;
  final String preview;
  final String? jumpTargetId;

  const TimelineQuote({this.author, required this.preview, this.jumpTargetId});
}

/// One projected item on the Router conversation timeline, ordered by
/// [sortId] then [tieSeq].
sealed class RouterTimelineEntry {
  final int sortId;
  final int tieSeq;

  const RouterTimelineEntry({required this.sortId, required this.tieSeq});
}

/// Projected `person`, `role`, or `router` bubble in the conversation stream.
final class ConversationTimelineEntry extends RouterTimelineEntry {
  final ConversationItemView item;
  final String speakerName;
  final String? replyTicketId;
  final String? bubbleTicketId;
  final TicketSummary? matchedTicket;
  final TimelineQuote? quote;
  final String? claimedRole;
  final bool defaultFork;
  final bool showWorkingReplyCard;
  final List<TicketActivity> workingCardActivities;
  final ActivityTurnWindow? workingCardActivityWindow;
  final bool showCloseButton;
  final bool showArchiveButton;
  final List<TicketActivity> roleTurnActivities;
  final ActivityTurnWindow? roleTurnActivityWindow;
  final bool roleProgressLive;

  /// The item carries a plan card/notice that a newer card for the same plan
  /// has replaced: it renders as history (status as emitted, no actions).
  final bool isSupersededPlanCard;
  final bool hasPersonTurnOnTicket;

  const ConversationTimelineEntry({
    required super.sortId,
    required super.tieSeq,
    required this.item,
    required this.speakerName,
    required this.replyTicketId,
    required this.bubbleTicketId,
    required this.matchedTicket,
    required this.quote,
    required this.claimedRole,
    required this.defaultFork,
    required this.showWorkingReplyCard,
    required this.workingCardActivities,
    this.workingCardActivityWindow,
    required this.showCloseButton,
    required this.showArchiveButton,
    required this.roleTurnActivities,
    this.roleTurnActivityWindow,
    required this.roleProgressLive,
    this.isSupersededPlanCard = false,
    this.hasPersonTurnOnTicket = false,
  });
}

/// Projected active `RouterChatEntry` card paired with its matched person turn
/// and role replies.
final class RouterHistoryTimelineEntry extends RouterTimelineEntry {
  final RouterChatEntry entry;
  final ConversationItemView? entryPerson;
  final List<ConversationItemView> turnRoleItems;
  final List<TicketActivity> activities;
  final ActivityTurnWindow? activityWindow;
  final bool supersededByLaterTurn;
  final bool isLatestTaskTurn;
  final TimelineQuote? userQuote;
  final int? latestRoleId;
  final bool defaultFork;

  /// The turn's plan card/notice was replaced by a newer card for the same plan.
  final bool isSupersededPlanCard;

  const RouterHistoryTimelineEntry({
    required super.sortId,
    required super.tieSeq,
    required this.entry,
    required this.entryPerson,
    required this.turnRoleItems,
    required this.activities,
    this.activityWindow,
    required this.supersededByLaterTurn,
    required this.isLatestTaskTurn,
    required this.userQuote,
    required this.latestRoleId,
    required this.defaultFork,
    this.isSupersededPlanCard = false,
  });
}

/// Display state of a [QuietFoldTimelineEntry] in the Main Session timeline.
enum QuietFoldKind { collapsed, expandedHeader, expandedFooter }

/// Collapsed pill or expanded header/footer boundary for a contiguous run of
/// quiet/background timeline entries when Main Session Quiet Mode is enabled.
final class QuietFoldTimelineEntry extends RouterTimelineEntry {
  final String foldId;
  final List<ConversationTimelineEntry> entries;
  final QuietFoldKind kind;

  QuietFoldTimelineEntry({
    required this.foldId,
    required this.entries,
    this.kind = QuietFoldKind.collapsed,
  }) : assert(entries.isNotEmpty),
       super(
         sortId: kind == QuietFoldKind.expandedHeader
             ? entries.first.sortId
             : entries.last.sortId,
         tieSeq: kind == QuietFoldKind.expandedHeader
             ? entries.first.tieSeq
             : entries.last.tieSeq,
       );

  bool get isCollapsed => kind == QuietFoldKind.collapsed;

  bool get isExpanded => kind != QuietFoldKind.collapsed;

  bool containsTarget(String targetId) =>
      entries.any((e) => 'conv:${e.item.id}' == targetId);
}

/// Collision-free monotonic sort key for [LazyConversationList] height caching
/// (`_measuredExtents`) and pagination anchor splitting, keeping expanded fold
/// headers/footers distinct from the conversation bubbles they wrap.
int routerTimelineSortKey(RouterTimelineEntry entry) => switch (entry) {
  QuietFoldTimelineEntry(kind: QuietFoldKind.expandedHeader) =>
    entry.sortId * 4,
  ConversationTimelineEntry() => entry.sortId * 4 + 1,
  QuietFoldTimelineEntry(kind: QuietFoldKind.collapsed) ||
  QuietFoldTimelineEntry(
    kind: QuietFoldKind.expandedFooter,
  ) => entry.sortId * 4 + 2,
  RouterHistoryTimelineEntry() => entry.sortId * 4 + 3,
};

bool _isDirectReplyToPerson(ConversationTimelineEntry entry) {
  final item = entry.item;
  // Hub explicitly records `originMeta.answersTo` whenever a reply answers a
  // person prompt (whether sent from Main Session or inside the ticket pane).
  if (item.originMeta?.answersTo != null || entry.quote != null) {
    return true;
  }
  final isPlanStep =
      entry.matchedTicket?.planStepId != null ||
      item.originMeta?.stepKey != null ||
      item.taskCard?.stepKey != null;
  if (isPlanStep) return false;
  final source = entry.matchedTicket?.source;
  if (source == 'gui' || source == 'cli') {
    return true;
  }
  return entry.hasPersonTurnOnTicket;
}

bool isQuietCollapsibleTimelineEntry(
  RouterTimelineEntry entry, {
  required bool needsAttention,
}) {
  if (entry is! ConversationTimelineEntry) return false;
  if (needsAttention) return false;
  final item = entry.item;
  if (item.isPerson) return false;
  if (item.questionCard != null || item.allProposalCards.isNotEmpty) {
    return false;
  }
  if (item.status == 'failed' ||
      item.status == 'blocked' ||
      item.status == 'waiting') {
    return false;
  }
  final origin = item.effectiveOrigin;
  if (origin == ConversationOrigin.direct) return false;
  if (entry.isSupersededPlanCard) return true;
  if (item.planCard != null || item.planNotice != null) return false;
  if (origin == ConversationOrigin.childReport ||
      origin == ConversationOrigin.system) {
    return true;
  }
  if (origin == ConversationOrigin.forwarded) {
    if (_isDirectReplyToPerson(entry)) return false;
    return (entry.matchedTicket?.phase.isInactive ?? false) ||
        item.status == 'ready';
  }
  return false;
}

/// Folds contiguous runs of `>= 2` quiet/background entries into a single
/// [QuietFoldTimelineEntry] (or an expanded header + items + footer slice when
/// [expandedFoldIds] contains the fold id), leaving single quiet entries
/// unfolded.
List<RouterTimelineEntry> foldQuietTimelineEntries(
  List<RouterTimelineEntry> entries, {
  required bool Function(RouterTimelineEntry entry) needsAttention,
  Set<String> expandedFoldIds = const {},
}) {
  final out = <RouterTimelineEntry>[];
  var run = <ConversationTimelineEntry>[];

  void flushRun() {
    if (run.isEmpty) return;
    if (run.length == 1) {
      out.add(run.first);
    } else {
      final foldId = 'fold:${run.first.item.id}:${run.last.item.id}';
      final snapshot = List<ConversationTimelineEntry>.unmodifiable(run);
      if (expandedFoldIds.contains(foldId)) {
        out
          ..add(
            QuietFoldTimelineEntry(
              foldId: foldId,
              entries: snapshot,
              kind: QuietFoldKind.expandedHeader,
            ),
          )
          ..addAll(snapshot)
          ..add(
            QuietFoldTimelineEntry(
              foldId: foldId,
              entries: snapshot,
              kind: QuietFoldKind.expandedFooter,
            ),
          );
      } else {
        out.add(QuietFoldTimelineEntry(foldId: foldId, entries: snapshot));
      }
    }
    run = <ConversationTimelineEntry>[];
  }

  for (final entry in entries) {
    if (isQuietCollapsibleTimelineEntry(
      entry,
      needsAttention: needsAttention(entry),
    )) {
      run.add(entry as ConversationTimelineEntry);
    } else {
      flushRun();
      out.add(entry);
    }
  }
  flushRun();
  return out;
}

/// Full pure projection of the Router stage timeline.
class RouterTimelinePlan {
  final List<RouterChatEntry> activeHistory;
  final List<RouterTimelineEntry> entries;

  /// Ticket IDs whose activities are rendered by at least one entry in this
  /// timeline plan. Activity updates for tickets outside this set cannot affect
  /// the projected timeline.
  final Set<String> referencedTicketIds;

  const RouterTimelinePlan({
    required this.activeHistory,
    required this.entries,
    this.referencedTicketIds = const {},
  });

  bool get isEmpty => activeHistory.isEmpty && entries.isEmpty;
}

/// Projects raw tickets, `routerHistory`, `conversationItems`, and cached
/// activities into a chronologically sorted list of timeline entries, keeping
/// inactive (`ended` or `archived`) session cards hidden while preserving
/// permanent conversation bubbles, ticket ownership resolution, follow-up
/// ticket adoption, Fork/Reopen defaults, and action-button anchoring.
RouterTimelinePlan buildRouterTimelinePlan({
  required List<TicketSummary> tickets,
  required List<RouterChatEntry> routerHistory,
  required List<ConversationItemView> conversationItems,
  required Map<String, List<TicketActivity>> activitiesByTicket,
}) {
  final ticketsById = <String, TicketSummary>{};
  final inactiveIds = <String>{};
  for (final t in tickets) {
    ticketsById.putIfAbsent(t.id, () => t);
    if (t.phase.isInactive) {
      inactiveIds.add(t.id);
    }
  }
  final activeHistory = routerHistory
      .where(
        (item) => item.ticketId == null || !inactiveIds.contains(item.ticketId),
      )
      .toList();

  final personMatcher = ConversationPersonMatcher(conversationItems);
  final claimedPersonIds = <int>{};
  final matchedEntries =
      <
        ({RouterChatEntry entry, int index, ConversationItemView? entryPerson})
      >[];
  for (var i = 0; i < activeHistory.length; i++) {
    final entry = activeHistory[i];
    final entryPerson = personMatcher.match(entry, claimedPersonIds);
    matchedEntries.add((entry: entry, index: i, entryPerson: entryPerson));
  }

  final resolvedPersonTicketIds = <int, String>{
    for (final c in conversationItems)
      if (c.isPerson && c.ticketId != null) c.id: c.ticketId!,
    for (final m in matchedEntries)
      if (m.entryPerson != null && m.entry.ticketId != null)
        m.entryPerson!.id: m.entry.ticketId!,
  };
  final claimedForInactiveResolution = <int>{...claimedPersonIds};
  for (final entry in routerHistory) {
    if (entry.ticketId == null || !inactiveIds.contains(entry.ticketId)) {
      continue;
    }
    final matched = personMatcher.match(entry, claimedForInactiveResolution);
    if (matched != null) {
      resolvedPersonTicketIds.putIfAbsent(matched.id, () => entry.ticketId!);
    }
  }

  final index = ConversationTimelineIndex(
    conversation: conversationItems,
    resolvedPersonTicketIds: resolvedPersonTicketIds,
    claimedPersonIds: claimedPersonIds,
  );

  final hiddenPersonIds = <int>{};
  final hiddenRoleIds = <int>{};
  var minConvId = 0;
  var maxConvId = 0;
  int? earliestLoadedAt;
  int? latestLoadedAt;
  if (conversationItems.isNotEmpty) {
    final first = conversationItems.first;
    minConvId = first.id;
    maxConvId = first.id;
    earliestLoadedAt = first.at;
    latestLoadedAt = first.at;
    for (var i = 1; i < conversationItems.length; i++) {
      final c = conversationItems[i];
      if (c.id < minConvId) minConvId = c.id;
      if (c.id > maxConvId) maxConvId = c.id;
      if (c.at < earliestLoadedAt!) earliestLoadedAt = c.at;
      if (c.at > latestLoadedAt!) latestLoadedAt = c.at;
    }
  }

  // Lazy sorted (at, id) + prefix-max-id index for O(log N) timestamp
  // anchoring of unmatched history entries falling within the loaded window.
  List<({int at, int id})>? convByAt;
  List<int>? prefixMaxIdByAt;
  int? anchorIdForTimestamp(int entryAt) {
    if (convByAt == null) {
      var sorted = true;
      final pairs = <({int at, int id})>[];
      for (var i = 0; i < conversationItems.length; i++) {
        final c = conversationItems[i];
        if (i > 0 && c.at < conversationItems[i - 1].at) {
          sorted = false;
        }
        pairs.add((at: c.at, id: c.id));
      }
      if (!sorted) {
        pairs.sort((a, b) => a.at.compareTo(b.at));
      }
      final prefix = List<int>.filled(pairs.length, 0);
      var runningMax = pairs.first.id;
      for (var i = 0; i < pairs.length; i++) {
        final id = pairs[i].id;
        if (id > runningMax) runningMax = id;
        prefix[i] = runningMax;
      }
      convByAt = pairs;
      prefixMaxIdByAt = prefix;
    }
    final pairs = convByAt!;
    var lo = 0;
    var hi = pairs.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (pairs[mid].at <= entryAt) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final idx = lo - 1;
    return idx >= 0 ? prefixMaxIdByAt![idx] : null;
  }

  final hiddenUnmatchedRoleTickets = <String>{};
  final historyWithTurns =
      <
        ({
          RouterChatEntry entry,
          int index,
          ConversationItemView? entryPerson,
          List<ConversationItemView> turnRoleItems,
          int sortId,
        })
      >[];
  for (final m in matchedEntries) {
    final turnRoles = index.turnRoleItemsFor(m.entry, m.entryPerson);
    if (m.entryPerson != null) {
      hiddenPersonIds.add(m.entryPerson!.id);
      for (final r in turnRoles) {
        hiddenRoleIds.add(r.id);
      }
    } else if (turnRoles.isNotEmpty &&
        m.entry.ticketId != null &&
        hiddenUnmatchedRoleTickets.add(m.entry.ticketId!)) {
      for (final r in turnRoles) {
        hiddenRoleIds.add(r.id);
      }
    }
    int sortId;
    if (m.entryPerson != null) {
      sortId = m.entryPerson!.id;
    } else if (turnRoles.isNotEmpty) {
      sortId = turnRoles.first.id;
    } else if (conversationItems.isNotEmpty) {
      final entryAt = m.entry.at;
      if (entryAt == null) {
        if (m.entry.outcomeError != null) {
          sortId = minConvId - (activeHistory.length - m.index);
        } else {
          sortId = maxConvId + 1 + m.index;
        }
      } else if (entryAt < earliestLoadedAt!) {
        sortId = minConvId - (activeHistory.length - m.index);
      } else if (entryAt < latestLoadedAt!) {
        final anchorId = anchorIdForTimestamp(entryAt);
        sortId = anchorId ?? (minConvId - (activeHistory.length - m.index));
      } else {
        sortId = maxConvId + 1 + m.index;
      }
    } else {
      sortId = maxConvId + 1 + m.index;
    }
    historyWithTurns.add((
      entry: m.entry,
      index: m.index,
      entryPerson: m.entryPerson,
      turnRoleItems: turnRoles,
      sortId: sortId,
    ));
  }

  final visibleConversation = conversationItems.where((item) {
    if (isAckOrServiceNotice(item.text, item.ticketId)) {
      return false;
    }
    if (item.isPerson && item.to != null && item.to != 'main') {
      return false;
    }
    if (item.isPerson && hiddenPersonIds.contains(item.id)) {
      return false;
    }
    if (item.isRole && hiddenRoleIds.contains(item.id)) {
      return false;
    }
    if (index.isDuplicateRouterItem(item)) {
      return false;
    }
    return true;
  }).toList();

  // Only the newest plan card per plan is live and actionable: the Hub
  // re-hydrates every card's status from the current plan, so an earlier
  // "submit for approval" card would otherwise show the same badge and
  // buttons as the latest acceptance card. Earlier cards render as history.
  final latestPlanCardIdByPlan = <int, int>{};
  void notePlanCard(ConversationItemView item) {
    final planId = item.planCard?.planId ?? item.planNotice?.planId;
    if (planId == null || planId <= 0) return;
    final current = latestPlanCardIdByPlan[planId];
    if (current == null || item.id > current) {
      latestPlanCardIdByPlan[planId] = item.id;
    }
  }

  for (final v in visibleConversation) {
    notePlanCard(v);
  }
  for (final m in historyWithTurns) {
    if (m.turnRoleItems.isNotEmpty) notePlanCard(m.turnRoleItems.last);
  }
  bool isSupersededPlanCard(ConversationItemView item) {
    final planId = item.planCard?.planId ?? item.planNotice?.planId;
    return planId != null &&
        planId > 0 &&
        latestPlanCardIdByPlan[planId] != item.id;
  }

  final convTargetsById =
      <int, ({String jumpId, String author, String preview})>{};
  for (final v in visibleConversation) {
    convTargetsById[v.id] = (
      jumpId: 'conv:${v.id}',
      author: v.isRole
          ? (v.role ?? v.author)
          : (v.isRouter ? 'SuperAgent' : v.author),
      preview: v.text,
    );
  }
  for (final m in historyWithTurns) {
    if (m.entryPerson != null) {
      convTargetsById[m.entryPerson!.id] = (
        jumpId: 'routerHistory:${m.entry.requestId}',
        author: m.entryPerson!.author,
        preview: m.entryPerson!.text,
      );
    }
    for (final r in m.turnRoleItems) {
      convTargetsById[r.id] = (
        jumpId: 'routerReply:${m.entry.requestId}',
        author: r.role ?? r.author,
        preview: r.text,
      );
    }
  }

  bool shouldDefaultFork(int? convId, String? ticketId) =>
      index.shouldDefaultFork(convId, ticketId, ticketsById);

  // The task "结束" affordance lives on the latest turn of each ticket only:
  // earlier turns drop it once a follow-up lands. Positive marks are person
  // conversation ids; a negative -(index + 1) marks a history turn whose ask
  // hasn't matched a person bubble yet (e.g. mid-flight with no person item).
  //
  // A follow-up person item isn't always tagged with its ticket (the Hub can
  // leave ticketId unresolved), so it first adopts the ticket of the item it
  // quotes (replyToId), else the ticket of the nearest preceding role/router
  // item — the thread it's replying in — matching originPersonForRole's
  // adjacency rule.
  final ticketIdByConvId = <int, String>{
    for (final c in conversationItems)
      if (c.ticketId != null) c.id: c.ticketId!,
  };
  String? convTicketId(ConversationItemView item) =>
      item.ticketId ?? resolvedPersonTicketIds[item.id];
  final adoptedTicketIds = <int, String>{};
  String? lastSeenTicketId;
  for (final c in conversationItems) {
    final own = convTicketId(c);
    if (own != null) {
      lastSeenTicketId = own;
      continue;
    }
    if (!c.isPerson) continue;
    var adopted = c.replyToId != null ? ticketIdByConvId[c.replyToId!] : null;
    adopted ??= lastSeenTicketId;
    if (adopted != null) {
      adoptedTicketIds[c.id] = adopted;
      lastSeenTicketId = adopted;
    }
  }
  final latestTurnMarkByTicket = <String, int>{};
  final personItemsByTicket = <String, List<ConversationItemView>>{};
  final unclaimedPersonsByTicket = <String, List<ConversationItemView>>{};
  final unclaimedPersonsMonotonic = <String, bool>{};
  final maxPersonIdByTicket = <String, int>{};
  final maxUnclaimedPersonIdByTicket = <String, int>{};
  for (final c in conversationItems) {
    if (!c.isPerson) continue;
    final tid = convTicketId(c) ?? adoptedTicketIds[c.id];
    if (tid == null) continue;
    final cur = latestTurnMarkByTicket[tid];
    if (cur == null || c.id > cur) {
      latestTurnMarkByTicket[tid] = c.id;
    }
    (personItemsByTicket[tid] ??= []).add(c);
    final curMax = maxPersonIdByTicket[tid];
    if (curMax == null || c.id > curMax) {
      maxPersonIdByTicket[tid] = c.id;
    }
    if (!claimedPersonIds.contains(c.id)) {
      final list = unclaimedPersonsByTicket[tid] ??= [];
      if (list.isNotEmpty && c.id < list.last.id) {
        unclaimedPersonsMonotonic[tid] = false;
      }
      list.add(c);
      final curUnclaimedMax = maxUnclaimedPersonIdByTicket[tid];
      if (curUnclaimedMax == null || c.id > curUnclaimedMax) {
        maxUnclaimedPersonIdByTicket[tid] = c.id;
      }
    }
  }
  for (final m in historyWithTurns) {
    final tid = m.entry.ticketId;
    if (tid == null || m.entryPerson != null) continue;
    final cur = latestTurnMarkByTicket[tid];
    if (cur == null || cur < 0) {
      latestTurnMarkByTicket[tid] = -(m.index + 1);
    }
  }
  // The 结束 button anchors on the ticket's latest visible message overall —
  // when the newest turn's reply is a plain conversation bubble (rather than
  // a history card), the button lands there.
  final latestConvIdByTicket = <String, int>{};
  for (final c in visibleConversation) {
    final tid = convTicketId(c) ?? adoptedTicketIds[c.id];
    if (tid == null) continue;
    final cur = latestConvIdByTicket[tid];
    if (cur == null || c.id > cur) {
      latestConvIdByTicket[tid] = c.id;
    }
  }

  final roleItemsByOriginPersonId = index.roleItemsByOriginPersonId;

  // Cache per-ticket sortedness of activities so chronological lists slice in
  // O(log A + |slice|) via binary search while preserving exact fallback order
  // if unsorted.
  final activitiesSortedByTicket = <String, bool>{};
  List<TicketActivity> sliceActivities(
    String ticketId,
    List<TicketActivity> all, {
    required int? turnStartAt,
    required int? replyAt,
  }) {
    if (all.isEmpty) return const [];
    if (turnStartAt == null && replyAt == null) return all;
    final isSorted = activitiesSortedByTicket.putIfAbsent(ticketId, () {
      for (var i = 1; i < all.length; i++) {
        if (all[i].at < all[i - 1].at) return false;
      }
      return true;
    });
    if (!isSorted) {
      return activitiesForTurn(all, turnStartAt: turnStartAt, replyAt: replyAt);
    }
    var start = 0;
    if (turnStartAt != null) {
      var lo = 0;
      var hi = all.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (all[mid].at < turnStartAt) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      start = lo;
    }
    var end = all.length;
    if (replyAt != null) {
      var lo = start;
      var hi = all.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (all[mid].at <= replyAt) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      end = lo;
    }
    if (start >= end) return const [];
    return all.sublist(start, end);
  }

  ActivityTurnWindow? turnActivityWindowFor(
    String? ticketId,
    ConversationItemView? originPerson, {
    ConversationItemView? replyItem,
    int? afterRoleId,
  }) {
    if (ticketId == null) return null;
    if (originPerson != null) {
      // The turn ends where the session replied, never at the next ask: a
      // person can ask again while the reply is still streaming, and the steps
      // in between belong to the turn that produced the reply.
      return ActivityTurnWindow(
        ticketId: ticketId,
        turnStartAt: originPerson.at,
        replyAt: replyItem?.at,
      );
    }
    int? effectiveReplyAt = replyItem?.at;
    if (effectiveReplyAt == null) {
      final minId = afterRoleId ?? 0;
      final unclaimed =
          unclaimedPersonsByTicket[ticketId] ?? const <ConversationItemView>[];
      if (unclaimed.isNotEmpty) {
        if (unclaimedPersonsMonotonic[ticketId] != false) {
          var lo = 0;
          var hi = unclaimed.length;
          while (lo < hi) {
            final mid = (lo + hi) >> 1;
            if (unclaimed[mid].id <= minId) {
              lo = mid + 1;
            } else {
              hi = mid;
            }
          }
          if (lo < unclaimed.length) {
            effectiveReplyAt = unclaimed[lo].at;
          }
        } else {
          for (final p in unclaimed) {
            if (p.id > minId) {
              effectiveReplyAt = p.at;
              break;
            }
          }
        }
      }
    }
    return ActivityTurnWindow(
      ticketId: ticketId,
      turnStartAt: null,
      replyAt: effectiveReplyAt,
    );
  }

  List<TicketActivity> turnActivitiesForWindow(ActivityTurnWindow? window) {
    if (window == null) return const [];
    final all = activitiesByTicket[window.ticketId] ?? const <TicketActivity>[];
    if (all.isEmpty) return const [];
    return sliceActivities(
      window.ticketId,
      all,
      turnStartAt: window.turnStartAt,
      replyAt: window.replyAt,
    );
  }

  final referencedTicketIds = <String>{};

  final timelineEntries =
      <RouterTimelineEntry>[
        for (final item in visibleConversation)
          () {
            final isStandalonePlanPush =
                item.planNotice != null ||
                (item.ticketId == null && item.planId != null);
            final roleOrigin = item.isRole && !isStandalonePlanPush
                ? index.originPersonForRoleItem(item)
                : null;
            final personQuoteTarget = item.isPerson && item.replyToId != null
                ? convTargetsById[item.replyToId!]
                : null;
            // A role reply quotes what the hub recorded it answers. It is never derived from the
            // surrounding rows: the nearest person message belongs to another ticket once two
            // tickets interleave, and is absent entirely when the answered message was sent from
            // the ticket pane (`to = <ticketId>`) and so never entered this stream.
            final answersTo = item.isPerson ? null : item.originMeta?.answersTo;
            final quoteAuthor = item.isPerson
                ? personQuoteTarget?.author
                : answersTo?.author;
            final quotePreview = item.isPerson
                ? personQuoteTarget?.preview
                : answersTo?.preview;
            final quoteJumpId = item.isPerson
                ? personQuoteTarget?.jumpId
                : (answersTo != null
                      ? convTargetsById[answersTo.id]?.jumpId
                      : null);
            final quote = (quotePreview != null && quotePreview.isNotEmpty)
                ? TimelineQuote(
                    author: quoteAuthor,
                    preview: quotePreview,
                    jumpTargetId: quoteJumpId,
                  )
                : null;
            final claimedRole = item.isPerson
                ? index.claimedRoleFor(item, ticketsById)
                : null;
            final replyTicketId =
                item.ticketId ??
                (item.isPerson ? resolvedPersonTicketIds[item.id] : null);
            final speakerName = item.isRole
                ? (item.role ?? item.author)
                : (item.isRouter ? 'SuperAgent' : item.author);
            final bubbleTicketId = replyTicketId ?? adoptedTicketIds[item.id];
            final matchedTicket = bubbleTicketId == null
                ? null
                : ticketsById[bubbleTicketId];
            final personsForTicket = bubbleTicketId == null
                ? const <ConversationItemView>[]
                : (personItemsByTicket[bubbleTicketId] ??
                      const <ConversationItemView>[]);

            final showWorkingReplyCard =
                item.isPerson &&
                matchedTicket != null &&
                (matchedTicket.phase.isWorking || matchedTicket.isRetrying) &&
                (personsForTicket.isEmpty ||
                    personsForTicket.last.id == item.id) &&
                (roleItemsByOriginPersonId[item.id] ??
                        const <ConversationItemView>[])
                    .isEmpty;

            final isLatestMessageOfTicket =
                bubbleTicketId != null &&
                latestConvIdByTicket[bubbleTicketId] == item.id;
            final latestTurnMark = bubbleTicketId == null
                ? null
                : latestTurnMarkByTicket[bubbleTicketId];
            final belongsToLatestTurn =
                latestTurnMark != null &&
                (item.isPerson
                    ? latestTurnMark == item.id
                    : latestTurnMark == roleOrigin?.id);
            final showCloseButton =
                isLatestMessageOfTicket &&
                belongsToLatestTurn &&
                matchedTicket != null &&
                !matchedTicket.phase.isInactive &&
                !showWorkingReplyCard;
            final showArchiveButton =
                isLatestMessageOfTicket &&
                belongsToLatestTurn &&
                matchedTicket != null &&
                matchedTicket.phase.canArchive &&
                !showWorkingReplyCard;

            final roleTurnRoles = item.isRole && roleOrigin != null
                ? (roleItemsByOriginPersonId[roleOrigin.id] ??
                      const <ConversationItemView>[])
                : const <ConversationItemView>[];
            final isLastRoleOfTurn =
                item.isRole &&
                (roleTurnRoles.isEmpty || roleTurnRoles.last.id == item.id);
            final maxPersonId = bubbleTicketId == null
                ? null
                : maxPersonIdByTicket[bubbleTicketId];
            final hasLaterPersonOnTicket =
                roleOrigin != null &&
                maxPersonId != null &&
                maxPersonId > roleOrigin.id;
            final roleProgressLive =
                isLastRoleOfTurn &&
                (matchedTicket?.phase.isWorking ?? false) &&
                !hasLaterPersonOnTicket;
            final roleTurnActivityWindow =
                isLastRoleOfTurn && item.ticketId != null
                ? turnActivityWindowFor(
                    item.ticketId,
                    roleOrigin,
                    replyItem: item,
                  )
                : null;
            if (roleTurnActivityWindow != null) {
              referencedTicketIds.add(roleTurnActivityWindow.ticketId);
            }
            final roleTurnActivities = turnActivitiesForWindow(
              roleTurnActivityWindow,
            );
            final workingCardActivityWindow = showWorkingReplyCard
                ? turnActivityWindowFor(matchedTicket.id, item)
                : null;
            if (workingCardActivityWindow != null) {
              referencedTicketIds.add(workingCardActivityWindow.ticketId);
            }

            return ConversationTimelineEntry(
              sortId: item.id,
              tieSeq: 0,
              item: item,
              speakerName: speakerName,
              replyTicketId: replyTicketId,
              bubbleTicketId: bubbleTicketId,
              matchedTicket: matchedTicket,
              quote: quote,
              claimedRole: claimedRole,
              defaultFork: shouldDefaultFork(item.id, replyTicketId),
              showWorkingReplyCard: showWorkingReplyCard,
              workingCardActivities: turnActivitiesForWindow(
                workingCardActivityWindow,
              ),
              workingCardActivityWindow: workingCardActivityWindow,
              showCloseButton: showCloseButton,
              showArchiveButton: showArchiveButton,
              roleTurnActivities: roleTurnActivities,
              roleTurnActivityWindow: roleTurnActivityWindow,
              roleProgressLive: roleProgressLive,
              isSupersededPlanCard: isSupersededPlanCard(item),
              hasPersonTurnOnTicket: personsForTicket.isNotEmpty,
            );
          }(),
        for (final m in historyWithTurns)
          () {
            final entryReplyToId =
                m.entryPerson?.replyToId ?? m.entry.replyToId;
            final userQuoteTarget = entryReplyToId != null
                ? convTargetsById[entryReplyToId]
                : null;
            final userQuote = userQuoteTarget != null
                ? TimelineQuote(
                    author: userQuoteTarget.author,
                    preview: userQuoteTarget.preview,
                    jumpTargetId: userQuoteTarget.jumpId,
                  )
                : null;
            final latestRole = m.turnRoleItems.isNotEmpty
                ? m.turnRoleItems.last
                : null;
            final entryTicketId = m.entry.ticketId;
            final hasLaterTurn =
                entryTicketId != null &&
                (m.entryPerson != null
                    ? (maxPersonIdByTicket[entryTicketId] != null &&
                          maxPersonIdByTicket[entryTicketId]! >
                              m.entryPerson!.id)
                    : (maxUnclaimedPersonIdByTicket[entryTicketId] != null &&
                          maxUnclaimedPersonIdByTicket[entryTicketId]! >
                              (latestRole?.id ?? 0)));
            final entryActivityWindow = turnActivityWindowFor(
              entryTicketId,
              m.entryPerson,
              replyItem: latestRole,
              afterRoleId: latestRole?.id,
            );
            if (entryActivityWindow != null) {
              referencedTicketIds.add(entryActivityWindow.ticketId);
            }
            final entryActivities = turnActivitiesForWindow(
              entryActivityWindow,
            );
            final latestMark = entryTicketId == null
                ? null
                : latestTurnMarkByTicket[entryTicketId];
            final isLatestTaskTurn =
                entryTicketId != null &&
                (m.entryPerson != null
                    ? latestMark == m.entryPerson!.id
                    : latestMark == -(m.index + 1));
            return RouterHistoryTimelineEntry(
              sortId: m.sortId,
              tieSeq: 1 + m.index,
              entry: m.entry,
              entryPerson: m.entryPerson,
              turnRoleItems: m.turnRoleItems,
              activities: entryActivities,
              activityWindow: entryActivityWindow,
              supersededByLaterTurn: hasLaterTurn,
              isLatestTaskTurn: isLatestTaskTurn,
              userQuote: userQuote,
              latestRoleId: latestRole?.id,
              defaultFork: shouldDefaultFork(
                latestRole?.id ?? m.entryPerson?.id,
                entryTicketId,
              ),
              isSupersededPlanCard:
                  latestRole != null && isSupersededPlanCard(latestRole),
            );
          }(),
      ]..sort((a, b) {
        final byId = a.sortId.compareTo(b.sortId);
        return byId != 0 ? byId : a.tieSeq.compareTo(b.tieSeq);
      });

  return RouterTimelinePlan(
    activeHistory: activeHistory,
    entries: timelineEntries,
    referencedTicketIds: Set<String>.unmodifiable(referencedTicketIds),
  );
}
