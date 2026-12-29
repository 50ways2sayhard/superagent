import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/search/structured_search_query.dart';
import '../../../data/repositories/ticket_repository.dart';
import '../../../data/sync/connection_session_port.dart';
import '../../../data/sync/hub_sync_coordinator.dart';
import 'ticket_merge.dart';
import 'ticket_search_query.dart';

/// Per-ticket live activity metadata updated by pushed `ticket.activity` events
/// without reallocating [TicketBoardState.tickets].
class TicketLiveActivityMeta extends Equatable {
  final TicketActivity? latestActivity;
  final int activityCount;

  const TicketLiveActivityMeta({this.latestActivity, this.activityCount = 0});

  @override
  List<Object?> get props => [latestActivity, activityCount];
}

/// The connected Hub's tickets, the per-ticket live activity cache, and the
/// sidebar/board filters.
class TicketBoardState extends Equatable {
  final List<TicketSummary> tickets;

  /// Per-ticket worker activity steps (tool calls, interim progress text)
  /// echoed in the main session while workers are running and retained for
  /// inspection once finished.
  final Map<String, List<TicketActivity>> activities;

  /// Per-ticket live latest-activity and activity-count overrides updated by
  /// streamed `ticket.activity` events so [tickets] keeps its reference
  /// identity across activity chunks.
  final Map<String, TicketLiveActivityMeta> liveActivityMeta;
  final String searchQuery;
  final String artifactsSearchQuery;
  final String? selectedProjectScope;
  final Set<String> selectedTicketIds;
  final String? lastToggledTicketId;

  const TicketBoardState({
    this.tickets = const [],
    this.activities = const {},
    this.liveActivityMeta = const {},
    this.searchQuery = '',
    this.artifactsSearchQuery = '',
    this.selectedProjectScope,
    this.selectedTicketIds = const {},
    this.lastToggledTicketId,
  });

  StructuredSearchQuery get parsedSearchQuery =>
      parseTicketSearchQuery(searchQuery);

  List<TicketSummary> get filteredTickets => filteredTicketsAt();

  /// Returns [tickets] filtered by [selectedProjectScope] and [searchQuery],
  /// memoized by [tickets] list identity, filter inputs, and earliest snooze
  /// expiry when the query contains a snooze predicate.
  List<TicketSummary> filteredTicketsAt({int? nowMs}) {
    if (tickets.isEmpty) return const [];
    final scopeFilter = selectedProjectScope?.trim();
    final hasScope = scopeFilter != null && scopeFilter.isNotEmpty;
    final parsed = parsedSearchQuery;
    if (!hasScope && !parsed.hasActiveFilters) {
      return tickets;
    }
    final dependsOnNow = ticketSearchQueryDependsOnNow(parsed);
    final effectiveNow = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    for (var i = _filteredTicketsCache.length - 1; i >= 0; i--) {
      final entry = _filteredTicketsCache[i];
      if (entry.matches(
        tickets: tickets,
        searchQuery: searchQuery,
        selectedProjectScope: selectedProjectScope,
        effectiveNow: effectiveNow,
      )) {
        return entry.result;
      }
    }

    debugTicketBoardFilterComputeCount++;
    int? nextExpiryMs;
    if (dependsOnNow) {
      for (final t in tickets) {
        final until = t.snoozedUntil;
        if (until != null &&
            until > effectiveNow &&
            (nextExpiryMs == null || until < nextExpiryMs)) {
          nextExpiryMs = until;
        }
      }
    }
    final result = List<TicketSummary>.unmodifiable(
      tickets.where((t) {
        if (hasScope && t.projectLabel != scopeFilter) {
          return false;
        }
        return matchesTicketSearchQuery(parsed, t, nowMs: effectiveNow);
      }),
    );
    if (_filteredTicketsCache.length >= _kFilteredTicketsCacheCapacity) {
      _filteredTicketsCache.removeAt(0);
    }
    _filteredTicketsCache.add(
      _FilteredTicketsCacheEntry(
        tickets: tickets,
        searchQuery: searchQuery,
        selectedProjectScope: selectedProjectScope,
        dependsOnNow: dependsOnNow,
        computedAtMs: effectiveNow,
        nextExpiryMs: nextExpiryMs,
        result: result,
      ),
    );
    return result;
  }

  /// Resolves the effective latest worker activity for [ticket] across
  /// [TicketSummary.latestActivity], [liveActivityMeta], and cached
  /// [activities].
  TicketActivity? latestActivityFor(TicketSummary ticket) {
    final live = liveActivityMeta[ticket.id]?.latestActivity;
    final cached = activities[ticket.id];
    final cachedLast = (cached != null && cached.isNotEmpty)
        ? cached.last
        : null;
    TicketActivity? best = ticket.latestActivity;
    if (live != null && (best == null || live.id >= best.id)) {
      best = live;
    }
    if (cachedLast != null && (best == null || cachedLast.id >= best.id)) {
      best = cachedLast;
    }
    return best;
  }

