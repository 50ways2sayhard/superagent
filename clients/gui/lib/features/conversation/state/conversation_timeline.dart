import '../../../core/models/hub_models.dart';

String liveStatusLabel(TicketPhase? phase, {bool isRouting = false}) {
  if (isRouting) return '正在由主会话分单…';
  if (phase == TicketPhase.workingQueued) return '正在排队等待执行…';
  return '正在思考并执行…';
}

/// The steps that belong to one turn: everything the session did from the
/// question the person asked ([turnStartAt]) up to the moment it replied
/// ([replyAt]). A step written at or after the reply is the next turn's work
/// (or a trailing bookkeeping row), never this turn's.
///
/// A turn with no known question time ([turnStartAt] null — the ask never
/// reached this client's conversation stream) keeps every step the hub still
/// attributes to the turn, bounded only by [replyAt]; widening past that
/// would pull earlier turns' steps into a card that must show one turn.
List<TicketActivity> activitiesForTurn(
  List<TicketActivity> all, {
  required int? turnStartAt,
  required int? replyAt,
}) {
  if (all.isEmpty) return const [];
  if (turnStartAt == null && replyAt == null) return all;
  return [
    for (final a in all)
      if ((turnStartAt == null || a.at >= turnStartAt) &&
          (replyAt == null || a.at <= replyAt))
        a,
  ];
}

ConversationItemView? originPersonForRole(
  ConversationItemView roleItem,
  List<ConversationItemView> conversation, [
  Map<int, String> resolvedPersonTicketIds = const {},
]) {
  ConversationItemView? lastCandidate;
  for (final item in conversation) {
    if (item.id == roleItem.id) break;
    if (!item.isPerson) continue;
    final personTicketId = item.ticketId ?? resolvedPersonTicketIds[item.id];
    if (roleItem.ticketId != null &&
        personTicketId != null &&
        personTicketId != roleItem.ticketId) {
      continue;
    }
    lastCandidate = item;
  }
  return lastCandidate;
}

ConversationItemView? matchedPersonForHistoryEntry(
  RouterChatEntry entry,
  List<ConversationItemView> conversation,
  Set<int> claimedPersonIds,
) {
  final triggerId = entry.triggerId;
  if (triggerId != null && triggerId.isNotEmpty) {
    for (final item in conversation) {
      if (!item.isPerson || claimedPersonIds.contains(item.id)) continue;
      if (item.triggerId == triggerId) {
        claimedPersonIds.add(item.id);
        return item;
      }
    }
  }
  final target = entry.text.trim();
  for (final item in conversation) {
    if (!item.isPerson || claimedPersonIds.contains(item.id)) continue;
    if (entry.ticketId != null &&
        item.ticketId != null &&
        item.ticketId != entry.ticketId) {
      continue;
    }
    if (item.text.trim() == target) {
      claimedPersonIds.add(item.id);
      return item;
    }
  }
  return null;
}

List<ConversationItemView> turnRoleItemsForHistoryEntry(
  RouterChatEntry entry,
  ConversationItemView? entryPerson,
  List<ConversationItemView> conversation,
  Set<int> claimedPersonIds, [
  Map<int, String> resolvedPersonTicketIds = const {},
]) {
  final ticketId = entry.ticketId;
  if (ticketId == null) return const [];
  final allRole = conversation
      .where((c) => c.isRole && c.ticketId == ticketId)
      .toList();
  if (allRole.isEmpty) return const [];
  if (entryPerson != null) {
    return [
      for (final r in allRole)
        if (originPersonForRole(r, conversation, resolvedPersonTicketIds)?.id ==
            entryPerson.id)
          r,
    ];
  }
  final firstRoleId = allRole.first.id;
  return [
    for (final r in allRole)
      if (!conversation.any(
        (p) =>
            p.isPerson &&
            !claimedPersonIds.contains(p.id) &&
            ((p.ticketId ?? resolvedPersonTicketIds[p.id]) == null ||
                (p.ticketId ?? resolvedPersonTicketIds[p.id]) == ticketId) &&
            p.id > firstRoleId &&
            p.id < r.id,
      ))
        r,
  ];
}

