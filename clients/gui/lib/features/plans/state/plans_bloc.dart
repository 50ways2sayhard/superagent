import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/composer_reply_target.dart';
import '../../../core/models/failed_composer_draft.dart';
import '../../../core/models/hub_models.dart';
import '../../../data/repositories/plan_repository.dart';
import '../../../data/sync/connection_session_port.dart';
import '../../../data/sync/hub_sync_coordinator.dart';
import 'plan_search_query.dart';

// --- State ---

class PlansState extends Equatable {
  final List<PlanSummary> plans;
  final int? selectedPlanId;
  final Object? selectedPlanRef;
  final PlanDetailView? detail;
  final bool loading;
  final bool hasLoaded;
  final String? loadError;
  final bool loadingDetail;
  final String? detailError;
  final bool mutating;
  final int saveSuccessNonce;
  final int saveErrorNonce;
  final String? lastSaveAction;
  final String? lastSaveTargetId;
  final String? saveError;
  final String
  statusFilter; // all | pending_review | in_progress | completed | archived
  final String searchQuery;
  final PlanExportResult? lastExport;
  final List<ConversationItemView> planConversation;
  final int planConversationCursor;
  final int? conversationPlanId;
  final bool loadingConversation;
  final bool sendingMessage;
  final int failedDraftSeq;
  final Map<int, FailedComposerDraft> failedDraftsByPlanId;
  final Map<int, int> unreadConversationCounts;
  final Map<int, int> pendingHumanQuestionCounts;
  final Set<int> deletedPlanIds;
  final Map<int, List<PlanActivityEntry>> activitiesByPlanId;

  const PlansState({
    this.plans = const [],
    this.selectedPlanId,
    this.selectedPlanRef,
    this.detail,
    this.loading = false,
    this.hasLoaded = false,
    this.loadError,
    this.loadingDetail = false,
    this.detailError,
    this.mutating = false,
    this.saveSuccessNonce = 0,
    this.saveErrorNonce = 0,
    this.lastSaveAction,
    this.lastSaveTargetId,
    this.saveError,
    this.statusFilter = 'all',
    this.searchQuery = '',
    this.lastExport,
    this.planConversation = const [],
    this.planConversationCursor = 0,
    this.conversationPlanId,
    this.loadingConversation = false,
    this.sendingMessage = false,
    this.failedDraftSeq = 0,
    this.failedDraftsByPlanId = const {},
    this.unreadConversationCounts = const {},
    this.pendingHumanQuestionCounts = const {},
    this.deletedPlanIds = const {},
    this.activitiesByPlanId = const {},
  });

  static final Expando<Map<int, PlanSummary>> _plansByIdCache =
      Expando<Map<int, PlanSummary>>('PlansState.plansById');

  /// O(1) indexed lookup map for [plans], lazily built and memoized per
  /// [plans] list identity.
  Map<int, PlanSummary> get plansById {
    if (plans.isEmpty) return const {};
    final cached = _plansByIdCache[plans];
    if (cached != null) return cached;
    final map = Map<int, PlanSummary>.unmodifiable({
      for (final p in plans) p.id: p,
    });
    _plansByIdCache[plans] = map;
    return map;
  }

  /// Resolves a plan summary by [planId] in O(1) time.
  PlanSummary? planById(int? planId) =>
      planId == null ? null : plansById[planId];

  static final Expando<Map<String, PlanSummary>> _plansBySlugCache =
      Expando<Map<String, PlanSummary>>('PlansState.plansBySlug');

  /// O(1) indexed lookup map by [PlanSummary.slug], lazily built and memoized
  /// per [plans] list identity.
  Map<String, PlanSummary> get plansBySlug {
    if (plans.isEmpty) return const {};
    final cached = _plansBySlugCache[plans];
    if (cached != null) return cached;
    final map = <String, PlanSummary>{};
    for (final p in plans) {
      if (p.slug.isNotEmpty) {
        map.putIfAbsent(p.slug, () => p);
      }
    }
    final unmodifiable = Map<String, PlanSummary>.unmodifiable(map);
    _plansBySlugCache[plans] = unmodifiable;
    return unmodifiable;
  }

  /// Resolves a plan summary by [slug] in O(1) time.
  PlanSummary? planBySlug(String? slug) {
    if (slug == null || slug.isEmpty) return null;
    return plansBySlug[slug];
  }

  List<PlanSummary> filteredPlans({String? projectScope}) {
    final parsed = parsePlanSearchQuery(searchQuery);
    final scope = projectScope?.trim();
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    return plans.where((p) {
      if (scope != null && scope.isNotEmpty && p.project != scope) {
        return false;
      }
      return matchesPlanSearchQuery(
        parsed,
        p,
        legacyStatusFilter: statusFilter,
        pendingQuestions: pendingHumanQuestionCounts[p.id] ?? 0,
        nowMs: nowMs,
      );
    }).toList();
  }

  int activeCount({String? projectScope}) {
    final scope = projectScope?.trim();
    return plans.where((p) {
      if (scope != null && scope.isNotEmpty && p.project != scope) return false;
      return p.status.isActive;
    }).length;
  }

  int needsAttentionCount({String? projectScope}) {
    final scope = projectScope?.trim();
    return plans.where((p) {
      if (scope != null && scope.isNotEmpty && p.project != scope) return false;
      return p.status.needsPerson && !p.isSnoozed;
    }).length;
  }

  List<PlanSummary> activePlans({String? projectScope}) {
    final scope = projectScope?.trim();
    final active = plans.where((p) {
      if (scope != null && scope.isNotEmpty && p.project != scope) return false;
      return p.status.isActive;
    }).toList();
    active.sort((a, b) {
      final byTime = b.updatedAt.compareTo(a.updatedAt);
      if (byTime != 0) return byTime;
      return b.id.compareTo(a.id);
    });
    return active;
  }

  int unreadCountForPlan(int planId) => unreadConversationCounts[planId] ?? 0;

  /// Open questions in a Plan's channel that wait for the person; questions
  /// another agent answers do not count.
  int pendingHumanQuestionsFor(int planId) =>
      pendingHumanQuestionCounts[planId] ?? 0;

  List<PlanActivityEntry> activitiesFor(int planId) =>
      activitiesByPlanId[planId] ?? const [];

  FailedComposerDraft? failedDraftFor(int planId) =>
      failedDraftsByPlanId[planId];

  int totalUnreadCount({String? projectScope}) {
    final scope = projectScope?.trim();
    var total = 0;
    for (final p in plans) {
      if (scope != null && scope.isNotEmpty && p.project != scope) continue;
      total += unreadConversationCounts[p.id] ?? 0;
    }
    return total;
  }