  /// Resolves the effective worker activity count for [ticket] across
  /// [TicketSummary.activityCount], [liveActivityMeta], and cached
  /// [activities].
  int activityCountFor(TicketSummary ticket) {
    final liveCount = liveActivityMeta[ticket.id]?.activityCount ?? 0;
    final cachedCount = activities[ticket.id]?.length ?? 0;
    var best = ticket.activityCount;
    if (liveCount > best) best = liveCount;
    if (cachedCount > best) best = cachedCount;
    return best;
  }

  static final Expando<Map<String, TicketSummary>> _ticketsByIdCache =
      Expando<Map<String, TicketSummary>>('TicketBoardState.ticketsById');

  /// O(1) indexed lookup map for [tickets], lazily built and memoized per
  /// [tickets] list identity.
  Map<String, TicketSummary> get ticketsById {
    if (tickets.isEmpty) return const {};
    final cached = _ticketsByIdCache[tickets];
    if (cached != null) return cached;
    final map = Map<String, TicketSummary>.unmodifiable({
      for (final t in tickets) t.id: t,
    });
    _ticketsByIdCache[tickets] = map;
    return map;
  }

  /// Resolves a raw [TicketSummary] by [id] in O(1) time without merging
  /// [liveActivityMeta] or allocating copies.
  TicketSummary? summaryById(String? id) {
    if (id == null || id.isEmpty) return null;
    return ticketsById[id];
  }

  TicketSummary? byId(String? id) {
    final t = summaryById(id);
    if (t == null) return null;
    final effLatest = latestActivityFor(t);
    final effCount = activityCountFor(t);
    if (effLatest == t.latestActivity && effCount == t.activityCount) {
      return t;
    }
    return t.copyWith(latestActivity: effLatest, activityCount: effCount);
  }

  /// Cached live/recent worker activity steps for [ticketId].
  List<TicketActivity> activitiesFor(String? ticketId) {
    if (ticketId == null || ticketId.isEmpty) return const [];
    return activities[ticketId] ?? const [];
  }

  TicketBoardState copyWith({
    List<TicketSummary>? tickets,
    Map<String, List<TicketActivity>>? activities,
    Map<String, TicketLiveActivityMeta>? liveActivityMeta,
    String? searchQuery,
    String? artifactsSearchQuery,
    String? selectedProjectScope,
    bool clearProjectScope = false,
    Set<String>? selectedTicketIds,
    String? lastToggledTicketId,
    bool clearLastToggledTicketId = false,
  }) {
    return TicketBoardState(
      tickets: tickets ?? this.tickets,
      activities: activities ?? this.activities,
      liveActivityMeta: liveActivityMeta ?? this.liveActivityMeta,
      searchQuery: searchQuery ?? this.searchQuery,
      artifactsSearchQuery: artifactsSearchQuery ?? this.artifactsSearchQuery,
      selectedProjectScope: clearProjectScope
          ? null
          : (selectedProjectScope ?? this.selectedProjectScope),
      selectedTicketIds: selectedTicketIds ?? this.selectedTicketIds,
      lastToggledTicketId: clearLastToggledTicketId
          ? null
          : (lastToggledTicketId ?? this.lastToggledTicketId),
    );
  }

  @override
  List<Object?> get props => [
    tickets,
    activities,
    liveActivityMeta,
    searchQuery,
    artifactsSearchQuery,
    selectedProjectScope,
    selectedTicketIds,
    lastToggledTicketId,
  ];
}

/// Summary of a bulk ticket action (archive, close, or snooze), capturing both
/// succeeded IDs and per-ticket errors for partial-failure reporting.
class BulkTicketActionResult extends Equatable {
  final List<String> succeededIds;
  final Map<String, Object> failedErrors;

  const BulkTicketActionResult({
    this.succeededIds = const [],
    this.failedErrors = const {},
  });

  int get totalCount => succeededIds.length + failedErrors.length;
  int get succeededCount => succeededIds.length;
  int get failedCount => failedErrors.length;
  bool get hasFailures => failedErrors.isNotEmpty;
  bool get isPartialFailure =>
      succeededIds.isNotEmpty && failedErrors.isNotEmpty;

  @override
  List<Object?> get props => [succeededIds, failedErrors];
}

class _FilteredTicketsCacheEntry {
  final List<TicketSummary> tickets;
  final String searchQuery;
  final String? selectedProjectScope;
  final bool dependsOnNow;
  final int computedAtMs;
  final int? nextExpiryMs;
  final List<TicketSummary> result;

