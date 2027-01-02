import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../data/repositories/hub_repositories.dart';
import '../../../data/sync/connection_session_port.dart';
import '../../../data/sync/hub_sync_coordinator.dart';
import '../../tickets/state/ticket_board_cubit.dart';
import '../../tickets/state/ticket_detail_bloc.dart';
import 'router_sync.dart';
import 'service_notice.dart';

/// The Router conversation: the GUI's router cards (persisted per Hub) and
/// the Hub's main-session conversation stream.
class MainSessionState extends Equatable {
  final List<RouterChatEntry> routerHistory;
  final List<ConversationItemView> conversationItems;
  final int conversationCursor;
  final bool initialLoaded;
  final bool hasMoreOlder;
  final bool loadingOlder;
  final int remainingOlderCount;

  /// An ask or reply is in flight.
  final bool sending;
  final String? failedDraftText;
  final int failedDraftNonce;
  final List<String> lastFileWarnings;

  const MainSessionState({
    this.routerHistory = const [],
    this.conversationItems = const [],
    this.conversationCursor = 0,
    this.initialLoaded = false,
    this.hasMoreOlder = false,
    this.loadingOlder = false,
    this.remainingOlderCount = 0,
    this.sending = false,
    this.failedDraftText,
    this.failedDraftNonce = 0,
    this.lastFileWarnings = const [],
  });

  MainSessionState copyWith({
    List<RouterChatEntry>? routerHistory,
    List<ConversationItemView>? conversationItems,
    int? conversationCursor,
    bool? initialLoaded,
    bool? hasMoreOlder,
    bool? loadingOlder,
    int? remainingOlderCount,
    bool? sending,
    String? failedDraftText,
    bool clearFailedDraft = false,
    int? failedDraftNonce,
    List<String>? lastFileWarnings,
  }) {
    return MainSessionState(
      routerHistory: routerHistory ?? this.routerHistory,
      conversationItems: conversationItems ?? this.conversationItems,
      conversationCursor: conversationCursor ?? this.conversationCursor,
      initialLoaded: initialLoaded ?? this.initialLoaded,
      hasMoreOlder: hasMoreOlder ?? this.hasMoreOlder,
      loadingOlder: loadingOlder ?? this.loadingOlder,
      remainingOlderCount: remainingOlderCount ?? this.remainingOlderCount,
      sending: sending ?? this.sending,
      failedDraftText: clearFailedDraft
          ? null
          : (failedDraftText ?? this.failedDraftText),
      failedDraftNonce: failedDraftNonce ?? this.failedDraftNonce,
      lastFileWarnings: lastFileWarnings ?? this.lastFileWarnings,
    );
  }

  @override
  List<Object?> get props => [
    routerHistory,
    conversationItems,
    conversationCursor,
    initialLoaded,
    hasMoreOlder,
    loadingOlder,
    remainingOlderCount,
    sending,
    failedDraftText,
    failedDraftNonce,
    lastFileWarnings,
  ];
}

sealed class MainSessionEvent extends Equatable {
  const MainSessionEvent();

  @override
  List<Object?> get props => [];
}

/// Sends [text] to the Router. [scope] defaults to the board's selected
/// project scope.
final class MainSessionAskSubmitted extends MainSessionEvent {
  final String text;
  final String? draftText;
  final String? scope;
  final String? requestId;
  final int? replyToId;
  final bool fork;
  final List<ImageAttachmentView> images;
  final String? permissionMode;
  final String? sandboxPolicy;
  final String? effort;

  const MainSessionAskSubmitted({
    required this.text,
    this.draftText,
    this.scope,
    this.requestId,
    this.replyToId,
    this.fork = false,
    this.images = const [],
    this.permissionMode,
    this.sandboxPolicy,
    this.effort,
  });

  @override
  List<Object?> get props => [
    text,
    draftText,
    scope,
    requestId,
    replyToId,
    fork,
    images,
    permissionMode,
    sandboxPolicy,
    effort,
  ];
}

/// Replies on [ticketId] (reopening it first when [reopen]).
final class MainSessionReplySubmitted extends MainSessionEvent {
  final String ticketId;
  final String text;
  final String? draftText;
  final bool reopen;
  final String? requestId;
  final int? replyToId;
  final String? to;
  final List<ImageAttachmentView> images;
  final String? permissionMode;
  final String? sandboxPolicy;
  final String? effort;
  final bool clearPermissionMode;
  final bool clearSandboxPolicy;
  final bool clearEffort;

  const MainSessionReplySubmitted({
    required this.ticketId,
    required this.text,
    this.draftText,
    this.reopen = false,
    this.requestId,
    this.replyToId,
    this.to,
    this.images = const [],
    this.permissionMode,
    this.sandboxPolicy,
    this.effort,
    this.clearPermissionMode = false,
    this.clearSandboxPolicy = false,
    this.clearEffort = false,
  });

  @override
  List<Object?> get props => [
    ticketId,
    text,
    draftText,
    reopen,
    requestId,
    replyToId,
    to,
    images,
    permissionMode,
    sandboxPolicy,
    effort,
    clearPermissionMode,
    clearSandboxPolicy,
    clearEffort,
  ];
}

final class MainSessionHistoryCleared extends MainSessionEvent {
  const MainSessionHistoryCleared();
}

/// Fired by the poll timer: pulls the conversation stream and live activity
/// for tickets on router cards and in the conversation.
final class MainSessionPolled extends MainSessionEvent {
  final Completer<void>? _done;

  const MainSessionPolled([this._done]);
}

/// Loads the next older page of conversation items before the oldest loaded id.
final class MainSessionOlderRequested extends MainSessionEvent {
  const MainSessionOlderRequested();
}