  PlansState copyWith({
    List<PlanSummary>? plans,
    int? selectedPlanId,
    bool clearSelectedPlanId = false,
    Object? selectedPlanRef,
    bool clearSelectedPlan = false,
    PlanDetailView? detail,
    bool clearDetail = false,
    bool? loading,
    bool? hasLoaded,
    String? loadError,
    bool clearLoadError = false,
    bool? loadingDetail,
    String? detailError,
    bool clearDetailError = false,
    bool? mutating,
    int? saveSuccessNonce,
    int? saveErrorNonce,
    String? lastSaveAction,
    bool clearLastSaveAction = false,
    String? lastSaveTargetId,
    bool clearLastSaveTargetId = false,
    String? saveError,
    bool clearSaveError = false,
    String? statusFilter,
    String? searchQuery,
    PlanExportResult? lastExport,
    bool clearLastExport = false,
    List<ConversationItemView>? planConversation,
    int? planConversationCursor,
    int? conversationPlanId,
    bool clearConversation = false,
    bool? loadingConversation,
    bool? sendingMessage,
    int? failedDraftSeq,
    Map<int, FailedComposerDraft>? failedDraftsByPlanId,
    Map<int, int>? unreadConversationCounts,
    Map<int, int>? pendingHumanQuestionCounts,
    Set<int>? deletedPlanIds,
    Map<int, List<PlanActivityEntry>>? activitiesByPlanId,
  }) {
    return PlansState(
      plans: plans ?? this.plans,
      selectedPlanId: (clearSelectedPlan || clearSelectedPlanId)
          ? null
          : (selectedPlanId ?? this.selectedPlanId),
      selectedPlanRef: clearSelectedPlan
          ? null
          : (selectedPlanRef ?? this.selectedPlanRef),
      detail: clearDetail ? null : (detail ?? this.detail),
      loading: loading ?? this.loading,
      hasLoaded: hasLoaded ?? this.hasLoaded,
      loadError: clearLoadError ? null : (loadError ?? this.loadError),
      loadingDetail: loadingDetail ?? this.loadingDetail,
      detailError: clearDetailError ? null : (detailError ?? this.detailError),
      mutating: mutating ?? this.mutating,
      saveSuccessNonce: saveSuccessNonce ?? this.saveSuccessNonce,
      saveErrorNonce: saveErrorNonce ?? this.saveErrorNonce,
      lastSaveAction: clearLastSaveAction
          ? null
          : (lastSaveAction ?? this.lastSaveAction),
      lastSaveTargetId: clearLastSaveTargetId
          ? null
          : (lastSaveTargetId ?? this.lastSaveTargetId),
      saveError: clearSaveError ? null : (saveError ?? this.saveError),
      statusFilter: statusFilter ?? this.statusFilter,
      searchQuery: searchQuery ?? this.searchQuery,
      lastExport: clearLastExport ? null : (lastExport ?? this.lastExport),
      planConversation: clearConversation
          ? const []
          : (planConversation ?? this.planConversation),
      planConversationCursor: clearConversation
          ? 0
          : (planConversationCursor ?? this.planConversationCursor),
      conversationPlanId: clearConversation
          ? null
          : (conversationPlanId ?? this.conversationPlanId),
      loadingConversation: loadingConversation ?? this.loadingConversation,
      sendingMessage: sendingMessage ?? this.sendingMessage,
      failedDraftSeq: failedDraftSeq ?? this.failedDraftSeq,
      failedDraftsByPlanId: failedDraftsByPlanId ?? this.failedDraftsByPlanId,
      unreadConversationCounts:
          unreadConversationCounts ?? this.unreadConversationCounts,
      pendingHumanQuestionCounts:
          pendingHumanQuestionCounts ?? this.pendingHumanQuestionCounts,
      deletedPlanIds: deletedPlanIds ?? this.deletedPlanIds,
      activitiesByPlanId: activitiesByPlanId ?? this.activitiesByPlanId,
    );
  }

  @override
  List<Object?> get props => [
    plans,
    selectedPlanId,
    selectedPlanRef,
    detail,
    loading,
    hasLoaded,
    loadError,
    loadingDetail,
    detailError,
    mutating,
    saveSuccessNonce,
    saveErrorNonce,
    lastSaveAction,
    lastSaveTargetId,
    saveError,
    statusFilter,
    searchQuery,
    lastExport,
    planConversation,
    planConversationCursor,
    conversationPlanId,
    loadingConversation,
    sendingMessage,
    failedDraftSeq,
    failedDraftsByPlanId,
    unreadConversationCounts,
    pendingHumanQuestionCounts,
    deletedPlanIds,
    activitiesByPlanId,
  ];
}

// --- Events ---

abstract class PlansEvent extends Equatable {
  const PlansEvent();
  @override
  List<Object?> get props => const [];
}

class PlansRequested extends PlansEvent {
  final bool includeArchived;
  const PlansRequested({this.includeArchived = true});
  @override
  List<Object?> get props => [includeArchived];
}

class PlanSelected extends PlansEvent {
  final Object planRef;
  const PlanSelected(this.planRef);
  @override
  List<Object?> get props => [planRef];
}

class PlanCleared extends PlansEvent {
  const PlanCleared();
}

class PlanSaveErrorCleared extends PlansEvent {
  const PlanSaveErrorCleared();
}

class PlanFilterChanged extends PlansEvent {
  final String? statusFilter;
  final String? searchQuery;
  const PlanFilterChanged({this.statusFilter, this.searchQuery});
  @override
  List<Object?> get props => [statusFilter, searchQuery];
}

class PlanCreated extends PlansEvent {
  final String title;
  final String? slug;
  final String? summary;
  final String? bodyMarkdown;
  final String? project;
  final String? orchestratorRoleId;
  final String? orchestratorRole;
  final bool syncToProjectFile;
  final List<PlanStepInput>? steps;
  final bool openAfterCreate;

  const PlanCreated({
    required this.title,
    this.slug,
    this.summary,
    this.bodyMarkdown,
    this.project,
    this.orchestratorRoleId,
    this.orchestratorRole,
    this.syncToProjectFile = false,
    this.steps,
    this.openAfterCreate = true,
  });

  @override
  List<Object?> get props => [
    title,
    slug,
    summary,
    bodyMarkdown,
    project,
    orchestratorRoleId,
    orchestratorRole,
    syncToProjectFile,
    steps,
    openAfterCreate,
  ];
}