  const _FilteredTicketsCacheEntry({
    required this.tickets,
    required this.searchQuery,
    required this.selectedProjectScope,
    required this.dependsOnNow,
    required this.computedAtMs,
    required this.nextExpiryMs,
    required this.result,
  });

  bool matches({
    required List<TicketSummary> tickets,
    required String searchQuery,
    required String? selectedProjectScope,
    required int effectiveNow,
  }) {
    if (!identical(this.tickets, tickets) ||
        this.searchQuery != searchQuery ||
        this.selectedProjectScope != selectedProjectScope) {
      return false;
    }
    if (!dependsOnNow) return true;
    if (effectiveNow < computedAtMs) return false;
    final expiry = nextExpiryMs;
    if (expiry != null && effectiveNow >= expiry) return false;
    return true;
  }
}

const int _kFilteredTicketsCacheCapacity = 8;
final List<_FilteredTicketsCacheEntry> _filteredTicketsCache =
    <_FilteredTicketsCacheEntry>[];

/// Counter incremented on each [TicketBoardState.filteredTickets] cache miss.
/// Intended for test verification of filter memoization.
int debugTicketBoardFilterComputeCount = 0;

/// Clears the [TicketBoardState.filteredTickets] memoization cache and resets
/// [debugTicketBoardFilterComputeCount]. Intended for tests.
void debugResetTicketBoardFilterCache() {
  _filteredTicketsCache.clear();
  debugTicketBoardFilterComputeCount = 0;
}

/// Shared store for tickets and their live activity.
///
/// Several blocs write here: `MainSessionBloc` loads the list on every sync
/// (its router reconcile needs the fresh list first) and after asks/replies,
/// `TicketDetailBloc` merges the open ticket's activity and phase. Writers
/// touch only the tickets they fetched ([mergeActivities],
/// [applyActivityChanges], [patchPhase]), so concurrent polls do not undo
/// each other. Clears tickets and activity when the session ends; the
/// filters survive a reconnect.
class TicketBoardCubit extends Cubit<TicketBoardState> {
  /// Journal kinds that carry a ticket id without changing anything this list
  /// renders: streamed worker activity and ticket conversation messages.
  static const _nonListKinds = {'ticket.activity', 'conversation'};

  static final Object _defaultArchiveViewOwner = Object();
  static final Object _defaultPinnedTicketOwner = Object();

  final ConnectionSessionPort _connection;
  late final HubSyncCoordinator _sync;
  int _listVersion = 0;
  int _syncEpoch = 0;
  int _resetEpoch = 0;
  final Set<Object> _archiveViewOwners = <Object>{};
  final Map<Object, Set<String>> _pinnedTicketIdsByOwner =
      <Object, Set<String>>{};
  bool _archivedLoaded = false;
  bool _refreshInFlight = false;
  bool _currentRefreshIncludeArchived = false;
  bool _batchIncludeArchived = false;
  bool? _queuedRefreshIncludeArchived;
  bool _queuedRefreshHasExplicit = false;
  TicketRepository? _queuedRefreshRepo;
  final List<({Completer<List<TicketSummary>> completer, bool bestEffort})>
  _queuedRefreshWaiters = [];

  TicketBoardCubit({required ConnectionSessionPort connection})
    : _connection = connection,
      super(const TicketBoardState()) {
    _sync = HubSyncCoordinator(
      sessionPort: connection,
      autoRefreshOnChange: false,
      onSync: (session, {required fresh}) {
        _syncEpoch++;
        if (fresh) {
          _archivedLoaded = false;
        }
      },
      onReset: () {
        _syncEpoch++;
        _resetEpoch++;
        _archivedLoaded = false;
        _currentRefreshIncludeArchived = false;
        _batchIncludeArchived = false;
        _queuedRefreshIncludeArchived = null;
        _queuedRefreshHasExplicit = false;
        _queuedRefreshRepo = null;
        emit(
          TicketBoardState(
            searchQuery: state.searchQuery,
            selectedProjectScope: state.selectedProjectScope,
          ),
        );
        if (_queuedRefreshWaiters.isNotEmpty) {
          final pending = List.of(_queuedRefreshWaiters);
          _queuedRefreshWaiters.clear();
          for (final w in pending) {
            if (!w.completer.isCompleted) {
              w.completer.complete(state.tickets);
            }
          }
        }
      },
      changeFilter: (event) {
        if (event.kind == 'ticket.activity') {
          return event.ticketId != null && event.activity != null;
        }
        if (event.kind == 'snooze' || event.kind == 'ticket') return true;
        if (event.ticketId == null) return false;
        return !_nonListKinds.contains(event.kind);
      },
      onChange: (event, session) {
        if (isClosed) return;
        if (event.kind == 'ticket.activity') {
          if (event.ticketId != null && event.activity != null) {
            _applyPushedActivity(event.ticketId!, event.activity!);
          }
          return;
        }
        unawaited(_sync.requestCoalescedRefresh());
      },
      onRefresh: (session) async {
        final repo = session.repositories?.tickets;
        if (repo == null) return;
        await _runCoalescedRefresh(
          repo: repo,
          includeArchived: shouldIncludeArchived,
          bestEffort: true,
        );
      },
    );
  }