/// Optimistically updates a control proposal card's status in the loaded
/// conversation stream immediately after confirm/cancel completes.
final class MainSessionProposalResolved extends MainSessionEvent {
  final ControlProposalCardMeta proposal;

  const MainSessionProposalResolved(this.proposal);

  @override
  List<Object?> get props => [proposal];
}

/// Optimistically updates a question card's status and answers in-place inside
/// the loaded main-session conversation stream immediately after submit/dismiss.
final class MainSessionQuestionResolved extends MainSessionEvent {
  final QuestionCardMeta question;

  const MainSessionQuestionResolved(this.question);

  @override
  List<Object?> get props => [question];
}

/// Re-reads the loaded main-session rows that carry question cards. The Hub
/// settles a question outside this client's own actions (a human reply to the
/// ticket, the ticket ending, a newer question superseding it) and pushes a
/// `question` change for each settlement; the cursor poll never revisits an
/// already-loaded row, so without this the card keeps its interactive controls
/// and answering it only fails with "already dismissed". [questionId] narrows
/// the re-read to a card this client already shows; [to] skips another
/// channel's stream.
final class MainSessionQuestionRefreshRequested extends MainSessionEvent {
  final String? questionId;
  final String? to;

  const MainSessionQuestionRefreshRequested({this.questionId, this.to});

  @override
  List<Object?> get props => [questionId, to];
}

final class _MainSessionSynced extends MainSessionEvent {
  final bool fresh;

  const _MainSessionSynced({required this.fresh});

  @override
  List<Object?> get props => [fresh];
}

final class _MainSessionReset extends MainSessionEvent {
  const _MainSessionReset();
}

/// Talks to the Router (ask, reply), keeps router cards and the conversation
/// stream in step with the Hub, and persists the cards per Hub.
///
/// Follows [ConnectionBloc]: on a fresh session it loads the stored cards and
/// reconciles them against the Hub; on every later sync it re-reconciles the
/// current ones. Loads the ticket list into [TicketBoardCubit] and writes only
/// the activity entries it fetched. Leaves the open ticket's own activity to
/// [TicketDetailBloc], and asks it to reload after a reply.
class MainSessionBloc extends Bloc<MainSessionEvent, MainSessionState> {
  static const int defaultInitialPageSize = 30;
  static const int defaultOlderPageSize = 20;

  final ConnectionSessionPort _connection;
  final TicketBoardCubit _board;
  final TicketDetailBloc _detail;
  final int initialPageSize;
  final int olderPageSize;

  /// Fast fallback interval between conversation/activity pulls when the
  /// WebSocket is disconnected; null disables polling (tests, since a periodic
  /// timer never lets `pumpAndSettle` return).
  final Duration? pollInterval;

  /// Relaxed catch-up interval used when the WebSocket is connected.
  final Duration? connectedPollInterval;
  final RouterSync _routerSync = RouterSync();
  final Object _routerHistoryPinOwner = Object();
  late final HubSyncCoordinator _sync;
  int _reqCounter = 0;
  int _sessionEpoch = 0;
  int _failedDraftNonce = 0;
  int _historyClearEpoch = 0;

  MainSessionBloc({
    required ConnectionSessionPort connection,
    required this._board,
    required this._detail,
    this.pollInterval,
    this.connectedPollInterval,
    this.initialPageSize = defaultInitialPageSize,
    this.olderPageSize = defaultOlderPageSize,
  }) : assert(initialPageSize > 0),
       assert(olderPageSize > 0),
       _connection = connection,
       super(const MainSessionState()) {
    on<MainSessionAskSubmitted>(_onAskSubmitted);
    on<MainSessionReplySubmitted>(_onReplySubmitted);
    on<MainSessionHistoryCleared>(_onHistoryCleared);
    on<MainSessionPolled>(_onPolled);
    on<MainSessionOlderRequested>(_onOlderRequested);
    on<MainSessionProposalResolved>(_onProposalResolved);
    on<MainSessionQuestionResolved>(_onQuestionResolved);
    on<MainSessionQuestionRefreshRequested>(_onQuestionRefreshRequested);
    on<_MainSessionSynced>(_onSynced);
    on<_MainSessionReset>(_onReset);
    _sync = HubSyncCoordinator(
      sessionPort: connection,
      onSync: (session, {required fresh}) {
        add(_MainSessionSynced(fresh: fresh));
      },
      onReset: () => add(const _MainSessionReset()),
      changeFilter: (event) =>
          event.kind == 'question' ||
          (event.kind == 'snooze' && event.questionId != null),
      onChange: (event, session) {
        if (!isClosed) {
          add(
            MainSessionQuestionRefreshRequested(
              questionId: event.questionId,
              to: event.to,
            ),
          );
        }
      },
      pollInterval: pollInterval,
      connectedPollInterval: connectedPollInterval,
      onPoll: (_) {
        if (isClosed) return null;
        final done = Completer<void>();
        add(MainSessionPolled(done));
        return done.future;
      },
    );
  }

  HubRepositories? get _repos => _connection.currentSession.repositories;

  ConversationRepository? get _convRepo => _repos?.conversation;

  TicketRepository? get _ticketRepo => _repos?.tickets;

  WorkspaceFsRepository? get _fsRepo => _repos?.workspaceFs;

  Future<TranscriptExportResult> exportConversation({
    String? to,
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  }) {
    final conv = _convRepo;
    if (conv == null) {
      return Future.error(StateError('尚未连接到 Hub'));
    }
    return conv.exportConversation(
      to: to,
      includeTimestamps: includeTimestamps,
      includeToolSummaries: includeToolSummaries,
    );
  }