class PlanUpdated extends PlansEvent {
  final Object planRef;
  final String? title;
  final String? slug;
  final String? summary;
  final String? bodyMarkdown;
  final String? project;
  final bool clearProject;
  final String? orchestratorRoleId;
  final String? orchestratorRole;
  final bool clearOrchestratorRole;
  final bool? syncToProjectFile;
  final List<PlanStepInput>? steps;

  const PlanUpdated(
    this.planRef, {
    this.title,
    this.slug,
    this.summary,
    this.bodyMarkdown,
    this.project,
    this.clearProject = false,
    this.orchestratorRoleId,
    this.orchestratorRole,
    this.clearOrchestratorRole = false,
    this.syncToProjectFile,
    this.steps,
  });

  @override
  List<Object?> get props => [
    planRef,
    title,
    slug,
    summary,
    bodyMarkdown,
    project,
    clearProject,
    orchestratorRoleId,
    orchestratorRole,
    clearOrchestratorRole,
    syncToProjectFile,
    steps,
  ];
}

class PlanExecuted extends PlansEvent {
  final Object planRef;
  final String mode; // 'auto' | 'backlog'
  final List<String>? stepKeys;
  final Map<String, String>? roleOverrides;

  const PlanExecuted(
    this.planRef, {
    this.mode = 'auto',
    this.stepKeys,
    this.roleOverrides,
  });

  @override
  List<Object?> get props => [planRef, mode, stepKeys, roleOverrides];
}

class PlanBacklogStarted extends PlansEvent {
  final Object planRef;
  final List<String>? ticketIds;
  const PlanBacklogStarted(this.planRef, {this.ticketIds});
  @override
  List<Object?> get props => [planRef, ticketIds];
}

class PlanAccepted extends PlansEvent {
  final Object planRef;
  final List<String> skipHookIds;
  final List<String> approvedPlanHookIds;
  const PlanAccepted(
    this.planRef, {
    this.skipHookIds = const [],
    this.approvedPlanHookIds = const [],
  });
  @override
  List<Object?> get props => [planRef, skipHookIds, approvedPlanHookIds];
}

class PlanCancelled extends PlansEvent {
  final Object planRef;
  final bool stopRunningTickets;
  final String? reason;
  final List<String> skipHookIds;
  final List<String> approvedPlanHookIds;
  const PlanCancelled(
    this.planRef, {
    this.stopRunningTickets = false,
    this.reason,
    this.skipHookIds = const [],
    this.approvedPlanHookIds = const [],
  });
  @override
  List<Object?> get props => [
    planRef,
    stopRunningTickets,
    reason,
    skipHookIds,
    approvedPlanHookIds,
  ];
}

class PlanHookSaved extends PlansEvent {
  final Object planRef;
  final String hookId;
  final String kind;
  final String? baseHookId;
  final String? name;
  final bool? enabled;
  final List<String>? on;
  final int? priority;
  final String? command;
  final String? cwd;
  final int? timeoutMs;
  final String? visibility;
  final Map<String, String>? vars;
  const PlanHookSaved({
    required this.planRef,
    required this.hookId,
    required this.kind,
    this.baseHookId,
    this.name,
    this.enabled,
    this.on,
    this.priority,
    this.command,
    this.cwd,
    this.timeoutMs,
    this.visibility,
    this.vars,
  });
  @override
  List<Object?> get props => [
    planRef,
    hookId,
    kind,
    baseHookId,
    name,
    enabled,
    on,
    priority,
    command,
    cwd,
    timeoutMs,
    visibility,
    vars,
  ];
}

class PlanHookDeleted extends PlansEvent {
  final Object planRef;
  final String hookId;
  const PlanHookDeleted({required this.planRef, required this.hookId});
  @override
  List<Object?> get props => [planRef, hookId];
}

class PlanTargetSaved extends PlansEvent {
  final Object planRef;
  final String key;
  final String path;
  final String kind;
  final String? note;
  const PlanTargetSaved({
    required this.planRef,
    required this.key,
    required this.path,
    this.kind = 'workspace',
    this.note,
  });
  @override
  List<Object?> get props => [planRef, key, path, kind, note];
}

class PlanTargetDeleted extends PlansEvent {
  final Object planRef;
  final String key;
  const PlanTargetDeleted({required this.planRef, required this.key});
  @override
  List<Object?> get props => [planRef, key];
}

class PlanHookRunRetried extends PlansEvent {
  final String runId;
  final int? planId;
  const PlanHookRunRetried({required this.runId, this.planId});
  @override
  List<Object?> get props => [runId, planId];
}

class PlanArchived extends PlansEvent {
  final Object planRef;
  const PlanArchived(this.planRef);
  @override
  List<Object?> get props => [planRef];
}

class PlanUnarchived extends PlansEvent {
  final Object planRef;
  const PlanUnarchived(this.planRef);
  @override
  List<Object?> get props => [planRef];
}

class PlanDeleted extends PlansEvent {
  final Object planRef;
  const PlanDeleted(this.planRef);
  @override
  List<Object?> get props => [planRef];
}

class PlanExported extends PlansEvent {
  final Object planRef;
  final bool writeToProject;
  const PlanExported(this.planRef, {this.writeToProject = false});
  @override
  List<Object?> get props => [planRef, writeToProject];
}

class PlanConversationRequested extends PlansEvent {
  final int planId;
  final bool reset;
  const PlanConversationRequested(this.planId, {this.reset = false});
  @override
  List<Object?> get props => [planId, reset];
}

class PlanActivityRequested extends PlansEvent {
  final int planId;
  final bool reset;
  const PlanActivityRequested(this.planId, {this.reset = false});
  @override
  List<Object?> get props => [planId, reset];
}

class PlanMessageSubmitted extends PlansEvent {
  final int planId;
  final String planSlug;
  final String text;
  final String? draftText;
  final String? project;
  final List<ImageAttachmentView> images;
  final ComposerReplyTarget? replyTarget;

  const PlanMessageSubmitted({
    required this.planId,
    required this.planSlug,
    required this.text,
    this.draftText,
    this.project,
    this.images = const [],
    this.replyTarget,
  });

  @override
  List<Object?> get props => [
    planId,
    planSlug,
    text,
    draftText,
    project,
    images,
    replyTarget,
  ];
}

/// Optimistically updates a question card in-place inside the open plan channel.
class PlanQuestionResolved extends PlansEvent {
  final QuestionCardMeta question;
  const PlanQuestionResolved(this.question);
  @override
  List<Object?> get props => [question];
}