  bool get _boardArchiveVisible => _archiveViewOwners.isNotEmpty;

  /// Whether archived tickets should be included in refreshes (true when the
  /// board archive view is visible or the search query requests archived items).
  bool get shouldIncludeArchived =>
      _boardArchiveVisible ||
      ticketSearchQueryRequestsArchived(state.parsedSearchQuery);

  /// Whether the currently stored ticket list includes archived tickets.
  bool get archivedLoaded => _archivedLoaded;

  /// Pins [ticketId] (typically the currently open detail ticket) so subsequent
  /// `includeArchived: false` refreshes preserve its summary instead of
  /// evicting an archived open ticket.
  void setPinnedTicketId(String? ticketId) {
    setPinnedTicketIds(
      ticketId == null ? const <String>[] : <String>[ticketId],
      owner: _defaultPinnedTicketOwner,
    );
  }

  /// Whether [ticketId] is currently pinned by any owner (for example, the open
  /// detail inspector or Main Session's `routerHistory`).
  bool isTicketPinned(String ticketId) {
    if (ticketId.isEmpty) return false;
    for (final ids in _pinnedTicketIdsByOwner.values) {
      if (ids.contains(ticketId)) return true;
    }
    return false;
  }

  /// Registers [ticketIds] pinned by [owner] so subsequent
  /// `includeArchived: false` refreshes preserve their summaries. Non-default
  /// owners (such as `MainSessionBloc`'s `routerHistory`) only preserve
  /// archived summaries so live tickets archived externally are not kept stale.
  void setPinnedTicketIds(Iterable<String> ticketIds, {required Object owner}) {
    final ids = ticketIds.where((id) => id.isNotEmpty).toSet();
    if (ids.isEmpty) {
      _pinnedTicketIdsByOwner.remove(owner);
    } else {
      _pinnedTicketIdsByOwner[owner] = ids;
    }
  }

  /// Merges pinned ticket summaries into [tickets] when [includedArchived] is
  /// false, using [previousById] (falling back to current state) to preserve
  /// summaries that would otherwise be evicted by a non-archived fetch.
  List<TicketSummary> preservePinnedTickets(
    List<TicketSummary> tickets, {
    required bool includedArchived,
    Map<String, TicketSummary>? previousById,
  }) {
    if (includedArchived || _pinnedTicketIdsByOwner.isEmpty) {
      return tickets;
    }
    final incomingIds = {for (final t in tickets) t.id};
    final addedIds = <String>{};
    List<TicketSummary>? extended;
    for (final entry in _pinnedTicketIdsByOwner.entries) {
      final preserveAny = identical(entry.key, _defaultPinnedTicketOwner);
      for (final id in entry.value) {
        if (incomingIds.contains(id) || addedIds.contains(id)) continue;
        final preserved = previousById?[id] ?? state.summaryById(id);
        if (preserved != null && (preserveAny || preserved.phase.isArchived)) {
          extended ??= List<TicketSummary>.of(tickets);
          extended.add(preserved);
          addedIds.add(id);
        }
      }
    }
    return extended ?? tickets;
  }

  /// Notifies the cubit whether a board archive view (`kanban`, `list`, or
  /// `deps`) is active for [owner]. When entering archive view before archived
  /// tickets are loaded, triggers an on-demand `includeArchived: true` refresh.
  void setArchiveViewActive(bool active, {Object? owner}) {
    final token = owner ?? _defaultArchiveViewOwner;
    final changed = active
        ? _archiveViewOwners.add(token)
        : _archiveViewOwners.remove(token);
    if (!changed) return;
    if (active && _boardArchiveVisible && !_archivedLoaded && _repo != null) {
      unawaited(ensureArchivedLoaded());
    }
  }

  /// Triggers an on-demand `includeArchived: true` refresh when archived
  /// tickets are not yet loaded and no archive-inclusive refresh is already
  /// in flight or queued.
  Future<void> ensureArchivedLoaded([TicketRepository? repo]) async {
    final active = repo ?? _repo;
    if (active == null || _archivedLoaded) return;
    if (_refreshInFlight &&
        (_currentRefreshIncludeArchived ||
            _queuedRefreshIncludeArchived == true)) {
      return;
    }
    try {
      await refresh(active, true);
    } catch (_) {}
  }

  TicketRepository? get _repo =>
      _connection.currentSession.repositories?.tickets;