  /// Creates a task directly via `instruct` (used by the Board create-task
  /// dialog and External Issues triage drawer) and refreshes the ticket board.
  Future<AskResult?> createTask({
    required String text,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    ExternalIssueRef? externalIssue,
  }) async {
    final conv = _convRepo;
    final tickets = _ticketRepo;
    if (conv == null || tickets == null) return null;
    final res = externalIssue != null
        ? await conv.createTaskFromIssue(
            text: text,
            requestId: _nextRequestId('board-create'),
            externalIssue: externalIssue,
            scope: scope,
            role: role,
            dependsOn: dependsOn,
            startMode: startMode,
          )
        : await conv.instruct(
            text: text,
            requestId: _nextRequestId('board-create'),
            scope: scope,
            role: role,
            dependsOn: dependsOn,
            startMode: startMode,
          );
    await _board.refresh(tickets);
    return res;
  }

  /// Confirms a control proposal card and publishes targeted local invalidations
  /// instead of triggering a nuclear full-app `ConnectionRefreshed`.
  Future<ControlProposalCardMeta?> confirmProposal(String proposalId) async {
    final conv = _convRepo;
    if (conv == null) return null;
    final updated = await conv.confirmProposal(proposalId);
    if (!isClosed) {
      add(MainSessionProposalResolved(updated));
    }
    _connection.emitLocalChange(const HubChangeEvent(kind: 'ticket'));
    _connection.emitLocalChange(const HubChangeEvent(kind: 'roles'));
    _connection.emitLocalChange(const HubChangeEvent(kind: 'projects'));
    _connection.emitLocalChange(const HubChangeEvent(kind: 'settings'));
    return updated;
  }

  /// Cancels a control proposal card and updates local conversation state.
  Future<ControlProposalCardMeta?> cancelProposal(String proposalId) async {
    final conv = _convRepo;
    if (conv == null) return null;
    final updated = await conv.cancelProposal(proposalId);
    if (!isClosed) {
      add(MainSessionProposalResolved(updated));
    }
    return updated;
  }

  /// Answers a structured user question card and publishes targeted invalidations.
  Future<QuestionCardMeta?> answerQuestion({
    required String questionId,
    required List<QuestionAnswerMeta> answers,
    QuestionRememberOption? remember,
  }) async {
    final conv = _convRepo;
    if (conv == null) return null;
    final updated = await conv.answerQuestion(
      questionId: questionId,
      answers: answers,
      remember: remember,
    );
    if (!isClosed) {
      add(MainSessionQuestionResolved(updated));
    }
    _connection.emitLocalChange(
      HubChangeEvent(kind: 'question', questionId: questionId),
    );
    _connection.emitLocalChange(const HubChangeEvent(kind: 'ticket'));
    if (updated.planId != null) {
      _connection.emitLocalChange(
        HubChangeEvent(kind: 'plan', planId: updated.planId),
      );
    }
    if (remember != null) {
      _connection.emitLocalChange(const HubChangeEvent(kind: 'memory'));
    }
    return updated;
  }

  /// Dismisses a pending user question card.
  Future<QuestionCardMeta?> dismissQuestion(String questionId) async {
    final conv = _convRepo;
    if (conv == null) return null;
    final updated = await conv.dismissQuestion(questionId);
    if (!isClosed) {
      add(MainSessionQuestionResolved(updated));
    }
    return updated;
  }

  /// Snoozes or unsnoozes a question card and refreshes local question state.
  Future<void> setQuestionSnooze({
    required String questionId,
    int? snoozedUntil,
  }) async {
    final conv = _convRepo;
    if (conv == null) return;
    await conv.setSnooze(
      targetKind: 'question',
      targetId: questionId,
      snoozedUntil: snoozedUntil,
    );
    _connection.emitLocalChange(
      HubChangeEvent(kind: 'snooze', questionId: questionId),
    );
  }

  /// Lists workspace entries for composer `@` path completion.
  Future<FsListingView?> listFsEntries({
    String? path,
    bool showHidden = false,
  }) async {
    final fs = _fsRepo;
    if (fs == null) return null;
    return fs.listFsEntries(path: path, showHidden: showHidden);
  }

  /// Searches workspace files for composer `@` file mention completion.
  Future<List<FileSearchMatchView>> searchFiles({
    String? project,
    String? path,
    String? query,
    int limit = 20,
  }) async {
    final fs = _fsRepo;
    if (fs == null) return const [];
    return fs.searchFiles(
      project: project,
      path: path,
      query: query,
      limit: limit,
    );
  }

  String _nextRequestId(String prefix) =>
      '$prefix-${DateTime.now().millisecondsSinceEpoch}-${_reqCounter++}';

  void _onProposalResolved(
    MainSessionProposalResolved event,
    Emitter<MainSessionState> emit,
  ) {
    final target = event.proposal;
    var changed = false;
    final nextItems = [
      for (final item in state.conversationItems)
        (() {
          ControlProposalCardMeta? nextPrimary = item.proposalCard;
          if (nextPrimary != null &&
              nextPrimary.proposalId == target.proposalId) {
            nextPrimary = nextPrimary.copyWith(
              status: target.status,
              resolvedAt: target.resolvedAt,
              resolvedBy: target.resolvedBy,
            );
            changed = true;
          }
          List<ControlProposalCardMeta>? nextList;
          if (item.proposalCards.any(
            (c) => c.proposalId == target.proposalId,
          )) {
            nextList = [
              for (final c in item.proposalCards)
                if (c.proposalId == target.proposalId)
                  c.copyWith(
                    status: target.status,
                    resolvedAt: target.resolvedAt,
                    resolvedBy: target.resolvedBy,
                  )
                else
                  c,
            ];
            changed = true;
          }
          if (nextPrimary != item.proposalCard || nextList != null) {
            return item.copyWith(
              proposalCard: nextPrimary,
              proposalCards: nextList,
            );
          }
          return item;
        })(),
    ];
    if (changed) {
      emit(state.copyWith(conversationItems: nextItems));
    }
  }