class _PlanHubChanged extends PlansEvent {
  final HubChangeEvent event;
  const _PlanHubChanged(this.event);
  @override
  List<Object?> get props => [event];
}

class _PendingQuestionsRequested extends PlansEvent {
  const _PendingQuestionsRequested();
}

class _PlanDetailRefreshed extends PlansEvent {
  final int planId;
  const _PlanDetailRefreshed(this.planId);
  @override
  List<Object?> get props => [planId];
}

class _PlansReset extends PlansEvent {
  const _PlansReset();
}

class _PlansPolled extends PlansEvent {
  final Completer<void>? _done;

  const _PlansPolled([this._done]);
}

// --- BLoC ---

class PlansBloc extends Bloc<PlansEvent, PlansState> {
  final ConnectionSessionPort connection;

  /// Fast fallback interval between plan-state catch-up pulls when the
  /// WebSocket is disconnected; null disables polling (tests, since a periodic
  /// timer never lets `pumpAndSettle` return).
  final Duration? pollInterval;

  /// Relaxed catch-up interval used when the WebSocket is connected.
  final Duration? connectedPollInterval;

  late final HubSyncCoordinator _sync;
  int _detailLoadSeq = 0;
  int _resetSeq = 0;
  int _failedDraftSeq = 0;
  bool _plansRefreshInFlight = false;
  bool? _queuedPlansIncludeArchived;
  final Set<int> _inFlightDetailRefreshIds = {};
  final Set<int> _trailingDetailRefreshIds = {};

  PlansBloc({
    required this.connection,
    this.pollInterval,
    this.connectedPollInterval,
  }) : super(const PlansState()) {
    on<PlansRequested>(_onRequested);
    on<PlanSelected>(_onSelected);
    on<PlanCleared>(_onCleared);
    on<PlanSaveErrorCleared>(_onSaveErrorCleared);
    on<PlanFilterChanged>(_onFilterChanged);
    on<PlanCreated>(_onCreated);
    on<PlanUpdated>(_onUpdated);
    on<PlanExecuted>(_onExecuted);
    on<PlanBacklogStarted>(_onBacklogStarted);
    on<PlanAccepted>(_onAccepted);
    on<PlanCancelled>(_onCancelled);
    on<PlanHookSaved>(_onPlanHookSaved);
    on<PlanHookDeleted>(_onPlanHookDeleted);
    on<PlanTargetSaved>(_onPlanTargetSaved);
    on<PlanTargetDeleted>(_onPlanTargetDeleted);
    on<PlanHookRunRetried>(_onPlanHookRunRetried);
    on<PlanArchived>(_onArchived);
    on<PlanUnarchived>(_onUnarchived);
    on<PlanDeleted>(_onDeleted);
    on<PlanExported>(_onExported);
    on<PlanConversationRequested>(_onConversationRequested);
    on<PlanActivityRequested>(_onActivityRequested);
    on<PlanMessageSubmitted>(_onMessageSubmitted);
    on<PlanQuestionResolved>(_onQuestionResolved);
    on<_PendingQuestionsRequested>(_onPendingQuestionsRequested);
    on<_PlanDetailRefreshed>(_onDetailRefreshed);
    on<_PlanHubChanged>(_onHubChanged);
    on<_PlansPolled>(_onPolled);
    on<_PlansReset>((_, emit) {
      _detailLoadSeq++;
      _resetSeq++;
      _queuedPlansIncludeArchived = null;
      _trailingDetailRefreshIds.clear();
      emit(const PlansState());
    });

    _sync = HubSyncCoordinator(
      sessionPort: connection,
      onSync: (session, {required fresh}) {
        add(const PlansRequested());
        final openRef = state.selectedPlanRef ?? state.selectedPlanId;
        if (!fresh && openRef != null) {
          add(PlanSelected(openRef));
        }
      },
      onReset: () {
        add(const _PlansReset());
      },
      onChange: (event, session) {
        if (!isClosed) add(_PlanHubChanged(event));
      },
      pollInterval: pollInterval,
      connectedPollInterval: connectedPollInterval,
      onPoll: (_) {
        if (isClosed) return null;
        final done = Completer<void>();
        add(_PlansPolled(done));
        return done.future;
      },
    );
  }

  PlanRepository? get _client => connection.currentSession.repositories?.plans;

  /// Reads the log tail for a hook execution run belonging to a plan.
  Future<HookRunLogView?> readHookRunLog(String runId, {int? tailBytes}) async {
    final client = _client;
    if (client == null) return null;
    return client.hookRunLog(runId, tailBytes: tailBytes);
  }

  /// Fetches full plan detail (including resolved hooks) on demand.
  Future<PlanDetailView?> fetchPlanDetail(Object planRef) async {
    final client = _client;
    if (client == null) return null;
    return client.planDetail(planRef);
  }

  /// Reports an error through the active connection error banner.
  void reportError(Object error, String fallbackPrefix) =>
      _reportError(error, fallbackPrefix);

  /// Plan state is otherwise only refreshed by `hub.changed`; a dropped WS
  /// event would leave `sessionActive` stuck true and the plan conversation
  /// footer claiming work forever. This catches up silently, without the
  /// loading flags that a user-initiated refresh sets.
  Future<void> _onPolled(_PlansPolled event, Emitter<PlansState> emit) async {
    try {
      final client = _client;
      if (client == null) return;
      final openId = state.selectedPlanId;
      if (openId == null) return;
      try {
        final detail = await client.planDetail(openId);
        if (state.selectedPlanId != openId) return;
        emit(
          state.copyWith(
            plans: _upsertPlanSummary(state.plans, detail),
            detail: detail,
            clearDetailError: true,
          ),
        );
      } catch (_) {
        // Best-effort catch-up: a transient failure must not surface as a banner.
      }
    } finally {
      final done = event._done;
      if (done != null && !done.isCompleted) {
        done.complete();
      }
    }
  }

  void _reportError(Object error, String fallbackPrefix) {
    connection.reportError(
      formatHubError(error, fallbackPrefix: fallbackPrefix),
    );
  }

  List<PlanSummary> _upsertPlanSummary(
    List<PlanSummary> current,
    PlanSummary updated,
  ) {
    final idx = current.indexWhere((p) => p.id == updated.id);
    if (idx == -1) return [updated, ...current];
    if (current[idx] == updated) return current;
    final next = List<PlanSummary>.of(current);
    next[idx] = updated;
    return next;
  }