  void _applyPushedActivity(String ticketId, TicketActivity activity) {
    final prevList = state.activities[ticketId] ?? const <TicketActivity>[];
    final hadIdBefore = prevList.any((a) => a.id == activity.id);
    final nextActivities = mergeTicketActivities(state.activities, ticketId, [
      activity,
    ]);
    final nextList = nextActivities[ticketId] ?? const <TicketActivity>[];

    final matchedTicket = state.summaryById(ticketId);

    var metaChanged = false;
    Map<String, TicketLiveActivityMeta> nextMeta = state.liveActivityMeta;
    if (matchedTicket != null) {
      final prevMeta = state.liveActivityMeta[ticketId];
      final prevLatest = state.latestActivityFor(matchedTicket);
      final prevCount = state.activityCountFor(matchedTicket);
      final isNewId =
          !hadIdBefore && (prevLatest == null || activity.id > prevLatest.id);
      final nextCountBase = isNewId ? prevCount + 1 : prevCount;
      final nextCount = nextList.length > nextCountBase
          ? nextList.length
          : nextCountBase;
      final nextLatest = prevLatest == null || activity.id >= prevLatest.id
          ? activity
          : prevLatest;
      final nextEntry = TicketLiveActivityMeta(
        latestActivity: nextLatest,
        activityCount: nextCount,
      );
      if (prevMeta != nextEntry &&
          (nextLatest != matchedTicket.latestActivity ||
              nextCount != matchedTicket.activityCount)) {
        metaChanged = true;
        nextMeta = Map<String, TicketLiveActivityMeta>.unmodifiable({
          ...state.liveActivityMeta,
          ticketId: nextEntry,
        });
      }
    }

    if (identical(nextActivities, state.activities) && !metaChanged) {
      return;
    }
    emit(
      state.copyWith(activities: nextActivities, liveActivityMeta: nextMeta),
    );
  }

  TicketBoardState _pruneSelection(TicketBoardState candidate) {
    if (candidate.selectedTicketIds.isEmpty &&
        candidate.lastToggledTicketId == null) {
      return candidate;
    }
    final visibleIds = {for (final t in candidate.filteredTickets) t.id};
    final pruned = candidate.selectedTicketIds.isEmpty
        ? candidate.selectedTicketIds
        : Set<String>.unmodifiable(
            candidate.selectedTicketIds.where(visibleIds.contains),
          );
    final clearAnchor =
        candidate.lastToggledTicketId != null &&
        !visibleIds.contains(candidate.lastToggledTicketId);
    if (pruned.length == candidate.selectedTicketIds.length && !clearAnchor) {
      return candidate;
    }
    return candidate.copyWith(
      selectedTicketIds: pruned,
      clearLastToggledTicketId: clearAnchor,
    );
  }

  void searchChanged(String query) {
    emit(_pruneSelection(state.copyWith(searchQuery: query)));
    if (ticketSearchQueryRequestsArchived(state.parsedSearchQuery) &&
        !_archivedLoaded &&
        _repo != null) {
      unawaited(ensureArchivedLoaded());
    }
  }

  void artifactsSearchChanged(String query) =>
      emit(state.copyWith(artifactsSearchQuery: query));

  void projectScopeChanged(String? scope) {
    final s = scope?.trim();
    emit(
      _pruneSelection(
        state.copyWith(
          selectedProjectScope: s,
          clearProjectScope: s == null || s.isEmpty,
        ),
      ),
    );
  }

  /// Fetches the ticket list from [repo] (or the active session repository),
  /// stores and returns it. Concurrent refreshes coalesce so an
  /// `includeArchived: true` request is never downgraded to `false`.
  Future<List<TicketSummary>> refresh([
    TicketRepository? repo,
    bool? includeArchived,
  ]) async {
    final active = repo ?? _repo;
    if (active == null) return state.tickets;
    return _runCoalescedRefresh(
      repo: active,
      includeArchived: includeArchived ?? shouldIncludeArchived,
    );
  }

  Future<List<TicketSummary>> _runCoalescedRefresh({
    required TicketRepository repo,
    required bool includeArchived,
    bool bestEffort = false,
  }) {
    final completer = Completer<List<TicketSummary>>();
    if (_refreshInFlight) {
      _batchIncludeArchived = _batchIncludeArchived || includeArchived;
      _queuedRefreshIncludeArchived =
          (_queuedRefreshIncludeArchived ?? false) ||
          includeArchived ||
          _batchIncludeArchived;
      _queuedRefreshHasExplicit = _queuedRefreshHasExplicit || !bestEffort;
      _queuedRefreshRepo = repo;
      _queuedRefreshWaiters.add((completer: completer, bestEffort: bestEffort));
      return completer.future;
    }
    _refreshInFlight = true;
    _batchIncludeArchived = includeArchived;
    unawaited(
      _executeRefreshLoop(
        initialRepo: repo,
        initialIncludeArchived: includeArchived,
        initialHasExplicit: !bestEffort,
        initialWaiters: [(completer: completer, bestEffort: bestEffort)],
      ),
    );
    return completer.future;
  }