  void _onQuestionResolved(
    MainSessionQuestionResolved event,
    Emitter<MainSessionState> emit,
  ) {
    final target = event.question;
    var changed = false;
    final nextItems = [
      for (final item in state.conversationItems)
        if (item.questionCard != null &&
            item.questionCard!.questionId == target.questionId)
          (() {
            changed = true;
            return item.copyWith(
              questionCard: item.questionCard!.copyWith(
                status: target.status,
                answers: target.answers,
                answeredBy: target.answeredBy,
                answeredAt: target.answeredAt,
                snoozedUntil: target.snoozedUntil,
                clearSnoozedUntil: target.snoozedUntil == null,
              ),
            );
          })()
        else
          item,
    ];
    if (changed) {
      emit(state.copyWith(conversationItems: nextItems));
    }
  }

  /// Re-reads the loaded main-session rows after the Hub settled a question
  /// card, merging by conversation id so only rows the Hub re-sent change and
  /// nothing already loaded is dropped.
  Future<void> _onQuestionRefreshRequested(
    MainSessionQuestionRefreshRequested event,
    Emitter<MainSessionState> emit,
  ) async {
    final active = _convRepo;
    if (active == null || state.conversationItems.isEmpty) return;
    final to = event.to?.trim();
    if (to != null && to.startsWith('plan:')) return;
    final questionId = event.questionId;
    if (questionId == null) return;
    final target = state.conversationItems
        .where((item) => item.questionCard?.questionId == questionId)
        .firstOrNull;
    // A question this client does not show belongs to another stream, or was
    // never loaded; re-reading the whole window for it would be wasted.
    if (target == null) return;
    final epoch = _sessionEpoch;
    try {
      // `before: id + 1` with `limit: 1` returns the newest main row below that
      // id, i.e. exactly the row carrying the card — the window depends on
      // neither the cursor nor how many rows happen to be loaded.
      final snap = await _loadConversation(
        active,
        before: target.id + 1,
        limit: 1,
      );
      if (isClosed || epoch != _sessionEpoch) return;
      final fresh = {for (final item in snap.items) item.id: item};
      var changed = false;
      final nextItems = [
        for (final item in state.conversationItems)
          (() {
            final updated = fresh[item.id];
            if (updated == null || updated == item) return item;
            if (_unsettlesQuestion(item, updated)) return item;
            changed = true;
            return updated;
          })(),
      ];
      if (changed) emit(state.copyWith(conversationItems: nextItems));
    } catch (_) {
      // Best-effort: the next push or poll retries.
    }
  }

  /// A settlement never un-settles a card: a re-read serialized before this
  /// client's own answer committed must not write its `pending` row back over
  /// the already settled one.
  bool _unsettlesQuestion(
    ConversationItemView loaded,
    ConversationItemView fresh,
  ) {
    final current = loaded.questionCard;
    final next = fresh.questionCard;
    return current != null &&
        next != null &&
        !current.isPending &&
        next.isPending;
  }

  bool _isPendingSend(RouterChatEntry item) =>
      item.disposition == 'sending' ||
      (item.triggerId?.startsWith('pending:') ?? false);