  Future<void> _onDetailRefreshed(
    _PlanDetailRefreshed event,
    Emitter<PlansState> emit,
  ) async {
    final planId = event.planId;
    if (_inFlightDetailRefreshIds.contains(planId)) {
      _trailingDetailRefreshIds.add(planId);
      return;
    }
    if (_client == null || state.selectedPlanId != planId) {
      return;
    }
    _inFlightDetailRefreshIds.add(planId);
    try {
      while (!isClosed) {
        final activeClient = _client;
        if (activeClient == null || state.selectedPlanId != planId) {
          break;
        }
        final seq = _detailLoadSeq;
        try {
          final detail = await activeClient.planDetail(planId);
          if (isClosed || state.selectedPlanId != planId) {
            break;
          }
          if (seq == _detailLoadSeq) {
            emit(
              state.copyWith(
                plans: _upsertPlanSummary(state.plans, detail),
                detail: detail,
                clearDetailError: true,
              ),
            );
          }
        } catch (_) {
          // Best-effort refresh: a transient failure must not surface as a banner.
        }
        if (isClosed ||
            state.selectedPlanId != planId ||
            !_trailingDetailRefreshIds.remove(planId)) {
          break;
        }
      }
    } finally {
      _inFlightDetailRefreshIds.remove(planId);
      _trailingDetailRefreshIds.remove(planId);
    }
  }

  Future<void> _onRequested(
    PlansRequested event,
    Emitter<PlansState> emit,
  ) async {
    if (_plansRefreshInFlight) {
      _queuedPlansIncludeArchived =
          (_queuedPlansIncludeArchived ?? false) || event.includeArchived;
      return;
    }
    if (_client == null) {
      return;
    }
    _plansRefreshInFlight = true;
    var includeArchived = event.includeArchived;
    try {
      while (!isClosed) {
        final activeClient = _client;
        if (activeClient == null) {
          break;
        }
        final seq = _resetSeq;
        emit(state.copyWith(loading: true, clearLoadError: true));
        final questionsFuture = _fetchPendingHumanQuestions(activeClient);
        try {
          final list = await activeClient.plans(
            includeArchived: includeArchived,
          );
          final pendingCounts = await questionsFuture;
          if (isClosed) {
            break;
          }
          if (seq == _resetSeq) {
            final liveIds = {for (final p in list) p.id};
            final nextDeleted = Set<int>.from(state.deletedPlanIds)
              ..removeAll(liveIds);
            if (state.hasLoaded && includeArchived) {
              for (final prev in state.plans) {
                if (!liveIds.contains(prev.id)) {
                  nextDeleted.add(prev.id);
                }
              }
            }
            emit(
              state.copyWith(
                plans: list,
                loading: false,
                hasLoaded: true,
                clearLoadError: true,
                deletedPlanIds: nextDeleted,
                pendingHumanQuestionCounts: pendingCounts,
              ),
            );
          }
        } catch (e) {
          unawaited(questionsFuture);
          if (isClosed) {
            break;
          }
          if (seq == _resetSeq) {
            // Older hubs without plans endpoint degrade gracefully on 404/501.
            if (e is SuperAgentApiException &&
                (e.status == 404 || e.status == 501)) {
              emit(state.copyWith(loading: false, clearLoadError: true));
              break;
            }
            final formatted = formatHubError(e, fallbackPrefix: '加载计划列表失败');
            emit(state.copyWith(loading: false, loadError: formatted));
            connection.reportError(formatted);
          }
        }
        final nextIncludeArchived = _queuedPlansIncludeArchived;
        if (nextIncludeArchived == null) {
          break;
        }
        _queuedPlansIncludeArchived = null;
        includeArchived = nextIncludeArchived;
      }
    } finally {
      _plansRefreshInFlight = false;
      _queuedPlansIncludeArchived = null;
    }
  }

  Future<void> _onSelected(PlanSelected event, Emitter<PlansState> emit) async {
    final client = _client;
    if (client == null) return;
    final seq = ++_detailLoadSeq;
    final numericId = event.planRef is int ? event.planRef as int : null;
    final matchedBySlug = event.planRef is String
        ? state.plans.where((p) => p.slug == event.planRef).firstOrNull
        : null;
    final resolvedId = numericId ?? matchedBySlug?.id;
    final detailMatchesTarget =
        state.detail != null &&
        ((resolvedId != null && state.detail!.id == resolvedId) ||
            (event.planRef is String && state.detail!.slug == event.planRef));
    final switchingPlan =
        !detailMatchesTarget ||
        (resolvedId != null && resolvedId != state.selectedPlanId) ||
        (resolvedId == null && state.selectedPlanId != null);
    emit(
      state.copyWith(
        selectedPlanId: resolvedId,
        clearSelectedPlanId: resolvedId == null,
        selectedPlanRef: event.planRef,
        loadingDetail: true,
        clearDetail: switchingPlan,
        clearDetailError: true,
        clearLastExport: switchingPlan,
      ),
    );
    try {
      final detail = await client.planDetail(event.planRef);
      if (seq != _detailLoadSeq) return;
      final switching = detail.id != state.conversationPlanId;
      final nextUnread = Map<int, int>.from(state.unreadConversationCounts)
        ..remove(detail.id);
      emit(
        state.copyWith(
          selectedPlanId: detail.id,
          selectedPlanRef: detail.id,
          detail: detail,
          plans: _upsertPlanSummary(state.plans, detail),
          loadingDetail: false,
          clearDetailError: true,
          clearConversation: switching,
          conversationPlanId: detail.id,
          unreadConversationCounts: nextUnread,
        ),
      );
      add(PlanConversationRequested(detail.id, reset: switching));
      add(PlanActivityRequested(detail.id, reset: switching));
    } catch (e) {
      if (seq != _detailLoadSeq) return;
      emit(
        state.copyWith(loadingDetail: false, detailError: formatHubError(e)),
      );
      _reportError(e, '加载计划详情失败');
    }
  }

  void _onCleared(PlanCleared event, Emitter<PlansState> emit) {
    _detailLoadSeq++;
    emit(
      state.copyWith(
        clearSelectedPlan: true,
        clearDetail: true,
        loadingDetail: false,
        clearDetailError: true,
        clearLastExport: true,
        clearConversation: true,
      ),
    );
  }

  void _onFilterChanged(PlanFilterChanged event, Emitter<PlansState> emit) {
    emit(
      state.copyWith(
        statusFilter: event.statusFilter ?? state.statusFilter,
        searchQuery: event.searchQuery ?? state.searchQuery,
      ),
    );
  }

