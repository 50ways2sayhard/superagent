import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/conversation/state/conversation_timeline.dart';
import 'package:superagent_gui/features/main_session/state/service_notice.dart';
import 'package:superagent_gui/features/main_session/ui/router_timeline_builder.dart';

/// Reference oracle matching the pre-optimization `buildRouterTimelinePlan`
/// semantics using the original public helpers and direct scans.
RouterTimelinePlan _referenceBuildRouterTimelinePlan({
  required List<TicketSummary> tickets,
  required List<RouterChatEntry> routerHistory,
  required List<ConversationItemView> conversationItems,
  required Map<String, List<TicketActivity>> activitiesByTicket,
}) {
  final inactiveIds = {
    for (final t in tickets)
      if (t.phase.isInactive) t.id,
  };
  final activeHistory = routerHistory
      .where(
        (item) => item.ticketId == null || !inactiveIds.contains(item.ticketId),
      )
      .toList();

  final claimedPersonIds = <int>{};
  final matchedEntries =
      <
        ({RouterChatEntry entry, int index, ConversationItemView? entryPerson})
      >[];
  for (var i = 0; i < activeHistory.length; i++) {
    final entry = activeHistory[i];
    final entryPerson = matchedPersonForHistoryEntry(
      entry,
      conversationItems,
      claimedPersonIds,
    );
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
    final matched = matchedPersonForHistoryEntry(
      entry,
      conversationItems,
      claimedForInactiveResolution,
    );
    if (matched != null) {
      resolvedPersonTicketIds.putIfAbsent(matched.id, () => entry.ticketId!);
    }
  }

  final hiddenPersonIds = <int>{};
  final hiddenRoleIds = <int>{};
  final minConvId = conversationItems.isEmpty
      ? 0
      : conversationItems.map((c) => c.id).reduce((a, b) => a < b ? a : b);
  final maxConvId = conversationItems.isEmpty
      ? 0
      : conversationItems.map((c) => c.id).reduce((a, b) => a > b ? a : b);
  final earliestLoadedAt = conversationItems.isEmpty
      ? null
      : conversationItems.map((c) => c.at).reduce((a, b) => a < b ? a : b);
  final latestLoadedAt = conversationItems.isEmpty
      ? null
      : conversationItems.map((c) => c.at).reduce((a, b) => a > b ? a : b);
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
    final turnRoles = turnRoleItemsForHistoryEntry(
      m.entry,
      m.entryPerson,
      conversationItems,
      claimedPersonIds,
      resolvedPersonTicketIds,
    );
    if (m.entryPerson != null) {
      hiddenPersonIds.add(m.entryPerson!.id);
    }
    for (final r in turnRoles) {
      hiddenRoleIds.add(r.id);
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
        int? anchorId;
        for (final c in conversationItems) {
          if (c.at <= entryAt && (anchorId == null || c.id > anchorId)) {
            anchorId = c.id;
          }
        }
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
    if (item.isRouter &&
        item.questionCard == null &&
        conversationItems.any(
          (o) =>
              o.isRole &&
              ((item.ticketId != null && o.ticketId == item.ticketId) ||
                  o.text.trim() == item.text.trim()),
        )) {
      return false;
    }
    return true;
  }).toList();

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

  bool shouldDefaultFork(int? convId, String? ticketId) {
    if (ticketId == null) return true;
    final t = tickets.where((x) => x.id == ticketId).firstOrNull;
    if (t == null) return true;
    if (convId == null) return false;
    for (final c in conversationItems) {
      if (c.id <= convId) continue;
      if (c.isPerson &&
          (c.ticketId == ticketId ||
              resolvedPersonTicketIds[c.id] == ticketId)) {
        return true;
      }
      if (c.isRole && c.ticketId == ticketId) {
        final origin = originPersonForRole(
          c,
          conversationItems,
          resolvedPersonTicketIds,
        );
        if (origin != null && origin.id > convId) {
          return true;
        }
      }
    }
    return false;
  }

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
  for (final c in conversationItems) {
    if (!c.isPerson) continue;
    final tid = convTicketId(c) ?? adoptedTicketIds[c.id];
    if (tid == null) continue;
    final cur = latestTurnMarkByTicket[tid];
    if (cur == null || c.id > cur) {
      latestTurnMarkByTicket[tid] = c.id;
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
  final latestConvIdByTicket = <String, int>{};
  for (final c in visibleConversation) {
    final tid = convTicketId(c) ?? adoptedTicketIds[c.id];
    if (tid == null) continue;
    final cur = latestConvIdByTicket[tid];
    if (cur == null || c.id > cur) {
      latestConvIdByTicket[tid] = c.id;
    }
  }

  final ticketsById = {for (final t in tickets) t.id: t};
  final personItemsByTicket = <String, List<ConversationItemView>>{};
  for (final c in conversationItems) {
    if (!c.isPerson) continue;
    final tid = convTicketId(c) ?? adoptedTicketIds[c.id];
    if (tid == null) continue;
    (personItemsByTicket[tid] ??= []).add(c);
  }
  final roleItemsByOriginPersonId = <int, List<ConversationItemView>>{};
  for (final c in conversationItems) {
    if (!c.isRole) continue;
    final origin = originPersonForRole(
      c,
      conversationItems,
      resolvedPersonTicketIds,
    );
    if (origin != null) {
      (roleItemsByOriginPersonId[origin.id] ??= []).add(c);
    }
  }
  List<TicketActivity> turnActivitiesFor(
    String? ticketId,
    ConversationItemView? originPerson, {
    ConversationItemView? replyItem,
    int? afterRoleId,
  }) {
    if (ticketId == null) return const [];
    final all = activitiesByTicket[ticketId] ?? const <TicketActivity>[];
    if (all.isEmpty) return const [];
    final persons = personItemsByTicket[ticketId] ?? const [];
    if (originPerson != null) {
      return activitiesForTurn(
        all,
        turnStartAt: originPerson.at,
        replyAt: replyItem?.at,
      );
    }
    final minId = afterRoleId ?? 0;
    ConversationItemView? nextPerson;
    for (final p in persons) {
      if (!claimedPersonIds.contains(p.id) && p.id > minId) {
        nextPerson = p;
        break;
      }
    }
    return activitiesForTurn(
      all,
      turnStartAt: null,
      replyAt: replyItem?.at ?? nextPerson?.at,
    );
  }

  final timelineEntries =
      <RouterTimelineEntry>[
        for (final item in visibleConversation)
          () {
            final isStandalonePlanPush =
                item.planNotice != null ||
                (item.ticketId == null && item.planId != null);
            final roleOrigin = item.isRole && !isStandalonePlanPush
                ? originPersonForRole(
                    item,
                    conversationItems,
                    resolvedPersonTicketIds,
                  )
                : null;
            final personQuoteTarget = item.isPerson && item.replyToId != null
                ? convTargetsById[item.replyToId!]
                : null;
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
                ? claimedRoleForPerson(
                    item,
                    tickets,
                    conversationItems,
                    resolvedPersonTicketIds,
                  )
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
            final hasLaterPersonOnTicket =
                roleOrigin != null &&
                personsForTicket.any((p) => p.id > roleOrigin.id);
            final roleProgressLive =
                isLastRoleOfTurn &&
                (matchedTicket?.phase.isWorking ?? false) &&
                !hasLaterPersonOnTicket;
            final roleTurnActivities = isLastRoleOfTurn && item.ticketId != null
                ? turnActivitiesFor(item.ticketId, roleOrigin, replyItem: item)
                : const <TicketActivity>[];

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
              workingCardActivities: showWorkingReplyCard
                  ? turnActivitiesFor(matchedTicket.id, item)
                  : const <TicketActivity>[],
              showCloseButton: showCloseButton,
              showArchiveButton: showArchiveButton,
              roleTurnActivities: roleTurnActivities,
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
            final personsForEntryTicket = m.entry.ticketId == null
                ? const <ConversationItemView>[]
                : (personItemsByTicket[m.entry.ticketId!] ??
                      const <ConversationItemView>[]);
            final hasLaterTurn = m.entryPerson != null
                ? personsForEntryTicket.any((p) => p.id > m.entryPerson!.id)
                : personsForEntryTicket.any(
                    (p) =>
                        !claimedPersonIds.contains(p.id) &&
                        p.id > (latestRole?.id ?? 0),
                  );
            final entryActivities = turnActivitiesFor(
              m.entry.ticketId,
              m.entryPerson,
              replyItem: latestRole,
              afterRoleId: latestRole?.id,
            );
            final latestMark = m.entry.ticketId == null
                ? null
                : latestTurnMarkByTicket[m.entry.ticketId!];
            final isLatestTaskTurn =
                m.entry.ticketId != null &&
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
              supersededByLaterTurn: hasLaterTurn,
              isLatestTaskTurn: isLatestTaskTurn,
              userQuote: userQuote,
              latestRoleId: latestRole?.id,
              defaultFork: shouldDefaultFork(
                latestRole?.id ?? m.entryPerson?.id,
                m.entry.ticketId,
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
  );
}

void _expectQuoteEqual(TimelineQuote? actual, TimelineQuote? expected) {
  if (expected == null) {
    expect(actual, isNull);
    return;
  }
  expect(actual, isNotNull);
  expect(actual!.author, expected.author);
  expect(actual.preview, expected.preview);
  expect(actual.jumpTargetId, expected.jumpTargetId);
}

void _expectPlansEquivalent(
  RouterTimelinePlan actual,
  RouterTimelinePlan expected,
) {
  expect(
    actual.activeHistory.map((e) => e.requestId).toList(),
    expected.activeHistory.map((e) => e.requestId).toList(),
  );
  expect(actual.entries.length, expected.entries.length);
  for (var i = 0; i < expected.entries.length; i++) {
    final a = actual.entries[i];
    final e = expected.entries[i];
    expect(a.runtimeType, e.runtimeType, reason: 'entry[$i] type');
    expect(a.sortId, e.sortId, reason: 'entry[$i] sortId');
    expect(a.tieSeq, e.tieSeq, reason: 'entry[$i] tieSeq');
    if (a is ConversationTimelineEntry && e is ConversationTimelineEntry) {
      expect(a.item.id, e.item.id, reason: 'conv[$i] item.id');
      expect(a.speakerName, e.speakerName, reason: 'conv[$i] speakerName');
      expect(
        a.replyTicketId,
        e.replyTicketId,
        reason: 'conv[$i] replyTicketId',
      );
      expect(
        a.bubbleTicketId,
        e.bubbleTicketId,
        reason: 'conv[$i] bubbleTicketId',
      );
      expect(
        a.matchedTicket?.id,
        e.matchedTicket?.id,
        reason: 'conv[$i] matchedTicket',
      );
      _expectQuoteEqual(a.quote, e.quote);
      expect(a.claimedRole, e.claimedRole, reason: 'conv[$i] claimedRole');
      expect(a.defaultFork, e.defaultFork, reason: 'conv[$i] defaultFork');
      expect(
        a.showWorkingReplyCard,
        e.showWorkingReplyCard,
        reason: 'conv[$i] showWorkingReplyCard',
      );
      expect(
        a.workingCardActivities.map((x) => x.id).toList(),
        e.workingCardActivities.map((x) => x.id).toList(),
        reason: 'conv[$i] workingCardActivities',
      );
      expect(
        a.showCloseButton,
        e.showCloseButton,
        reason: 'conv[$i] showCloseButton',
      );
      expect(
        a.showArchiveButton,
        e.showArchiveButton,
        reason: 'conv[$i] showArchiveButton',
      );
      expect(
        a.roleTurnActivities.map((x) => x.id).toList(),
        e.roleTurnActivities.map((x) => x.id).toList(),
        reason: 'conv[$i] roleTurnActivities',
      );
      expect(
        a.roleProgressLive,
        e.roleProgressLive,
        reason: 'conv[$i] roleProgressLive',
      );
      expect(
        a.isSupersededPlanCard,
        e.isSupersededPlanCard,
        reason: 'conv[$i] isSupersededPlanCard',
      );
      expect(
        a.hasPersonTurnOnTicket,
        e.hasPersonTurnOnTicket,
        reason: 'conv[$i] hasPersonTurnOnTicket',
      );
    } else if (a is RouterHistoryTimelineEntry &&
        e is RouterHistoryTimelineEntry) {
      expect(
        a.entry.requestId,
        e.entry.requestId,
        reason: 'hist[$i] requestId',
      );
      expect(
        a.entryPerson?.id,
        e.entryPerson?.id,
        reason: 'hist[$i] entryPerson',
      );
      expect(
        a.turnRoleItems.map((x) => x.id).toList(),
        e.turnRoleItems.map((x) => x.id).toList(),
        reason: 'hist[$i] turnRoleItems',
      );
      expect(
        a.activities.map((x) => x.id).toList(),
        e.activities.map((x) => x.id).toList(),
        reason: 'hist[$i] activities',
      );
      expect(
        a.supersededByLaterTurn,
        e.supersededByLaterTurn,
        reason: 'hist[$i] supersededByLaterTurn',
      );
      expect(
        a.isLatestTaskTurn,
        e.isLatestTaskTurn,
        reason: 'hist[$i] isLatestTaskTurn',
      );
      _expectQuoteEqual(a.userQuote, e.userQuote);
      expect(a.latestRoleId, e.latestRoleId, reason: 'hist[$i] latestRoleId');
      expect(a.defaultFork, e.defaultFork, reason: 'hist[$i] defaultFork');
      expect(
        a.isSupersededPlanCard,
        e.isSupersededPlanCard,
        reason: 'hist[$i] isSupersededPlanCard',
      );
    }
  }
}

({
  List<TicketSummary> tickets,
  List<RouterChatEntry> routerHistory,
  List<ConversationItemView> conversationItems,
  Map<String, List<TicketActivity>> activitiesByTicket,
})
_buildSyntheticFixture({
  required int conversationCount,
  required int historyCount,
  required int ticketCount,
  int activitiesPerTicket = 20,
}) {
  final tickets = <TicketSummary>[
    for (var t = 0; t < ticketCount; t++)
      TicketSummary(
        id: 'T-$t',
        shortName: 't-$t',
        title: 'Ticket $t',
        role: t % 7 == 0 ? null : (t.isEven ? 'coder' : 'reviewer'),
        phase: switch (t % 5) {
          0 => TicketPhase.working,
          1 => TicketPhase.personReview,
          2 => TicketPhase.idle,
          3 => TicketPhase.ended,
          _ => TicketPhase.archived,
        },
      ),
  ];

  final conversationItems = <ConversationItemView>[];
  final routerHistory = <RouterChatEntry>[];
  var nextId = 1;
  var nextAt = 100000;

  for (var i = 0; i < conversationCount; i++) {
    final ticketIdx = (i ~/ 2) % ticketCount;
    final ticketId = 'T-$ticketIdx';
    final at = nextAt;
    nextAt += 1000;

    if (i % 10 == 9) {
      conversationItems.add(
        ConversationItemView(
          id: nextId++,
          speaker: 'router',
          author: 'router',
          ticketId: i % 20 == 9 ? ticketId : null,
          text: i % 20 == 9
              ? 'Router echo for $ticketId #$i'
              : 'Reply turn ${i - 2} on T-${((i - 2) ~/ 2) % ticketCount}',
          at: at,
        ),
      );
    } else if (i.isEven) {
      final untagged = (i % 8 == 0);
      final triggerId = 'gui:instruct:req-$i';
      conversationItems.add(
        ConversationItemView(
          id: nextId++,
          speaker: 'person',
          author: 'alice',
          triggerId: i % 6 == 0 ? null : triggerId,
          ticketId: untagged ? null : ticketId,
          text: i % 12 == 0 ? 'continue' : 'Ask turn $i on $ticketId',
          at: at,
          replyToId: i > 2 ? nextId - 2 : null,
        ),
      );
      if (routerHistory.length < historyCount - 10) {
        routerHistory.add(
          RouterChatEntry(
            requestId: 'req-$i',
            triggerId: routerHistory.length.isEven ? triggerId : null,
            text: i % 12 == 0 ? 'continue' : 'Ask turn $i on $ticketId',
            disposition: 'accepted',
            ticketId: ticketId,
            at: at,
          ),
        );
      }
    } else {
      conversationItems.add(
        ConversationItemView(
          id: nextId++,
          speaker: 'role',
          author: ticketIdx.isEven ? 'coder' : 'reviewer',
          role: ticketIdx.isEven ? 'coder' : 'reviewer',
          ticketId: ticketId,
          status: 'ready',
          text: 'Reply turn $i on $ticketId',
          at: at,
        ),
      );
    }
  }

  var unmatchedIdx = 0;
  while (routerHistory.length < historyCount) {
    final at = switch (unmatchedIdx % 4) {
      0 => null,
      1 => 50000 + unmatchedIdx,
      2 => 100000 + (unmatchedIdx * 5000) % (nextAt - 100000),
      _ => nextAt + 1000 + unmatchedIdx,
    };
    routerHistory.add(
      RouterChatEntry(
        requestId: 'req-unmatched-$unmatchedIdx',
        text: 'Unmatched prompt $unmatchedIdx',
        disposition: 'queued',
        ticketId: unmatchedIdx.isEven
            ? 'T-${unmatchedIdx % ticketCount}'
            : null,
        outcomeError: unmatchedIdx % 4 == 0 ? 'timeout' : null,
        at: at,
      ),
    );
    unmatchedIdx++;
  }

  final activitiesByTicket = <String, List<TicketActivity>>{
    for (var t = 0; t < ticketCount; t++)
      'T-$t': [
        for (var a = 0; a < activitiesPerTicket; a++)
          TicketActivity(
            id: t * 1000 + a + 1,
            assignmentId: 'A-$t',
            kind: a.isEven ? 'tool' : 'text',
            text: 'Step $a on T-$t',
            at: 100000 + a * ((nextAt - 100000) ~/ activitiesPerTicket),
          ),
      ],
  };

  return (
    tickets: tickets,
    routerHistory: routerHistory,
    conversationItems: conversationItems,
    activitiesByTicket: activitiesByTicket,
  );
}

void main() {
  group('buildRouterTimelinePlan pre-indexed equivalence', () {
    test('matches reference oracle on interleaved tickets, untagged person turns, inactive tickets, and unmatched history entries', () {
      const tickets = [
        TicketSummary(
          id: 'T-active',
          shortName: 't-active',
          title: 'Active ticket',
          role: 'coder',
          phase: TicketPhase.working,
        ),
        TicketSummary(
          id: 'T-norole',
          shortName: 't-norole',
          title: 'No role ticket',
          phase: TicketPhase.personReview,
        ),
        TicketSummary(
          id: 'T-ended',
          shortName: 't-ended',
          title: 'Ended ticket',
          role: 'reviewer',
          phase: TicketPhase.ended,
        ),
        TicketSummary(
          id: 'T-archived',
          shortName: 't-archived',
          title: 'Archived ticket',
          role: 'coder',
          phase: TicketPhase.archived,
        ),
      ];

      const history = [
        RouterChatEntry(
          requestId: 'req-active-1',
          triggerId: 'trig-1',
          text: 'shared text',
          disposition: 'accepted',
          ticketId: 'T-active',
          at: 1000,
        ),
        RouterChatEntry(
          requestId: 'req-ended-1',
          text: 'ended ask',
          disposition: 'accepted',
          ticketId: 'T-ended',
          at: 1500,
        ),
        RouterChatEntry(
          requestId: 'req-unmatched-norole',
          text: 'never echoed ask',
          disposition: 'accepted',
          ticketId: 'T-norole',
          at: 2100,
        ),
        RouterChatEntry(
          requestId: 'req-unmatched-mid',
          text: 'mid window error',
          disposition: 'queued',
          outcomeError: '500',
          at: 3200,
        ),
        RouterChatEntry(
          requestId: 'req-unmatched-old-null',
          text: 'old null error',
          disposition: 'queued',
          outcomeError: '429',
        ),
        RouterChatEntry(
          requestId: 'req-unmatched-fresh-null',
          text: 'fresh null in-flight',
          disposition: 'queued',
        ),
        RouterChatEntry(
          requestId: 'req-unmatched-early',
          text: 'before window',
          disposition: 'queued',
          at: 500,
        ),
        RouterChatEntry(
          requestId: 'req-unmatched-late',
          text: 'after window',
          disposition: 'queued',
          at: 99000,
        ),
      ];

      const conversation = [
        // Untagged person with duplicate text before trig-1 person.
        ConversationItemView(
          id: 10,
          speaker: 'person',
          author: 'alice',
          text: 'shared text',
          at: 1000,
        ),
        ConversationItemView(
          id: 11,
          speaker: 'person',
          author: 'alice',
          triggerId: 'trig-1',
          text: 'shared text',
          ticketId: 'T-active',
          at: 1100,
        ),
        // Untagged person resolved via inactive history entry.
        ConversationItemView(
          id: 12,
          speaker: 'person',
          author: 'alice',
          text: 'ended ask',
          at: 1500,
        ),
        ConversationItemView(
          id: 13,
          speaker: 'role',
          author: 'coder',
          role: 'coder',
          ticketId: 'T-active',
          text: 'active reply 1',
          at: 2000,
        ),
        // Router duplicate by ticketId (should be hidden).
        ConversationItemView(
          id: 14,
          speaker: 'router',
          author: 'router',
          ticketId: 'T-active',
          text: 'router echo',
          at: 2050,
        ),
        // Router duplicate by trimmed text (should be hidden).
        ConversationItemView(
          id: 15,
          speaker: 'router',
          author: 'router',
          text: '  active reply 1  ',
          at: 2060,
        ),
        // Role reply for unmatched history entry on T-norole (before later person).
        ConversationItemView(
          id: 16,
          speaker: 'role',
          author: 'analyst',
          role: 'analyst',
          ticketId: 'T-norole',
          text: 'norole reply 1',
          at: 2500,
        ),
        // Unclaimed untagged person splitting T-norole role replies!
        ConversationItemView(
          id: 17,
          speaker: 'person',
          author: 'alice',
          text: 'follow up untagged',
          at: 3000,
          replyToId: 16,
        ),
        // Second role reply on T-norole after unclaimed person #17.
        ConversationItemView(
          id: 18,
          speaker: 'role',
          author: 'analyst',
          role: 'analyst',
          ticketId: 'T-norole',
          text: 'norole reply 2',
          at: 3500,
        ),
        // Ended ticket follow-up + reply.
        ConversationItemView(
          id: 19,
          speaker: 'person',
          author: 'alice',
          text: 'ended follow up',
          ticketId: 'T-ended',
          at: 4000,
        ),
        ConversationItemView(
          id: 20,
          speaker: 'role',
          author: 'reviewer',
          role: 'reviewer',
          ticketId: 'T-ended',
          text: 'ended final reply',
          at: 4500,
        ),
        // Active ticket follow-up with no reply yet (working card).
        ConversationItemView(
          id: 21,
          speaker: 'person',
          author: 'alice',
          text: 'active follow up',
          ticketId: 'T-active',
          at: 5000,
          replyToId: 13,
        ),
      ];

      const activities = {
        'T-active': [
          TicketActivity(
            id: 1,
            assignmentId: 'A-1',
            kind: 'tool',
            text: 'Read',
            at: 1200,
          ),
          TicketActivity(
            id: 2,
            assignmentId: 'A-2',
            kind: 'tool',
            text: 'Edit',
            at: 5100,
          ),
        ],
        'T-norole': [
          // Deliberately unsorted to verify unsorted fallback matches oracle.
          TicketActivity(
            id: 11,
            assignmentId: 'A-3',
            kind: 'tool',
            text: 'Step late',
            at: 3400,
          ),
          TicketActivity(
            id: 10,
            assignmentId: 'A-3',
            kind: 'tool',
            text: 'Step early',
            at: 2200,
          ),
        ],
      };

      final actual = buildRouterTimelinePlan(
        tickets: tickets,
        routerHistory: history,
        conversationItems: conversation,
        activitiesByTicket: activities,
      );
      final expected = _referenceBuildRouterTimelinePlan(
        tickets: tickets,
        routerHistory: history,
        conversationItems: conversation,
        activitiesByTicket: activities,
      );

      _expectPlansEquivalent(actual, expected);
    });

    test(
      'matches reference oracle on large synthetic fixture (N=200, H=50, T=25)',
      () {
        final fixture = _buildSyntheticFixture(
          conversationCount: 200,
          historyCount: 50,
          ticketCount: 25,
        );
        final actual = buildRouterTimelinePlan(
          tickets: fixture.tickets,
          routerHistory: fixture.routerHistory,
          conversationItems: fixture.conversationItems,
          activitiesByTicket: fixture.activitiesByTicket,
        );
        final expected = _referenceBuildRouterTimelinePlan(
          tickets: fixture.tickets,
          routerHistory: fixture.routerHistory,
          conversationItems: fixture.conversationItems,
          activitiesByTicket: fixture.activitiesByTicket,
        );

        _expectPlansEquivalent(actual, expected);
      },
    );
  });

  group('buildRouterTimelinePlan performance & scaling regression', () {
    test('completes N=500, H=100, T=50 within 16ms frame budget and scales near-linearly', () {
      final small = _buildSyntheticFixture(
        conversationCount: 100,
        historyCount: 20,
        ticketCount: 10,
      );
      final large = _buildSyntheticFixture(
        conversationCount: 500,
        historyCount: 100,
        ticketCount: 50,
      );

      double measureMedianMs(
        ({
          List<TicketSummary> tickets,
          List<RouterChatEntry> routerHistory,
          List<ConversationItemView> conversationItems,
          Map<String, List<TicketActivity>> activitiesByTicket,
        })
        fixture,
      ) {
        for (var i = 0; i < 3; i++) {
          buildRouterTimelinePlan(
            tickets: fixture.tickets,
            routerHistory: fixture.routerHistory,
            conversationItems: fixture.conversationItems,
            activitiesByTicket: fixture.activitiesByTicket,
          );
        }
        final samplesUs = <int>[];
        for (var i = 0; i < 9; i++) {
          final sw = Stopwatch()..start();
          buildRouterTimelinePlan(
            tickets: fixture.tickets,
            routerHistory: fixture.routerHistory,
            conversationItems: fixture.conversationItems,
            activitiesByTicket: fixture.activitiesByTicket,
          );
          sw.stop();
          samplesUs.add(sw.elapsedMicroseconds);
        }
        samplesUs.sort();
        return samplesUs[samplesUs.length ~/ 2] / 1000.0;
      }

      final smallMs = measureMedianMs(small);
      final largeMs = measureMedianMs(large);

      // Must fit within a single 16 ms frame budget at N=500, H=100, T=50.
      expect(
        largeMs,
        lessThan(16.0),
        reason:
            'Expected N=500, H=100, T=50 projection under 16ms, got ${largeMs.toStringAsFixed(2)}ms',
      );

      // 5x input growth should stay well below quadratic (25x) / cubic (125x).
      final ratio = largeMs / (smallMs > 0.05 ? smallMs : 0.05);
      expect(
        ratio,
        lessThan(20.0),
        reason:
            'Expected near-linear scaling from N=100 (${smallMs.toStringAsFixed(2)}ms) '
            'to N=500 (${largeMs.toStringAsFixed(2)}ms), ratio=${ratio.toStringAsFixed(2)}x',
      );
    });
  });
}