  bool _historyListsEqual(List<RouterChatEntry> a, List<RouterChatEntry> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  bool _isSettledNonTicketFailure(RouterChatEntry item) =>
      item.ticketId == null && item.outcomeError != null;

  bool _isSettledHandledDirect(RouterChatEntry item) =>
      item.ticketId == null && item.disposition == 'handled_direct';

  bool _hasHubSettledRouterBubble(
    List<ConversationItemView> items,
    RouterChatEntry entry,
  ) {
    final tid = entry.triggerId;
    if (tid == null || tid.isEmpty) return false;
    return items.any(
      (c) =>
          c.isRouter &&
          c.triggerId == tid &&
          (c.status == null ||
              c.status == 'waiting' ||
              c.status == 'failed' ||
              c.status == 'dropped'),
    );
  }

  void _syncPinnedRouterTicketIds(List<RouterChatEntry> history) {
    _board.setPinnedTicketIds([
      for (final item in history)
        if (item.ticketId != null) item.ticketId!,
    ], owner: _routerHistoryPinOwner);
  }

  Future<void> _persistRouterHistory() =>
      _connection.currentSession.routerHistoryStorage?.saveRouterHistory(
        _connection.currentSession.hubUrl,
        state.routerHistory
            .where(
              (item) =>
                  !_isPendingSend(item) &&
                  !_isSettledNonTicketFailure(item) &&
                  !_isSettledHandledDirect(item),
            )
            .toList(),
      ) ??
      Future.value();

  Future<ConversationSnapshot> _loadConversation(
    ConversationRepository client, {
    int after = 0,
    int? before,
    int? limit,
  }) async {
    try {
      return await client.conversation(
        after: after,
        before: before,
        limit: limit,
        to: 'main',
        waitMs: 0,
      );
    } on SuperAgentApiException catch (e) {
      if (e.status != 404 && e.status != 409) rethrow;
      return const ConversationSnapshot();
    }
  }

  List<ConversationItemView> _appendConversation(
    List<ConversationItemView> incoming,
  ) {
    final seen = state.conversationItems.map((c) => c.id).toSet();
    return [
      ...state.conversationItems,
      for (final c in incoming)
        if (seen.add(c.id)) c,
    ];
  }

  List<ConversationItemView> _prependConversation(
    List<ConversationItemView> older,
  ) {
    if (older.isEmpty) return state.conversationItems;
    final seen = state.conversationItems.map((c) => c.id).toSet();
    return [
      for (final c in older)
        if (seen.add(c.id)) c,
      ...state.conversationItems,
    ];
  }

  Future<void> _onSynced(
    _MainSessionSynced event,
    Emitter<MainSessionState> emit,
  ) async {
    if (event.fresh) {
      _sessionEpoch++;
      _routerSync.reset();
    }
    final repos = _repos;
    if (repos == null) return;
    final convRepo = repos.conversation;
    final ticketRepo = repos.tickets;
    final epoch = _sessionEpoch;
    final clearEpoch = _historyClearEpoch;
    final isInitialLoad = event.fresh || !state.initialLoaded;
    try {
      late final List<TicketSummary> tickets;
      late final int listVersion;
      late final bool syncedIncludedArchived;
      late final ConversationSnapshot conversation;
      await Future.wait([
        _board.refresh(ticketRepo).then((value) {
          tickets = value;
          listVersion = _board.listVersion;
          syncedIncludedArchived = _board.archivedLoaded;
        }),
        (isInitialLoad
                ? _loadConversation(convRepo, limit: initialPageSize)
                : _loadConversation(convRepo, after: state.conversationCursor))
            .then((value) => conversation = value),
      ]);
      if (isClosed || epoch != _sessionEpoch) return;
      final startActivities = _board.state.activities;
      final nextConversationItems = isInitialLoad
          ? conversation.items
          : _appendConversation(conversation.items);
      final nextCursor = isInitialLoad
          ? conversation.cursor
          : (conversation.cursor > state.conversationCursor
                ? conversation.cursor
                : state.conversationCursor);
      // A fresh session starts from the cards stored for this Hub; reconcile
      // prunes entries whose tickets are gone (for instance, a reset hub.db).
      final stored = event.fresh
          ? (_connection.currentSession.routerHistoryStorage?.loadRouterHistory(
                      _connection.currentSession.hubUrl,
                    ) ??
                    const <RouterChatEntry>[])
                .where((item) => !_isPendingSend(item))
                .toList()
          : state.routerHistory;
      final reconciled = await _routerSync.reconcile(
        ticketRepo,
        stored,
        tickets,
        startActivities,
      );
      final convPolled = await _routerSync.pollConversationWorkingTickets(
        ticketRepo,
        reconciled.tickets,
        nextConversationItems,
        reconciled.activities,
        alreadyPolledTicketIds: {
          ...reconciled.polledTicketIds,
          ?_detail.state.openTicketId,
        },
      );
      if (isClosed || epoch != _sessionEpoch) return;
      final List<RouterChatEntry> nextRouterHistory;
      if (_historyClearEpoch != clearEpoch) {
        // A concurrent MainSessionHistoryCleared ran while sync was in flight;
        // do not resurrect pre-clear entries.
        nextRouterHistory = state.routerHistory;
      } else if (!event.fresh) {
        // Mirror `_onPolled`'s snapshot-diff merge so concurrent updates
        // (e.g. `sending -> queued/ticketId`) are preserved and entries
        // removed mid-sync are not resurrected.
        final snapshottedByReqId = {
          for (final item in stored) item.requestId: item,
        };
        final reconciledByReqId = {
          for (final item in reconciled.history) item.requestId: item,
        };
        nextRouterHistory = [
          for (final current in state.routerHistory)
            if (!snapshottedByReqId.containsKey(current.requestId) ||
                snapshottedByReqId[current.requestId] != current)
              current
            else if (reconciledByReqId.containsKey(current.requestId))
              reconciledByReqId[current.requestId]!,
        ];
      } else {
        // Fresh sync restores persisted cards from disk while preserving any
        // concurrent in-flight asks (and updates to them) submitted during sync.
        final snapshottedByReqId = {
          for (final item in stored) item.requestId: item,
        };
        final currentByReqId = {
          for (final item in state.routerHistory) item.requestId: item,
        };
        final seenIds = <String>{};
        nextRouterHistory = [
          for (final item in reconciled.history)
            if (seenIds.add(item.requestId))
              (currentByReqId.containsKey(item.requestId) &&
                      snapshottedByReqId[item.requestId] !=
                          currentByReqId[item.requestId])
                  ? currentByReqId[item.requestId]!
                  : item,
          for (final current in state.routerHistory)
            if (seenIds.add(current.requestId)) current,
        ];
      }
      _syncPinnedRouterTicketIds(nextRouterHistory);
      if (!identical(convPolled.tickets, tickets)) {
        if (_board.listVersion == listVersion) {
          _board.replaceTickets(
            convPolled.tickets,
            ifVersion: listVersion,
            includedArchived: syncedIncludedArchived,
          );
        } else {
          final historyTicketIds = {
            for (final item in nextRouterHistory)
              if (item.ticketId != null) item.ticketId!,
          };
          final hydratedMissing = [
            for (final t in reconciled.tickets)
              if (t.phase.isArchived &&
                  historyTicketIds.contains(t.id) &&
                  _board.state.summaryById(t.id) == null)
                t,
          ];
          if (hydratedMissing.isNotEmpty) {
            _board.upsertTickets(hydratedMissing);
          }
        }
      }
      _board.applyActivityChanges(startActivities, convPolled.activities);
      emit(
        state.copyWith(
          routerHistory: nextRouterHistory,
          conversationItems: nextConversationItems,
          conversationCursor: nextCursor,
          initialLoaded: true,
          hasMoreOlder: isInitialLoad
              ? conversation.hasMore
              : state.hasMoreOlder,
          remainingOlderCount: isInitialLoad
              ? (conversation.hasMore ? conversation.remainingOlder : 0)
              : state.remainingOlderCount,
          loadingOlder: isInitialLoad ? false : state.loadingOlder,
        ),
      );
      if (!event.fresh ||
          reconciled.history.length != stored.length ||
          stored.isNotEmpty) {
        await _persistRouterHistory();
      }
    } catch (e) {
      if (isClosed || epoch != _sessionEpoch) return;
      _connection.reportError(formatHubError(e, fallbackPrefix: '同步主会话失败'));
    }
  }

  void _onReset(_MainSessionReset event, Emitter<MainSessionState> emit) {
    _sessionEpoch++;
    _routerSync.reset();
    _syncPinnedRouterTicketIds(const []);
    emit(const MainSessionState());
  }

  Future<void> _onOlderRequested(
    MainSessionOlderRequested event,
    Emitter<MainSessionState> emit,
  ) async {
    final active = _convRepo;
    if (active == null ||
        state.loadingOlder ||
        !state.hasMoreOlder ||
        state.conversationItems.isEmpty) {
      return;
    }
    final oldestId = state.conversationItems.first.id;
    final epoch = _sessionEpoch;
    emit(state.copyWith(loadingOlder: true));
    try {
      final page = await _loadConversation(
        active,
        before: oldestId,
        limit: olderPageSize,
      );
      if (epoch != _sessionEpoch) return;
      final hasMore = page.hasMore && page.items.isNotEmpty;
      emit(
        state.copyWith(
          conversationItems: _prependConversation(page.items),
          hasMoreOlder: hasMore,
          remainingOlderCount: hasMore ? page.remainingOlder : 0,
          loadingOlder: false,
        ),
      );
    } catch (e) {
      if (epoch != _sessionEpoch) return;
      emit(state.copyWith(loadingOlder: false));
      _connection.reportError(formatHubError(e, fallbackPrefix: '加载更早会话失败'));
    }
  }

  Future<void> _onAskSubmitted(
    MainSessionAskSubmitted event,
    Emitter<MainSessionState> emit,
  ) async {
    final repos = _repos;
    final text = event.text.trim();
    if (repos == null || (text.isEmpty && event.images.isEmpty)) return;
    final convRepo = repos.conversation;
    final ticketRepo = repos.tickets;
    final epoch = _sessionEpoch;
    final reqId = event.requestId ?? _nextRequestId('gui-ask');
    final scope = event.scope ?? _board.state.selectedProjectScope;
    final displayText = event.draftText?.trim().isNotEmpty == true
        ? event.draftText!.trim()
        : text;
    final optimisticEntry = RouterChatEntry(
      requestId: reqId,
      triggerId: 'pending:$reqId',
      text: displayText,
      scope: scope,
      disposition: 'sending',
      replyToId: event.replyToId,
      at: DateTime.now().millisecondsSinceEpoch,
    );
    emit(
      state.copyWith(
        sending: true,
        clearFailedDraft: true,
        lastFileWarnings: const [],
        routerHistory: [...state.routerHistory, optimisticEntry],
      ),
    );
    _connection.clearError();
    try {
      final asked = await convRepo.instruct(
        text: text,
        requestId: reqId,
        scope: scope,
        replyToId: event.replyToId,
        fork: event.fork,
        images: event.images.isNotEmpty ? event.images : null,
        permissionMode: event.permissionMode,
        sandboxPolicy: event.sandboxPolicy,
        effort: event.effort,
      );
      if (isClosed || epoch != _sessionEpoch) return;
      if (asked.fileWarnings.isNotEmpty) {
        _connection.reportError('附件提醒：${asked.fileWarnings.join('；')}');
      }

      // Query immediate snapshot (waitMs: 0) instead of blocking 5s on long-poll.
      late final TicketUpdatesSnapshot snap;
      late final ConversationSnapshot convSnap;
      await Future.wait([
        ticketRepo
            .updates(
              ref: asked.triggerId,
              after: 0,
              activityAfter: 0,
              waitMs: 0,
            )
            .then((value) => snap = value),
        _board.refresh(ticketRepo),
        convRepo
            .conversation(
              after: state.conversationCursor,
              to: 'main',
              waitMs: 0,
            )
            .then((value) => convSnap = value),
      ]);
      if (isClosed || epoch != _sessionEpoch) return;
      final ticketId = snap.ticketId ?? asked.ticketId;
      if (ticketId != null) {
        _routerSync.markLive(ticketId);
      }
      if (ticketId != null && snap.activity.isNotEmpty) {
        _board.mergeActivities(ticketId, snap.activity);
      }
      final outcomeError = formatOutcomeError(snap, ticketId: ticketId);
      String? replyPreview;
      for (var i = snap.messages.length - 1; i >= 0; i--) {
        final body = snap.messages[i].body;
        if (!isAckOrServiceNotice(body, ticketId)) {
          replyPreview = body;
          break;
        }
      }
      final effectiveDisposition =
          (ticketId == null && snap.outcome == 'handled_direct')
          ? 'handled_direct'
          : asked.disposition;
      final updatedEntry = RouterChatEntry(
        requestId: reqId,
        triggerId: asked.triggerId,
        text: displayText,
        scope: scope,
        disposition: effectiveDisposition,
        ticketId: ticketId,
        replyToId: event.replyToId,
        replyPreview: replyPreview,
        outcomeError: outcomeError,
        at: optimisticEntry.at,
      );
      final nextConversation = _appendConversation(convSnap.items);
      final dropSettled =
          _isSettledHandledDirect(updatedEntry) ||
          (updatedEntry.ticketId == null &&
              _hasHubSettledRouterBubble(nextConversation, updatedEntry));
      final nextHistory = dropSettled
          ? [
              for (final item in state.routerHistory)
                if (item.requestId != reqId) item,
            ]
          : _replaceHistoryEntry(state.routerHistory, reqId, updatedEntry);
      _syncPinnedRouterTicketIds(nextHistory);
      emit(
        state.copyWith(
          sending: false,
          lastFileWarnings: asked.fileWarnings,
          routerHistory: nextHistory,
          conversationItems: nextConversation,
          conversationCursor: convSnap.cursor > state.conversationCursor
              ? convSnap.cursor
              : state.conversationCursor,
        ),
      );
      if (outcomeError != null) {
        _connection.reportError(outcomeError);
      }
      await _persistRouterHistory();
    } catch (e) {
      if (isClosed || epoch != _sessionEpoch) return;
      emit(
        state.copyWith(
          sending: false,
          failedDraftText: displayText,
          failedDraftNonce: ++_failedDraftNonce,
          routerHistory: [
            for (final item in state.routerHistory)
              if (item.requestId != reqId) item,
          ],
        ),
      );
      _connection.reportError(formatHubError(e, fallbackPrefix: '发起任务失败'));
    }
  }

  List<RouterChatEntry> _replaceHistoryEntry(
    List<RouterChatEntry> history,
    String requestId,
    RouterChatEntry replacement,
  ) {
    var replaced = false;
    final next = <RouterChatEntry>[
      for (final item in history)
        if (item.requestId == requestId)
          (() {
            replaced = true;
            return replacement;
          })()
        else
          item,
    ];
    if (!replaced) next.add(replacement);
    return next;
  }

  Future<void> _onReplySubmitted(
    MainSessionReplySubmitted event,
    Emitter<MainSessionState> emit,
  ) async {
    final repos = _repos;
    final text = event.text.trim();
    if (repos == null || (text.isEmpty && event.images.isEmpty)) return;
    final convRepo = repos.conversation;
    final ticketRepo = repos.tickets;
    final epoch = _sessionEpoch;

    emit(
      state.copyWith(
        sending: true,
        clearFailedDraft: true,
        lastFileWarnings: const [],
      ),
    );
    _connection.clearError();
    try {
      final reqId = event.requestId ?? _nextRequestId('gui-reply');
      // Standing rule #16: reply/reopen on Hub captures the cursor before the reply goes in.
      final images = event.images.isNotEmpty ? event.images : null;
      final res = event.reopen
          ? await ticketRepo.reopen(
              ticketId: event.ticketId,
              text: text,
              requestId: reqId,
              replyToId: event.replyToId,
              to: event.to,
              images: images,
              permissionMode: event.permissionMode,
              sandboxPolicy: event.sandboxPolicy,
              effort: event.effort,
              clearPermissionMode: event.clearPermissionMode,
              clearSandboxPolicy: event.clearSandboxPolicy,
              clearEffort: event.clearEffort,
            )
          : await ticketRepo.reply(
              ticketId: event.ticketId,
              text: text,
              requestId: reqId,
              replyToId: event.replyToId,
              to: event.to,
              images: images,
              permissionMode: event.permissionMode,
              sandboxPolicy: event.sandboxPolicy,
              effort: event.effort,
              clearPermissionMode: event.clearPermissionMode,
              clearSandboxPolicy: event.clearSandboxPolicy,
              clearEffort: event.clearEffort,
            );
      if (isClosed || epoch != _sessionEpoch) return;
      if (res.fileWarnings.isNotEmpty) {
        _connection.reportError('附件提醒：${res.fileWarnings.join('；')}');
      }
      _routerSync.markLive(event.ticketId);
      late final TicketUpdatesSnapshot snap;
      late final ConversationSnapshot convSnap;
      await Future.wait([
        ticketRepo
            .updates(ref: event.ticketId, after: res.cursor ?? 0, waitMs: 0)
            .then((value) => snap = value),
        _board.refresh(ticketRepo),
        convRepo
            .conversation(
              after: state.conversationCursor,
              to: 'main',
              waitMs: 0,
            )
            .then((value) => convSnap = value),
      ]);
      if (isClosed || epoch != _sessionEpoch) return;
      emit(
        state.copyWith(
          sending: false,
          lastFileWarnings: res.fileWarnings,
          conversationItems: _appendConversation(convSnap.items),
          conversationCursor: convSnap.cursor > state.conversationCursor
              ? convSnap.cursor
              : state.conversationCursor,
        ),
      );
      _detail.add(
        TicketRefreshRequested(event.ticketId, assigneeHint: snap.assignee),
      );
    } catch (e) {
      if (isClosed || epoch != _sessionEpoch) return;
      final restoreText = event.draftText?.trim().isNotEmpty == true
          ? event.draftText!.trim()
          : text;
      emit(
        state.copyWith(
          sending: false,
          failedDraftText: restoreText,
          failedDraftNonce: ++_failedDraftNonce,
        ),
      );
      _connection.reportError(formatHubError(e, fallbackPrefix: '发送回复失败'));
    }
  }

  Future<void> _onHistoryCleared(
    MainSessionHistoryCleared event,
    Emitter<MainSessionState> emit,
  ) async {
    _historyClearEpoch++;
    _routerSync.pruneEntryCursors(const <String>{});
    _syncPinnedRouterTicketIds(const []);
    emit(state.copyWith(routerHistory: const []));
    _connection.clearError();
    await _persistRouterHistory();
  }

  /// Pulls the conversation stream, then live activity for router cards and
  /// conversation tickets. Failed pulls are transient noise — the health
  /// probe reports real outages.
  Future<void> _onPolled(
    MainSessionPolled event,
    Emitter<MainSessionState> emit,
  ) async {
    try {
      final repos = _repos;
      if (repos == null) return;
      final convRepo = repos.conversation;
      final ticketRepo = repos.tickets;
      final epoch = _sessionEpoch;

      final startTickets = _board.state.tickets;
      final startListVersion = _board.listVersion;
      final startActivities = _board.state.activities;
      final prevTicketsById = {for (final t in startTickets) t.id: t};
      var conversationAdvanced = false;
      try {
        final convSnap = await convRepo.conversation(
          after: state.conversationCursor,
          to: 'main',
          waitMs: 0,
        );
        if (convSnap.items.isNotEmpty ||
            convSnap.cursor > state.conversationCursor) {
          conversationAdvanced = convSnap.items.isNotEmpty;
          emit(
            state.copyWith(
              conversationItems: _appendConversation(convSnap.items),
              conversationCursor: convSnap.cursor > state.conversationCursor
                  ? convSnap.cursor
                  : state.conversationCursor,
            ),
          );
        }
      } catch (_) {}

      if (epoch != _sessionEpoch) return;
      final openTicketId = _detail.state.openTicketId;
      var polledTickets = startTickets;
      var polledIncludedArchived = _board.archivedLoaded;
      if (conversationAdvanced) {
        try {
          final fetchIncludeArchived = _board.shouldIncludeArchived;
          polledTickets = _board.preservePinnedTickets(
            await ticketRepo.tickets(includeArchived: fetchIncludeArchived),
            includedArchived: fetchIncludeArchived,
            previousById: prevTicketsById,
          );
          polledIncludedArchived = fetchIncludeArchived;
        } catch (_) {}
      }

      final historySnapshot = state.routerHistory;
      final historyPoll = await _routerSync.pollHistory(
        ticketRepo,
        history: historySnapshot,
        tickets: polledTickets,
        activities: startActivities,
        previousTicketsById: prevTicketsById,
        openTicketId: openTicketId,
      );
      polledTickets = historyPoll.tickets;
      final ticketsById = {for (final t in polledTickets) t.id: t};

      // Any conversation ticket that just transitioned out of `working` gets one
      // final `activityAfter` catch-up pull so trailing tool/progress steps aren't lost.
      final transitionedConversationTickets = <String>{
        for (final item in state.conversationItems)
          if (item.ticketId != null &&
              (prevTicketsById[item.ticketId!]?.phase.isWorking ?? false) &&
              !(ticketsById[item.ticketId!]?.phase.isWorking ?? false))
            item.ticketId!,
      };

      // Also stream live progress for working tickets referenced in the main-
      // session conversation (e.g., Turn 2+ follow-ups or external asks).
      final convPolled = await _routerSync.pollConversationWorkingTickets(
        ticketRepo,
        polledTickets,
        state.conversationItems,
        historyPoll.activities,
        alreadyPolledTicketIds: {...historyPoll.polledTicketIds, ?openTicketId},
        extraTicketIds: transitionedConversationTickets,
      );

      if (historyPoll.newError != null) {
        try {
          final catchUp = await convRepo.conversation(
            after: state.conversationCursor,
            to: 'main',
            waitMs: 0,
          );
          if (catchUp.items.isNotEmpty ||
              catchUp.cursor > state.conversationCursor) {
            emit(
              state.copyWith(
                conversationItems: _appendConversation(catchUp.items),
                conversationCursor: catchUp.cursor > state.conversationCursor
                    ? catchUp.cursor
                    : state.conversationCursor,
              ),
            );
          }
        } catch (_) {}
      }

      if (epoch != _sessionEpoch) return;
      // Merge poll results into the *current* routerHistory so concurrent
      // `_onAskSubmitted` mutations (adding an optimistic entry or replacing
      // `pending:*` with the real `gui:instruct:*` triggerId) are never clobbered.
      final snapshottedByReqId = {
        for (final item in historySnapshot) item.requestId: item,
      };
      final polledByReqId = {
        for (final item in historyPoll.history) item.requestId: item,
      };
      final mergedHistory = [
        for (final current in state.routerHistory)
          (!snapshottedByReqId.containsKey(current.requestId) ||
                  snapshottedByReqId[current.requestId] != current)
              ? current
              : (polledByReqId[current.requestId] ?? current),
      ];
      final prunedHistory = [
        for (final item in mergedHistory)
          if (!_isSettledHandledDirect(item) &&
              !(item.ticketId == null &&
                  _hasHubSettledRouterBubble(state.conversationItems, item)))
            item,
      ];
      if (prunedHistory.length != mergedHistory.length) {
        _routerSync.pruneEntryCursors({
          for (final item in prunedHistory) item.requestId,
        });
      }
      final historyChanged = !_historyListsEqual(
        prunedHistory,
        state.routerHistory,
      );

      if (historyChanged) {
        _syncPinnedRouterTicketIds(prunedHistory);
      }
      if (!identical(convPolled.tickets, startTickets)) {
        if (_board.listVersion == startListVersion) {
          _board.replaceTickets(
            convPolled.tickets,
            ifVersion: startListVersion,
            includedArchived: polledIncludedArchived,
          );
        } else {
          final historyTicketIds = {
            for (final item in prunedHistory)
              if (item.ticketId != null) item.ticketId!,
          };
          final hydratedMissing = [
            for (final t in historyPoll.tickets)
              if (t.phase.isArchived &&
                  historyTicketIds.contains(t.id) &&
                  _board.state.summaryById(t.id) == null)
                t,
          ];
          if (hydratedMissing.isNotEmpty) {
            _board.upsertTickets(hydratedMissing);
          }
        }
      }
      _board.applyActivityChanges(startActivities, convPolled.activities);
      if (historyChanged) {
        emit(state.copyWith(routerHistory: prunedHistory));
        await _persistRouterHistory();
      }
      if (historyPoll.newError != null) {
        _connection.reportError(historyPoll.newError!);
      }
    } finally {
      final done = event._done;
      if (done != null && !done.isCompleted) {
        done.complete();
      }
    }
  }

  @override
  Future<void> close() async {
    _syncPinnedRouterTicketIds(const []);
    await _sync.dispose();
    return super.close();
  }
}