  void _onSaveErrorCleared(
    PlanSaveErrorCleared event,
    Emitter<PlansState> emit,
  ) {
    if (state.saveError != null) {
      emit(state.copyWith(clearSaveError: true));
    }
  }

  Future<void> _onCreated(PlanCreated event, Emitter<PlansState> emit) async {
    final client = _client;
    if (client == null) {
      emit(
        state.copyWith(
          mutating: false,
          saveError: '未连接到 Hub，无法创建计划',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'plan.create',
          clearLastSaveTargetId: true,
        ),
      );
      return;
    }
    emit(state.copyWith(mutating: true, clearSaveError: true));
    try {
      final created = await client.createPlan(
        title: event.title,
        slug: event.slug,
        summary: event.summary,
        bodyMarkdown: event.bodyMarkdown,
        project: event.project,
        orchestratorRoleId: event.orchestratorRoleId,
        orchestratorRole: event.orchestratorRole,
        syncToProjectFile: event.syncToProjectFile,
        steps: event.steps,
      );
      if (event.openAfterCreate) {
        _detailLoadSeq++;
      }
      emit(
        state.copyWith(
          plans: _upsertPlanSummary(state.plans, created),
          selectedPlanId: event.openAfterCreate
              ? created.id
              : state.selectedPlanId,
          selectedPlanRef: event.openAfterCreate
              ? created.id
              : state.selectedPlanRef,
          detail: event.openAfterCreate ? created : state.detail,
          loadingDetail: event.openAfterCreate ? false : state.loadingDetail,
          clearDetailError: event.openAfterCreate,
          mutating: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'plan.create',
          clearLastSaveTargetId: true,
          clearSaveError: true,
        ),
      );
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '创建计划失败');
      emit(
        state.copyWith(
          mutating: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'plan.create',
          clearLastSaveTargetId: true,
        ),
      );
      _reportError(e, '创建计划失败');
    }
  }

  Future<void> _onUpdated(PlanUpdated event, Emitter<PlansState> emit) async {
    final targetId = '${event.planRef}';
    final client = _client;
    if (client == null) {
      emit(
        state.copyWith(
          mutating: false,
          saveError: '未连接到 Hub，无法保存计划',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'plan.update',
          lastSaveTargetId: targetId,
        ),
      );
      return;
    }
    emit(state.copyWith(mutating: true, clearSaveError: true));
    try {
      final updated = await client.updatePlan(
        event.planRef,
        title: event.title,
        slug: event.slug,
        summary: event.summary,
        bodyMarkdown: event.bodyMarkdown,
        project: event.project,
        clearProject: event.clearProject,
        orchestratorRoleId: event.orchestratorRoleId,
        orchestratorRole: event.orchestratorRole,
        clearOrchestratorRole: event.clearOrchestratorRole,
        syncToProjectFile: event.syncToProjectFile,
        steps: event.steps,
      );
      emit(
        state.copyWith(
          plans: _upsertPlanSummary(state.plans, updated),
          detail: state.selectedPlanId == updated.id ? updated : state.detail,
          mutating: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'plan.update',
          lastSaveTargetId: targetId,
          clearSaveError: true,
        ),
      );
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '保存计划失败');
      emit(
        state.copyWith(
          mutating: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'plan.update',
          lastSaveTargetId: targetId,
        ),
      );
      _reportError(e, '保存计划失败');
    }
  }

  Future<void> _onExecuted(PlanExecuted event, Emitter<PlansState> emit) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true));
    try {
      final res = await client.executePlan(
        event.planRef,
        mode: event.mode,
        stepKeys: event.stepKeys,
        roleOverrides: event.roleOverrides,
      );
      emit(
        state.copyWith(
          plans: _upsertPlanSummary(state.plans, res.plan),
          detail: state.selectedPlanId == res.plan.id ? res.plan : state.detail,
          mutating: false,
        ),
      );
      connection.emitLocalChange(const HubChangeEvent(kind: 'ticket'));
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '执行计划失败');
    }
  }

  Future<void> _onBacklogStarted(
    PlanBacklogStarted event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true));
    try {
      final res = await client.startPlanBacklog(
        event.planRef,
        ticketIds: event.ticketIds,
      );
      emit(
        state.copyWith(
          plans: _upsertPlanSummary(state.plans, res.plan),
          detail: state.selectedPlanId == res.plan.id ? res.plan : state.detail,
          mutating: false,
        ),
      );
      connection.emitLocalChange(const HubChangeEvent(kind: 'ticket'));
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '启动待执行任务失败');
    }
  }

  Future<void> _onAccepted(PlanAccepted event, Emitter<PlansState> emit) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true));
    try {
      final updated = await client.acceptPlan(
        event.planRef,
        skipHookIds: event.skipHookIds,
        approvedPlanHookIds: event.approvedPlanHookIds,
      );
      emit(
        state.copyWith(
          plans: _upsertPlanSummary(state.plans, updated),
          detail: state.selectedPlanId == updated.id ? updated : state.detail,
          mutating: false,
        ),
      );
      connection.emitLocalChange(const HubChangeEvent(kind: 'ticket'));
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '验收计划失败');
    }
  }

  Future<void> _onCancelled(
    PlanCancelled event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true));
    try {
      final updated = await client.cancelPlan(
        event.planRef,
        stopRunningTickets: event.stopRunningTickets,
        reason: event.reason,
        skipHookIds: event.skipHookIds,
        approvedPlanHookIds: event.approvedPlanHookIds,
      );
      emit(
        state.copyWith(
          plans: _upsertPlanSummary(state.plans, updated),
          detail: state.selectedPlanId == updated.id ? updated : state.detail,
          mutating: false,
        ),
      );
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '取消计划失败');
    }
  }

  Future<void> _onPlanHookSaved(
    PlanHookSaved event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true));
    try {
      await client.savePlanHook(
        planRef: event.planRef,
        hookId: event.hookId,
        kind: event.kind,
        baseHookId: event.baseHookId,
        name: event.name,
        enabled: event.enabled,
        on: event.on,
        priority: event.priority,
        command: event.command,
        cwd: event.cwd,
        timeoutMs: event.timeoutMs,
        visibility: event.visibility,
        vars: event.vars,
      );
      final openId = state.selectedPlanId;
      final refreshed = openId != null ? await client.planDetail(openId) : null;
      emit(state.copyWith(detail: refreshed ?? state.detail, mutating: false));
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '保存计划 Hook 失败');
    }
  }

  Future<void> _onPlanHookDeleted(
    PlanHookDeleted event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true));
    try {
      await client.deletePlanHook(planRef: event.planRef, hookId: event.hookId);
      final openId = state.selectedPlanId;
      final refreshed = openId != null ? await client.planDetail(openId) : null;
      emit(state.copyWith(detail: refreshed ?? state.detail, mutating: false));
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '移除计划 Hook 失败');
    }
  }

  Future<void> _onPlanTargetSaved(
    PlanTargetSaved event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true));
    try {
      await client.savePlanTarget(
        planRef: event.planRef,
        key: event.key,
        path: event.path,
        kind: event.kind,
        note: event.note,
      );
      final openId = state.selectedPlanId;
      final refreshed = openId != null ? await client.planDetail(openId) : null;
      emit(state.copyWith(detail: refreshed ?? state.detail, mutating: false));
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '保存目标工作区失败');
    }
  }

  Future<void> _onPlanTargetDeleted(
    PlanTargetDeleted event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true));
    try {
      await client.deletePlanTarget(planRef: event.planRef, key: event.key);
      final openId = state.selectedPlanId;
      final refreshed = openId != null ? await client.planDetail(openId) : null;
      emit(state.copyWith(detail: refreshed ?? state.detail, mutating: false));
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '删除目标工作区失败');
    }
  }

  Future<void> _onPlanHookRunRetried(
    PlanHookRunRetried event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    if (client == null) return;
    try {
      await client.retryHookRun(event.runId);
      final openId = event.planId ?? state.selectedPlanId;
      connection.emitLocalChange(
        HubChangeEvent(kind: 'hook_run', planId: openId),
      );
    } catch (e) {
      _reportError(e, '重试 Hook 失败');
    }
  }

  Future<void> _onArchived(PlanArchived event, Emitter<PlansState> emit) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true));
    try {
      final updated = await client.archivePlan(event.planRef);
      emit(
        state.copyWith(
          plans: _upsertPlanSummary(state.plans, updated),
          detail: state.selectedPlanId == updated.id ? updated : state.detail,
          mutating: false,
        ),
      );
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '归档计划失败');
    }
  }

  Future<void> _onUnarchived(
    PlanUnarchived event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true));
    try {
      final updated = await client.unarchivePlan(event.planRef);
      emit(
        state.copyWith(
          plans: _upsertPlanSummary(state.plans, updated),
          detail: state.selectedPlanId == updated.id ? updated : state.detail,
          mutating: false,
        ),
      );
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '取消归档失败');
    }
  }

  Future<void> _onDeleted(PlanDeleted event, Emitter<PlansState> emit) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true));
    try {
      await client.deletePlan(event.planRef);
      int? deletedId = event.planRef is int ? event.planRef as int : null;
      for (final p in state.plans) {
        if (p.id == event.planRef || p.slug == event.planRef) {
          deletedId = p.id;
          break;
        }
      }
      if (deletedId == null &&
          (state.detail?.id == event.planRef ||
              state.detail?.slug == event.planRef)) {
        deletedId = state.detail?.id;
      }
      final remaining = state.plans
          .where((p) => p.id != event.planRef && p.slug != event.planRef)
          .toList();
      final nextDeleted = Set<int>.from(state.deletedPlanIds);
      if (deletedId != null && deletedId > 0) {
        nextDeleted.add(deletedId);
      }
      final wasSelected =
          state.selectedPlanId == event.planRef ||
          state.selectedPlanRef == event.planRef ||
          state.detail?.id == event.planRef ||
          state.detail?.slug == event.planRef;
      if (wasSelected) {
        _detailLoadSeq++;
      }
      emit(
        state.copyWith(
          plans: remaining,
          deletedPlanIds: nextDeleted,
          clearSelectedPlan: wasSelected,
          clearDetail: wasSelected,
          loadingDetail: wasSelected ? false : state.loadingDetail,
          clearDetailError: wasSelected,
          clearLastExport: wasSelected,
          hasLoaded: true,
          mutating: false,
        ),
      );
      connection.emitLocalChange(const HubChangeEvent(kind: 'ticket'));
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '删除计划失败');
    }
  }

  Future<void> _onExported(PlanExported event, Emitter<PlansState> emit) async {
    final client = _client;
    if (client == null) return;
    emit(state.copyWith(mutating: true, clearLastExport: true));
    try {
      final res = await client.exportPlan(
        event.planRef,
        writeToProject: event.writeToProject,
      );
      emit(state.copyWith(lastExport: res, mutating: false));
    } catch (e) {
      emit(state.copyWith(mutating: false));
      _reportError(e, '导出计划失败');
    }
  }

  Future<void> _onConversationRequested(
    PlanConversationRequested event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    if (client == null) return;
    final reset = event.reset || state.conversationPlanId != event.planId;
    final after = reset ? 0 : state.planConversationCursor;
    emit(
      state.copyWith(
        loadingConversation: true,
        clearConversation: reset,
        conversationPlanId: event.planId,
      ),
    );
    try {
      final snap = await client.conversation(
        after: after,
        to: 'plan:${event.planId}',
        waitMs: 0,
      );
      if (state.selectedPlanId != event.planId) return;
      final existing = reset
          ? const <ConversationItemView>[]
          : state.planConversation;
      final seen = existing.map((c) => c.id).toSet();
      final merged = [
        ...existing,
        for (final c in snap.items)
          if (seen.add(c.id)) c,
      ];
      final nextCursor = snap.cursor > after ? snap.cursor : after;
      emit(
        state.copyWith(
          planConversation: merged,
          planConversationCursor: nextCursor,
          conversationPlanId: event.planId,
          loadingConversation: false,
        ),
      );
    } catch (e) {
      emit(state.copyWith(loadingConversation: false));
      if (e is SuperAgentApiException && (e.status == 404 || e.status == 501)) {
        return;
      }
      _reportError(e, '加载计划对话失败');
    }
  }

  Future<void> _onActivityRequested(
    PlanActivityRequested event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    if (client == null) return;
    final existing = event.reset
        ? const <PlanActivityEntry>[]
        : (state.activitiesByPlanId[event.planId] ??
              const <PlanActivityEntry>[]);
    final after = existing.isEmpty ? 0 : existing.last.id;
    try {
      final incoming = await client.listPlanActivity(
        event.planId,
        after: after,
      );
      final seen = existing.map((a) => a.id).toSet();
      final additions = incoming.where((a) => !seen.contains(a.id)).toList();
      if (!event.reset && additions.isEmpty) {
        return;
      }
      final merged = [...existing, ...additions];
      final next = Map<int, List<PlanActivityEntry>>.from(
        state.activitiesByPlanId,
      )..[event.planId] = merged;
      emit(state.copyWith(activitiesByPlanId: next));
    } catch (e) {
      if (e is SuperAgentApiException && (e.status == 404 || e.status == 501)) {
        return;
      }
      // Best-effort activity polling: don't surface transient errors as fatal banners.
    }
  }

  Map<int, FailedComposerDraft> _withoutFailedDraftFor(int planId) {
    if (!state.failedDraftsByPlanId.containsKey(planId)) {
      return state.failedDraftsByPlanId;
    }
    return Map<int, FailedComposerDraft>.unmodifiable(
      Map<int, FailedComposerDraft>.from(state.failedDraftsByPlanId)
        ..remove(planId),
    );
  }

  Future<void> _onMessageSubmitted(
    PlanMessageSubmitted event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    final trimmed = event.text.trim();
    if (client == null || (trimmed.isEmpty && event.images.isEmpty)) return;
    emit(
      state.copyWith(
        sendingMessage: true,
        failedDraftsByPlanId: _withoutFailedDraftFor(event.planId),
      ),
    );
    try {
      await client.sendPlanMessage(
        planRef: event.planId,
        text: trimmed,
        requestId:
            'gui-plan-${event.planId}-${DateTime.now().microsecondsSinceEpoch}',
        replyToId: event.replyTarget?.conversationId,
        images: event.images,
      );
      emit(
        state.copyWith(
          sendingMessage: false,
          failedDraftsByPlanId: _withoutFailedDraftFor(event.planId),
        ),
      );
      add(PlanConversationRequested(event.planId));
      add(PlanActivityRequested(event.planId));
      add(PlanSelected(event.planId));
    } catch (e) {
      final failedText = (event.draftText ?? event.text).trim();
      final nextSeq = ++_failedDraftSeq;
      final nextDrafts =
          Map<int, FailedComposerDraft>.from(state.failedDraftsByPlanId)
            ..[event.planId] = FailedComposerDraft(
              nonce: nextSeq,
              text: failedText,
              images: List<ImageAttachmentView>.unmodifiable(event.images),
              replyTarget: event.replyTarget,
            );
      emit(
        state.copyWith(
          sendingMessage: false,
          failedDraftSeq: nextSeq,
          failedDraftsByPlanId: Map<int, FailedComposerDraft>.unmodifiable(
            nextDrafts,
          ),
        ),
      );
      _reportError(e, '发送计划消息失败');
    }
  }

  void _onQuestionResolved(
    PlanQuestionResolved event,
    Emitter<PlansState> emit,
  ) {
    final target = event.question;
    var changed = false;
    final nextItems = [
      for (final item in state.planConversation)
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
      emit(state.copyWith(planConversation: nextItems));
    }
    add(const _PendingQuestionsRequested());
  }

  /// Open questions per Plan that wait for the person; null keeps the last
  /// known counts when the Hub cannot list them.
  Future<Map<int, int>?> _fetchPendingHumanQuestions(
    PlanRepository client,
  ) async {
    try {
      final conv = connection.currentSession.repositories?.conversation;
      if (conv == null) return null;
      final open = await conv.questions();
      final counts = <int, int>{};
      for (final q in open) {
        final planId = q.planId;
        if (planId == null || q.isAgentTargeted || q.isSnoozed) continue;
        counts[planId] = (counts[planId] ?? 0) + 1;
      }
      return counts;
    } catch (_) {
      return null;
    }
  }

  Future<void> _onPendingQuestionsRequested(
    _PendingQuestionsRequested event,
    Emitter<PlansState> emit,
  ) async {
    final client = _client;
    if (client == null) return;
    final counts = await _fetchPendingHumanQuestions(client);
    if (counts == null) return;
    emit(state.copyWith(pendingHumanQuestionCounts: counts));
  }

  void _onHubChanged(_PlanHubChanged wrapper, Emitter<PlansState> emit) {
    final ev = wrapper.event;
    if (ev.kind == 'snooze') {
      add(const PlansRequested());
      final openPlanId = state.selectedPlanId;
      if (openPlanId != null &&
          (ev.planId == null || ev.planId == openPlanId)) {
        add(_PlanDetailRefreshed(openPlanId));
      }
      final convPlanId = state.conversationPlanId ?? state.selectedPlanId;
      if (convPlanId != null &&
          ev.questionId != null &&
          (ev.planId == null || ev.planId == convPlanId)) {
        add(PlanConversationRequested(convPlanId, reset: true));
      }
      return;
    }
    if (ev.kind == 'question') {
      add(const _PendingQuestionsRequested());
      final openId = state.conversationPlanId ?? state.selectedPlanId;
      if (openId != null && (ev.planId == null || ev.planId == openId)) {
        add(PlanConversationRequested(openId, reset: true));
      }
      return;
    }
    if (ev.kind == 'plan') {
      add(const PlansRequested());
      final openId = state.selectedPlanId;
      if (openId != null && (ev.planId == null || ev.planId == openId)) {
        add(_PlanDetailRefreshed(openId));
      }
      return;
    }
    if (ev.kind == 'hooks' || ev.kind == 'hook_run') {
      final openId = state.selectedPlanId;
      if (openId != null && (ev.planId == null || ev.planId == openId)) {
        add(_PlanDetailRefreshed(openId));
      }
      return;
    }
    if (ev.kind == 'plan_activity') {
      final targetPlanId = ev.planId ?? state.selectedPlanId;
      if (targetPlanId != null &&
          targetPlanId > 0 &&
          state.selectedPlanId == targetPlanId) {
        add(PlanActivityRequested(targetPlanId));
      }
      return;
    }
    if (ev.kind == 'conversation') {
      int? targetPlanId;
      final to = ev.to?.trim() ?? '';
      if (to.startsWith('plan:')) {
        targetPlanId = int.tryParse(to.substring(5));
      }
      targetPlanId ??= (to.isEmpty ? ev.planId : null);
      if (targetPlanId == null || targetPlanId <= 0) return;
      if (!state.plans.any((p) => p.id == targetPlanId) &&
          !state.deletedPlanIds.contains(targetPlanId)) {
        add(const PlansRequested());
      }
      if (state.selectedPlanId == targetPlanId) {
        add(PlanConversationRequested(targetPlanId));
      } else {
        final next = Map<int, int>.from(state.unreadConversationCounts);
        next[targetPlanId] = (next[targetPlanId] ?? 0) + 1;
        emit(state.copyWith(unreadConversationCounts: next));
      }
    }
  }

  @override
  Future<void> close() async {
    await _sync.dispose();
    return super.close();
  }
}