  Future<void> _executeRefreshLoop({
    required TicketRepository initialRepo,
    required bool initialIncludeArchived,
    required bool initialHasExplicit,
    required List<({Completer<List<TicketSummary>> completer, bool bestEffort})>
    initialWaiters,
  }) async {
    var activeRepo = initialRepo;
    var currentIncludeArchived = initialIncludeArchived;
    var currentHasExplicit = initialHasExplicit;
    var currentWaiters = initialWaiters;
    try {
      while (!isClosed) {
        _currentRefreshIncludeArchived = currentIncludeArchived;
        final syncEpoch = _syncEpoch;
        final resetEpoch = _resetEpoch;
        Object? waveError;
        StackTrace? waveStack;
        try {
          final fetched = await activeRepo.tickets(
            includeArchived: currentIncludeArchived,
          );
          if (!isClosed) {
            final stillValid = currentHasExplicit
                ? resetEpoch == _resetEpoch
                : syncEpoch == _syncEpoch;
            if (stillValid) {
              _storeTickets(fetched, includedArchived: currentIncludeArchived);
            }
          }
        } catch (e, st) {
          waveError = e;
          waveStack = st;
        }

        final snapshot = state.tickets;
        for (final w in currentWaiters) {
          if (w.completer.isCompleted) continue;
          if (waveError != null && !w.bestEffort) {
            w.completer.completeError(
              waveError,
              waveStack ?? StackTrace.current,
            );
          } else {
            w.completer.complete(snapshot);
          }
        }

        if (isClosed) break;
        final nextIncludeArchived = _queuedRefreshIncludeArchived;
        if (nextIncludeArchived == null && _queuedRefreshWaiters.isEmpty) {
          break;
        }
        _queuedRefreshIncludeArchived = null;
        activeRepo = _queuedRefreshRepo ?? activeRepo;
        _queuedRefreshRepo = null;
        currentHasExplicit = _queuedRefreshHasExplicit;
        _queuedRefreshHasExplicit = false;
        currentWaiters = List.of(_queuedRefreshWaiters);
        _queuedRefreshWaiters.clear();
        currentIncludeArchived =
            _batchIncludeArchived ||
            (nextIncludeArchived ?? false) ||
            shouldIncludeArchived;
        _batchIncludeArchived = currentIncludeArchived;
      }
    } finally {
      _refreshInFlight = false;
      _currentRefreshIncludeArchived = false;
      _batchIncludeArchived = false;
      _queuedRefreshIncludeArchived = null;
      _queuedRefreshHasExplicit = false;
      _queuedRefreshRepo = null;
      final remaining = List.of(_queuedRefreshWaiters);
      _queuedRefreshWaiters.clear();
      for (final w in remaining) {
        if (!w.completer.isCompleted) {
          w.completer.complete(state.tickets);
        }
      }
    }
  }

  /// Starts a backlog ticket and refreshes the board list.
  Future<TicketSummary?> startBacklogTicket(String ticketId) async {
    final repo = _repo;
    if (repo == null) return null;
    final started = await repo.startTicket(ticketId);
    if (!isClosed) {
      await refresh(repo);
    }
    return started;
  }

  /// Whether [ticket] is eligible to be snoozed.
  ///
  /// Only active `needsPerson` tickets can be snoozed because non-`needsPerson`
  /// columns do not render an unsnooze affordance.
  static bool canSnoozeTicket(TicketSummary ticket) =>
      !ticket.phase.isInactive && ticket.phase.needsPerson;

  void _assertTicketSnoozeable(String ticketId, int? snoozedUntil) {
    if (snoozedUntil == null) return;
    final ticket = state.summaryById(ticketId);
    if (ticket != null && !canSnoozeTicket(ticket)) {
      throw const SuperAgentApiException(409, '仅「待你决定」中的工单支持暂缓提醒');
    }
  }

  /// Sets or clears snooze on a ticket/plan/question and notifies subscribers.
  Future<void> setSnooze({
    required String targetKind,
    required String targetId,
    int? snoozedUntil,
  }) async {
    final repo = _repo;
    if (repo == null) return;
    if (targetKind == 'ticket') {
      _assertTicketSnoozeable(targetId, snoozedUntil);
    }
    await repo.setSnooze(
      targetKind: targetKind,
      targetId: targetId,
      snoozedUntil: snoozedUntil,
    );
    _connection.emitLocalChange(
      HubChangeEvent(
        kind: 'snooze',
        ticketId: targetKind == 'ticket' ? targetId : null,
        planId: targetKind == 'plan' ? int.tryParse(targetId) : null,
      ),
    );
  }