String? claimedRoleForPerson(
  ConversationItemView personItem,
  List<TicketSummary> tickets,
  List<ConversationItemView> conversation, [
  Map<int, String> resolvedPersonTicketIds = const {},
]) {
  final ticketId =
      personItem.ticketId ?? resolvedPersonTicketIds[personItem.id];
  if (ticketId != null) {
    final ticketRole = tickets
        .where((t) => t.id == ticketId)
        .firstOrNull
        ?.role
        ?.trim();
    if (ticketRole != null && ticketRole.isNotEmpty) return ticketRole;
  }
  for (final item in conversation) {
    if (!item.isRole) continue;
    final origin = originPersonForRole(
      item,
      conversation,
      resolvedPersonTicketIds,
    );
    if (origin?.id == personItem.id) {
      final roleName = (item.role ?? item.author).trim();
      if (roleName.isNotEmpty) return roleName;
    }
  }
  return null;
}

int _firstGreaterThan(List<int> sorted, int value) {
  var lo = 0;
  var hi = sorted.length;
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (sorted[mid] <= value) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// Pre-indexed O(1) amortized matcher for pairing [RouterChatEntry] items with
/// unclaimed `person` [ConversationItemView]s in conversation order.
///
/// Produces identical results to [matchedPersonForHistoryEntry] for any
/// monotonically growing `claimedPersonIds` set.
class ConversationPersonMatcher {
  final Map<String, List<ConversationItemView>> _byTriggerId = {};
  final Map<String, int> _triggerCursors = {};

  final Map<String, List<({ConversationItemView item, int pos})>> _allByText =
      {};
  final Map<String, int> _allTextCursors = {};

  final Map<String, List<({ConversationItemView item, int pos})>>
  _untaggedByText = {};
  final Map<String, int> _untaggedTextCursors = {};

  final Map<(String, String), List<({ConversationItemView item, int pos})>>
  _taggedByTextAndTicket = {};
  final Map<(String, String), int> _taggedCursors = {};

  ConversationPersonMatcher(List<ConversationItemView> conversation) {
    for (var pos = 0; pos < conversation.length; pos++) {
      final item = conversation[pos];
      if (!item.isPerson) continue;
      final triggerId = item.triggerId;
      if (triggerId != null && triggerId.isNotEmpty) {
        (_byTriggerId[triggerId] ??= []).add(item);
      }
      final trimmed = item.text.trim();
      final entry = (item: item, pos: pos);
      (_allByText[trimmed] ??= []).add(entry);
      final ticketId = item.ticketId;
      if (ticketId == null) {
        (_untaggedByText[trimmed] ??= []).add(entry);
      } else {
        (_taggedByTextAndTicket[(trimmed, ticketId)] ??= []).add(entry);
      }
    }
  }

  ConversationItemView? match(
    RouterChatEntry entry,
    Set<int> claimedPersonIds,
  ) {
    final triggerId = entry.triggerId;
    if (triggerId != null && triggerId.isNotEmpty) {
      final list = _byTriggerId[triggerId];
      if (list != null) {
        var cursor = _triggerCursors[triggerId] ?? 0;
        while (cursor < list.length &&
            claimedPersonIds.contains(list[cursor].id)) {
          cursor++;
        }
        _triggerCursors[triggerId] = cursor;
        if (cursor < list.length) {
          final matched = list[cursor];
          _triggerCursors[triggerId] = cursor + 1;
          claimedPersonIds.add(matched.id);
          return matched;
        }
      }
    }

    final target = entry.text.trim();
    final entryTicketId = entry.ticketId;
    if (entryTicketId == null) {
      final list = _allByText[target];
      if (list == null) return null;
      var cursor = _allTextCursors[target] ?? 0;
      while (cursor < list.length &&
          claimedPersonIds.contains(list[cursor].item.id)) {
        cursor++;
      }
      _allTextCursors[target] = cursor;
      if (cursor < list.length) {
        final matched = list[cursor].item;
        _allTextCursors[target] = cursor + 1;
        claimedPersonIds.add(matched.id);
        return matched;
      }
      return null;
    }

    final untaggedList = _untaggedByText[target];
    ({ConversationItemView item, int pos})? untaggedCand;
    var untaggedCursor = _untaggedTextCursors[target] ?? 0;
    if (untaggedList != null) {
      while (untaggedCursor < untaggedList.length &&
          claimedPersonIds.contains(untaggedList[untaggedCursor].item.id)) {
        untaggedCursor++;
      }
      _untaggedTextCursors[target] = untaggedCursor;
      if (untaggedCursor < untaggedList.length) {
        untaggedCand = untaggedList[untaggedCursor];
      }
    }

    final taggedKey = (target, entryTicketId);
    final taggedList = _taggedByTextAndTicket[taggedKey];
    ({ConversationItemView item, int pos})? taggedCand;
    var taggedCursor = _taggedCursors[taggedKey] ?? 0;
    if (taggedList != null) {
      while (taggedCursor < taggedList.length &&
          claimedPersonIds.contains(taggedList[taggedCursor].item.id)) {
        taggedCursor++;
      }
      _taggedCursors[taggedKey] = taggedCursor;
      if (taggedCursor < taggedList.length) {
        taggedCand = taggedList[taggedCursor];
      }
    }

    if (untaggedCand == null && taggedCand == null) return null;
    final bool pickUntagged;
    if (untaggedCand == null) {
      pickUntagged = false;
    } else if (taggedCand == null) {
      pickUntagged = true;
    } else {
      pickUntagged = untaggedCand.pos < taggedCand.pos;
    }
    if (pickUntagged) {
      _untaggedTextCursors[target] = untaggedCursor + 1;
      claimedPersonIds.add(untaggedCand!.item.id);
      return untaggedCand.item;
    } else {
      _taggedCursors[taggedKey] = taggedCursor + 1;
      claimedPersonIds.add(taggedCand!.item.id);
      return taggedCand.item;
    }
  }
}

/// Pre-indexed single-pass lookup tables over `conversation` for O(1)
/// [originPersonForRole], [turnRoleItemsForHistoryEntry], router deduplication,
/// fork-default detection, and [claimedRoleForPerson] resolution.
class ConversationTimelineIndex {
  final Map<int, String> resolvedPersonTicketIds;
  final Map<int, ConversationItemView> originPersonByRoleId = {};
  final Map<String, List<ConversationItemView>> roleItemsByTicket = {};
  final Map<int, List<ConversationItemView>> roleItemsByOriginPersonId = {};
  final Map<(String, int), List<ConversationItemView>>
  _roleItemsByTicketAndOrigin = {};
  final Map<int, String> firstRoleNameByOriginPersonId = {};
  final Set<String> roleTicketIds = {};
  final Set<String> roleTrimmedTexts = {};
  final Map<String, int> maxForkTriggerIdByTicket = {};

  final List<int> _unclaimedUntaggedPersonIds = [];
  bool _unclaimedUntaggedSorted = true;
  final Map<String, List<int>> _unclaimedPersonIdsByTicket = {};
  final Map<String, bool> _unclaimedTicketSorted = {};
  final Map<String, List<ConversationItemView>> _unmatchedTurnRolesCache = {};

  ConversationTimelineIndex({
    required List<ConversationItemView> conversation,
    required this.resolvedPersonTicketIds,
    required Set<int> claimedPersonIds,
  }) {
    ConversationItemView? lastAnyPerson;
    ({ConversationItemView item, int pos})? lastUntaggedPerson;
    final lastPersonByTicket =
        <String, ({ConversationItemView item, int pos})>{};

    void recordForkTrigger(String ticketId, int id) {
      final cur = maxForkTriggerIdByTicket[ticketId];
      if (cur == null || id > cur) {
        maxForkTriggerIdByTicket[ticketId] = id;
      }
    }

    for (var pos = 0; pos < conversation.length; pos++) {
      final item = conversation[pos];
      if (item.isPerson) {
        lastAnyPerson = item;
        final ownTicketId = item.ticketId;
        final resolvedTicketId = resolvedPersonTicketIds[item.id];
        final personTicketId = ownTicketId ?? resolvedTicketId;
        if (personTicketId == null) {
          lastUntaggedPerson = (item: item, pos: pos);
        } else {
          lastPersonByTicket[personTicketId] = (item: item, pos: pos);
        }

        if (ownTicketId != null) {
          recordForkTrigger(ownTicketId, item.id);
        }
        if (resolvedTicketId != null && resolvedTicketId != ownTicketId) {
          recordForkTrigger(resolvedTicketId, item.id);
        }

        if (!claimedPersonIds.contains(item.id)) {
          if (personTicketId == null) {
            if (_unclaimedUntaggedPersonIds.isNotEmpty &&
                item.id < _unclaimedUntaggedPersonIds.last) {
              _unclaimedUntaggedSorted = false;
            }
            _unclaimedUntaggedPersonIds.add(item.id);
          } else {
            final list = _unclaimedPersonIdsByTicket[personTicketId] ??= [];
            if (list.isNotEmpty && item.id < list.last) {
              _unclaimedTicketSorted[personTicketId] = false;
            }
            list.add(item.id);
          }
        }
      } else if (item.isRole) {
        final ticketId = item.ticketId;
        if (ticketId != null) {
          roleTicketIds.add(ticketId);
          (roleItemsByTicket[ticketId] ??= []).add(item);
        }
        roleTrimmedTexts.add(item.text.trim());

        final ConversationItemView? origin;
        if (ticketId == null) {
          origin = lastAnyPerson;
        } else {
          final byTicket = lastPersonByTicket[ticketId];
          final untagged = lastUntaggedPerson;
          if (byTicket == null) {
            origin = untagged?.item;
          } else if (untagged == null) {
            origin = byTicket.item;
          } else {
            origin = byTicket.pos > untagged.pos
                ? byTicket.item
                : untagged.item;
          }
        }

        if (origin != null) {
          final resolvedOrigin = origin;
          final effectiveOrigin = originPersonByRoleId.putIfAbsent(
            item.id,
            () => resolvedOrigin,
          );
          (roleItemsByOriginPersonId[effectiveOrigin.id] ??= []).add(item);
          if (ticketId != null) {
            (_roleItemsByTicketAndOrigin[(ticketId, effectiveOrigin.id)] ??= [])
                .add(item);
            final triggerId = item.id < effectiveOrigin.id
                ? item.id
                : effectiveOrigin.id;
            recordForkTrigger(ticketId, triggerId);
          }
          final roleName = (item.role ?? item.author).trim();
          if (roleName.isNotEmpty) {
            firstRoleNameByOriginPersonId.putIfAbsent(
              effectiveOrigin.id,
              () => roleName,
            );
          }
        }
      }
    }
  }

  ConversationItemView? originPersonForRoleItem(
    ConversationItemView roleItem,
  ) => originPersonByRoleId[roleItem.id];

  bool isDuplicateRouterItem(ConversationItemView item) =>
      item.isRouter &&
      item.questionCard == null &&
      ((item.ticketId != null && roleTicketIds.contains(item.ticketId)) ||
          roleTrimmedTexts.contains(item.text.trim()));

  bool shouldDefaultFork(
    int? convId,
    String? ticketId,
    Map<String, TicketSummary> ticketsById,
  ) {
    if (ticketId == null) return true;
    if (!ticketsById.containsKey(ticketId)) return true;
    if (convId == null) return false;
    final maxTriggerId = maxForkTriggerIdByTicket[ticketId];
    return maxTriggerId != null && maxTriggerId > convId;
  }

  String? claimedRoleFor(
    ConversationItemView personItem,
    Map<String, TicketSummary> ticketsById,
  ) {
    final ticketId =
        personItem.ticketId ?? resolvedPersonTicketIds[personItem.id];
    if (ticketId != null) {
      final ticketRole = ticketsById[ticketId]?.role?.trim();
      if (ticketRole != null && ticketRole.isNotEmpty) return ticketRole;
    }
    return firstRoleNameByOriginPersonId[personItem.id];
  }

  List<ConversationItemView> turnRoleItemsFor(
    RouterChatEntry entry,
    ConversationItemView? entryPerson,
  ) {
    final ticketId = entry.ticketId;
    if (ticketId == null) return const [];
    final allRole = roleItemsByTicket[ticketId];
    if (allRole == null || allRole.isEmpty) return const [];
    if (entryPerson != null) {
      return _roleItemsByTicketAndOrigin[(ticketId, entryPerson.id)] ??
          const [];
    }
    final cached = _unmatchedTurnRolesCache[ticketId];
    if (cached != null) return cached;

    final firstRoleId = allRole.first.id;
    int? cutoff;
    if (_unclaimedUntaggedPersonIds.isNotEmpty) {
      if (!_unclaimedUntaggedSorted) {
        _unclaimedUntaggedPersonIds.sort();
        _unclaimedUntaggedSorted = true;
      }
      final idx = _firstGreaterThan(_unclaimedUntaggedPersonIds, firstRoleId);
      if (idx < _unclaimedUntaggedPersonIds.length) {
        cutoff = _unclaimedUntaggedPersonIds[idx];
      }
    }
    final ticketUnclaimed = _unclaimedPersonIdsByTicket[ticketId];
    if (ticketUnclaimed != null && ticketUnclaimed.isNotEmpty) {
      if (_unclaimedTicketSorted[ticketId] == false) {
        ticketUnclaimed.sort();
        _unclaimedTicketSorted[ticketId] = true;
      }
      final idx = _firstGreaterThan(ticketUnclaimed, firstRoleId);
      if (idx < ticketUnclaimed.length) {
        final cand = ticketUnclaimed[idx];
        if (cutoff == null || cand < cutoff) {
          cutoff = cand;
        }
      }
    }

    final result = cutoff == null
        ? allRole
        : [
            for (final r in allRole)
              if (r.id <= cutoff) r,
          ];
    _unmatchedTurnRolesCache[ticketId] = result;
    return result;
  }
}