  void toggleTicketSelection(String ticketId) {
    final next = Set<String>.of(state.selectedTicketIds);
    if (!next.remove(ticketId)) {
      next.add(ticketId);
    }
    emit(
      state.copyWith(
        selectedTicketIds: Set<String>.unmodifiable(next),
        lastToggledTicketId: ticketId,
      ),
    );
  }

  void selectTicketRange(
    String ticketId,
    List<String> orderedVisibleTicketIds,
  ) {
    final anchor = state.lastToggledTicketId;
    if (anchor == null || orderedVisibleTicketIds.isEmpty) {
      toggleTicketSelection(ticketId);
      return;
    }
    final startIdx = orderedVisibleTicketIds.indexOf(anchor);
    final endIdx = orderedVisibleTicketIds.indexOf(ticketId);
    if (startIdx < 0 || endIdx < 0) {
      toggleTicketSelection(ticketId);
      return;
    }
    final lo = startIdx < endIdx ? startIdx : endIdx;
    final hi = startIdx < endIdx ? endIdx : startIdx;
    final next = Set<String>.of(state.selectedTicketIds);
    for (var i = lo; i <= hi; i++) {
      next.add(orderedVisibleTicketIds[i]);
    }
    emit(
      state.copyWith(
        selectedTicketIds: Set<String>.unmodifiable(next),
        lastToggledTicketId: ticketId,
      ),
    );
  }

  void selectAllVisibleTickets(Iterable<String> visibleTicketIds) {
    final ids = visibleTicketIds.toSet();
    if (ids.isEmpty) return;
    emit(
      state.copyWith(
        selectedTicketIds: Set<String>.unmodifiable(ids),
        lastToggledTicketId: ids.last,
      ),
    );
  }

  void clearTicketSelection() {
    if (state.selectedTicketIds.isEmpty && state.lastToggledTicketId == null) {
      return;
    }
    emit(
      state.copyWith(
        selectedTicketIds: const <String>{},
        clearLastToggledTicketId: true,
      ),
    );
  }

  Future<BulkTicketActionResult> _runBulkTicketAction(
    Iterable<String> ticketIds,
    Future<void> Function(TicketRepository repo, String ticketId) operation, {
    String? localChangeKind,
  }) async {
    final repo = _repo;
    final uniqueIds = <String>[];
    final seen = <String>{};
    for (final id in ticketIds) {
      if (id.isNotEmpty && seen.add(id)) {
        uniqueIds.add(id);
      }
    }
    if (repo == null || uniqueIds.isEmpty) {
      return const BulkTicketActionResult();
    }

    final succeeded = <String>[];
    final failed = <String, Object>{};
    for (final id in uniqueIds) {
      try {
        await operation(repo, id);
        succeeded.add(id);
      } catch (e) {
        failed[id] = e;
      }
    }

    if (!isClosed && succeeded.isNotEmpty) {
      final remaining = Set<String>.of(state.selectedTicketIds)
        ..removeAll(succeeded);
      final clearAnchor =
          state.lastToggledTicketId != null &&
          !remaining.contains(state.lastToggledTicketId);
      emit(
        state.copyWith(
          selectedTicketIds: Set<String>.unmodifiable(remaining),
          clearLastToggledTicketId: clearAnchor,
        ),
      );
      if (localChangeKind != null) {
        _connection.emitLocalChange(HubChangeEvent(kind: localChangeKind));
      }
      try {
        await refresh(repo);
      } catch (_) {
        // Best-effort refresh; callers still get accurate per-ticket outcomes.
      }
    }

    return BulkTicketActionResult(
      succeededIds: List<String>.unmodifiable(succeeded),
      failedErrors: Map<String, Object>.unmodifiable(failed),
    );
  }

  /// Archives [ticketIds] in bulk, continuing past individual failures and
  /// returning succeeded and failed ticket outcomes.
  Future<BulkTicketActionResult> bulkArchiveTickets(
    Iterable<String> ticketIds, {
    String? reason,
  }) => _runBulkTicketAction(
    ticketIds,
    (repo, id) => repo.archiveTicket(ticketId: id, reason: reason),
    localChangeKind: 'ticket',
  );

  /// Unarchives [ticketIds] in bulk (for example, from an Undo toast),
  /// continuing past individual failures and returning succeeded and failed
  /// ticket outcomes.
  Future<BulkTicketActionResult> bulkUnarchiveTickets(
    Iterable<String> ticketIds,
  ) => _runBulkTicketAction(
    ticketIds,
    (repo, id) => repo.unarchiveTicket(ticketId: id),
    localChangeKind: 'ticket',
  );

  /// Closes [ticketIds] in bulk, continuing past individual failures and
  /// returning succeeded and failed ticket outcomes.
  Future<BulkTicketActionResult> bulkCloseTickets(
    Iterable<String> ticketIds, {
    String? reason,
  }) => _runBulkTicketAction(
    ticketIds,
    (repo, id) => repo.closeTicket(ticketId: id, reason: reason),
    localChangeKind: 'ticket',
  );

  /// Snoozes (or unsnoozes when [snoozedUntil] is null) [ticketIds] in bulk,
  /// continuing past individual failures and returning succeeded and failed
  /// ticket outcomes.
  ///
  /// Only active `needsPerson` tickets can be snoozed because non-`needsPerson`
  /// columns do not render an unsnooze affordance.
  Future<BulkTicketActionResult> bulkSnoozeTickets(
    Iterable<String> ticketIds, {
    required int? snoozedUntil,
  }) => _runBulkTicketAction(ticketIds, (repo, id) async {
    _assertTicketSnoozeable(id, snoozedUntil);
    await repo.setSnooze(
      targetKind: 'ticket',
      targetId: id,
      snoozedUntil: snoozedUntil,
    );
  }, localChangeKind: 'snooze');

  /// Count of full-list writes; a poll captures it and hands it to
  /// [replaceTickets] so a list derived from an older snapshot never
  /// overwrites one written meanwhile (by a push refresh or another loader).
  int get listVersion => _listVersion;

  void _storeTickets(List<TicketSummary> tickets, {bool? includedArchived}) {
    _listVersion++;
    if (includedArchived != null) {
      _archivedLoaded = includedArchived;
    }
    final nextTickets = preservePinnedTickets(
      tickets,
      includedArchived: includedArchived == true,
    );
    emit(_pruneSelection(state.copyWith(tickets: nextTickets)));
  }

  /// Merges specifically fetched tickets (for example a ticket fetched via
  /// `ticketIds` after archiving) into the current list without replacing
  /// unrelated tickets.
  void upsertTickets(List<TicketSummary> incoming) {
    if (incoming.isEmpty) return;
    final next = List<TicketSummary>.of(state.tickets);
    for (final t in incoming) {
      final idx = next.indexWhere((x) => x.id == t.id);
      if (idx >= 0) {
        next[idx] = t;
      } else {
        next.add(t);
      }
    }
    _listVersion++;
    emit(_pruneSelection(state.copyWith(tickets: next)));
  }

  /// Applies a full list a poll derived from the [listVersion] snapshot.
  /// Skipped when a full list was written since that snapshot — the newer one
  /// is authoritative, and overwriting it could drop a just-created ticket the
  /// poll never saw.
  void replaceTickets(
    List<TicketSummary> tickets, {
    int? ifVersion,
    bool? includedArchived,
  }) {
    if (ifVersion != null && ifVersion != _listVersion) return;
    if (identical(tickets, state.tickets)) return;
    _storeTickets(tickets, includedArchived: includedArchived ?? false);
  }

  /// Sets [ticketId]'s phase (and ended/archived metadata) so badges track a run
  /// without waiting for a full list refresh.
  void patchPhase(
    String ticketId,
    TicketPhase phase,
    String? endedReason, {
    String? archivedReason,
    String? statusReason,
    bool clearStatusReason = false,
    int? retryAt,
  }) {
    emit(
      _pruneSelection(
        state.copyWith(
          tickets: [
            for (final t in state.tickets)
              t.id == ticketId
                  ? ticketWithPhase(
                      t,
                      phase,
                      endedReason,
                      archivedReason: archivedReason,
                      statusReason: statusReason,
                      clearStatusReason: clearStatusReason,
                      retryAt: retryAt,
                    )
                  : t,
          ],
        ),
      ),
    );
  }

  void mergeActivities(
    String ticketId,
    List<TicketActivity> incoming, {
    bool replace = false,
  }) {
    final next = mergeTicketActivities(
      state.activities,
      ticketId,
      incoming,
      replace: replace,
    );
    if (!identical(next, state.activities)) {
      emit(state.copyWith(activities: next));
    }
  }

  /// Applies the entries a poll changed between [before] (the snapshot it
  /// started from) and [after], leaving other tickets' entries — possibly
  /// written meanwhile by another poll — untouched.
  void applyActivityChanges(
    Map<String, List<TicketActivity>> before,
    Map<String, List<TicketActivity>> after,
  ) {
    if (identical(before, after)) return;
    final next = Map<String, List<TicketActivity>>.of(state.activities);
    var changed = false;
    for (final id in {...before.keys, ...after.keys}) {
      final b = before[id];
      final a = after[id];
      if (identical(a, b)) continue;
      changed = true;
      if (a == null) {
        next.remove(id);
      } else {
        next[id] = a;
      }
    }
    if (changed) {
      emit(
        state.copyWith(
          activities: Map<String, List<TicketActivity>>.unmodifiable(next),
        ),
      );
    }
  }

  @override
  Future<void> close() async {
    await _sync.dispose();
    return super.close();
  }
}
