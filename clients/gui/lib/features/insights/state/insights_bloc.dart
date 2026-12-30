import 'dart:async';
import 'dart:convert';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/state/async_data_slice.dart';
import '../../../data/repositories/insights_repository.dart';
import '../../../data/sync/connection_session_port.dart';
import '../../../data/sync/hub_sync_coordinator.dart';

/// Workflow sub-tabs within ObservabilityStage.
enum ObservabilitySubTab { overview, health, diagnostics }

/// Decision log, layered memories, usage summary, and admin debug diagnostics
/// of the connected Hub.
class InsightsState extends Equatable {
  static const int defaultDebugQueuesLimit = 20;
  static const int defaultDebugJournalLimit = 40;

  final List<DecisionLogEntryView> decisionLog;
  final List<MemoryEntryView> memories;
  final List<MemoryStandardKeyInfo> standardKeys;
  final Map<int, String> memoryDetailCache;
  final Set<int> loadingMemoryDetailIds;
  final Map<int, String> memoryDetailErrors;
  final List<String> memorySearchTerms;
  final List<MemoryEntryView>? memorySearchResults;
  final bool isSearchingMemories;
  final AsyncDataSlice<UsageSummaryView>? _explicitUsageSlice;
  final UsageSummaryView _usageFallback;
  final bool _isUsageLoadingFallback;
  final bool _hasUsageLoadedFallback;
  final DebugDoctorView? debugDoctor;
  final DebugQueuesView? debugQueues;
  final DebugJournalView? debugJournal;
  final String debugQueuesQueue;
  final String debugQueuesState;
  final int debugQueuesLimit;
  final String debugJournalKindPrefix;
  final String debugJournalTicketId;
  final int debugJournalLimit;
  final String? debugDoctorError;
  final String? debugQueuesError;
  final String? debugJournalError;
  final String? loadError;
  final bool isLoading;
  final bool hasLoaded;
  final bool isDecisionsLoading;
  final bool hasDecisionsLoaded;
  final bool isDebugLoading;
  final bool isDebugDoctorLoading;
  final bool isDebugQueuesLoading;
  final bool isDebugJournalLoading;
  final bool isExportingBundle;
  final String? lastExportedBundle;
  final int bundleExportNonce;
  final bool isSaving;
  final int saveSuccessNonce;
  final int saveErrorNonce;
  final String? lastSaveAction;
  final String? lastSaveTargetId;
  final String? saveError;
  final String? memorySaveError;

  const InsightsState({
    this.decisionLog = const [],
    this.memories = const [],
    this.standardKeys = const [],
    this.memoryDetailCache = const {},
    this.loadingMemoryDetailIds = const {},
    this.memoryDetailErrors = const {},
    this.memorySearchTerms = const [],
    this.memorySearchResults,
    this.isSearchingMemories = false,
    AsyncDataSlice<UsageSummaryView>? usageSlice,
    UsageSummaryView usage = const UsageSummaryView(),
    this.debugDoctor,
    this.debugQueues,
    this.debugJournal,
    this.debugQueuesQueue = 'all',
    this.debugQueuesState = 'all',
    this.debugQueuesLimit = defaultDebugQueuesLimit,
    this.debugJournalKindPrefix = '',
    this.debugJournalTicketId = '',
    this.debugJournalLimit = defaultDebugJournalLimit,
    this.debugDoctorError,
    this.debugQueuesError,
    this.debugJournalError,
    this.loadError,
    this.isLoading = false,
    this.hasLoaded = false,
    this.isDecisionsLoading = false,
    this.hasDecisionsLoaded = false,
    bool isUsageLoading = false,
    bool hasUsageLoaded = false,
    this.isDebugLoading = false,
    this.isDebugDoctorLoading = false,
    this.isDebugQueuesLoading = false,
    this.isDebugJournalLoading = false,
    this.isExportingBundle = false,
    this.lastExportedBundle,
    this.bundleExportNonce = 0,
    this.isSaving = false,
    this.saveSuccessNonce = 0,
    this.saveErrorNonce = 0,
    this.lastSaveAction,
    this.lastSaveTargetId,
    this.saveError,
    this.memorySaveError,
  }) : _explicitUsageSlice = usageSlice,
       _usageFallback = usage,
       _isUsageLoadingFallback = isUsageLoading,
       _hasUsageLoadedFallback = hasUsageLoaded;

  /// Async slice backing the Observability Overview usage summary.
  AsyncDataSlice<UsageSummaryView> get usageSlice =>
      _explicitUsageSlice ??
      AsyncDataSlice<UsageSummaryView>(
        data: _usageFallback,
        isLoading: _isUsageLoadingFallback,
        hasLoaded: _hasUsageLoadedFallback,
      );

  /// Backward-compatible read-only accessors backed by [usageSlice].
  UsageSummaryView get usage => usageSlice.data;
  bool get isUsageLoading => usageSlice.isLoading;
  bool get hasUsageLoaded => usageSlice.hasLoaded;

  int get pendingPromotionCount =>
      memories.where((m) => m.hasPendingPromotion).length;

  /// Resolves the full body of [memory] from either its inline `content` or the
  /// on-demand `memories/detail` hydration cache.
  String? resolvedMemoryContent(MemoryEntryView memory) {
    final inline = memory.content;
    if (inline != null && inline.isNotEmpty) return inline;
    return memoryDetailCache[memory.id];
  }

  /// Whether [memory] already has its full body available locally (either it
  /// has no body, came inline from the Hub, or was hydrated via `memories/detail`).
  bool isMemoryDetailLoaded(MemoryEntryView memory) {
    if (!memory.hasContent) return true;
    if (memory.content != null && memory.content!.isNotEmpty) return true;
    return memoryDetailCache.containsKey(memory.id);
  }

  /// First active diagnostics error across Doctor, queues, and journal panels.
  String? get debugError =>
      debugDoctorError ?? debugQueuesError ?? debugJournalError;

  InsightsState copyWith({
    List<DecisionLogEntryView>? decisionLog,
    List<MemoryEntryView>? memories,
    List<MemoryStandardKeyInfo>? standardKeys,
    Map<int, String>? memoryDetailCache,
    Set<int>? loadingMemoryDetailIds,
    Map<int, String>? memoryDetailErrors,
    List<String>? memorySearchTerms,
    List<MemoryEntryView>? memorySearchResults,
    bool clearMemorySearchResults = false,
    bool? isSearchingMemories,
    AsyncDataSlice<UsageSummaryView>? usageSlice,
    UsageSummaryView? usage,
    DebugDoctorView? debugDoctor,
    bool clearDebugDoctor = false,
    DebugQueuesView? debugQueues,
    bool clearDebugQueues = false,
    DebugJournalView? debugJournal,
    bool clearDebugJournal = false,
    String? debugQueuesQueue,
    String? debugQueuesState,
    int? debugQueuesLimit,
    String? debugJournalKindPrefix,
    String? debugJournalTicketId,
    int? debugJournalLimit,
    String? debugDoctorError,
    bool clearDebugDoctorError = false,
    String? debugQueuesError,
    bool clearDebugQueuesError = false,
    String? debugJournalError,
    bool clearDebugJournalError = false,
    String? loadError,
    bool clearLoadError = false,
    bool? isLoading,
    bool? hasLoaded,
    bool? isDecisionsLoading,
    bool? hasDecisionsLoaded,
    bool? isUsageLoading,
    bool? hasUsageLoaded,
    bool? isDebugLoading,
    bool? isDebugDoctorLoading,
    bool? isDebugQueuesLoading,
    bool? isDebugJournalLoading,
    bool? isExportingBundle,
    String? lastExportedBundle,
    bool clearLastExportedBundle = false,
    int? bundleExportNonce,
    bool? isSaving,
    int? saveSuccessNonce,
    int? saveErrorNonce,
    String? lastSaveAction,
    bool clearLastSaveAction = false,
    String? lastSaveTargetId,
    bool clearLastSaveTargetId = false,
    String? saveError,
    bool clearSaveError = false,
    String? memorySaveError,
    bool clearMemorySaveError = false,
  }) {
    AsyncDataSlice<UsageSummaryView>? nextUsageSlice = usageSlice;
    if (nextUsageSlice == null) {
      if (usage != null || isUsageLoading != null || hasUsageLoaded != null) {
        var slice = this.usageSlice;
        if (usage != null) {
          slice = slice.loaded(usage);
        }
        if (isUsageLoading == true) {
          slice = slice.loading();
        } else if (isUsageLoading == false && slice.isLoading) {
          slice = AsyncDataSlice<UsageSummaryView>(
            data: slice.data,
            isLoading: false,
            hasLoaded: slice.hasLoaded,
            error: slice.error,
          );
        }
        if (hasUsageLoaded != null && hasUsageLoaded != slice.hasLoaded) {
          slice = AsyncDataSlice<UsageSummaryView>(
            data: slice.data,
            isLoading: slice.isLoading,
            hasLoaded: hasUsageLoaded,
            error: slice.error,
          );
        }
        nextUsageSlice = slice;
      } else {
        nextUsageSlice = _explicitUsageSlice;
      }
    }
    return InsightsState(
      decisionLog: decisionLog ?? this.decisionLog,
      memories: memories ?? this.memories,
      standardKeys: standardKeys ?? this.standardKeys,
      memoryDetailCache: memoryDetailCache ?? this.memoryDetailCache,
      loadingMemoryDetailIds:
          loadingMemoryDetailIds ?? this.loadingMemoryDetailIds,
      memoryDetailErrors: memoryDetailErrors ?? this.memoryDetailErrors,
      memorySearchTerms: memorySearchTerms ?? this.memorySearchTerms,
      memorySearchResults: clearMemorySearchResults
          ? null
          : (memorySearchResults ?? this.memorySearchResults),
      isSearchingMemories: isSearchingMemories ?? this.isSearchingMemories,
      usageSlice: nextUsageSlice,
      usage: usage ?? _usageFallback,
      isUsageLoading: isUsageLoading ?? _isUsageLoadingFallback,
      hasUsageLoaded: hasUsageLoaded ?? _hasUsageLoadedFallback,
      debugDoctor: clearDebugDoctor ? null : (debugDoctor ?? this.debugDoctor),
      debugQueues: clearDebugQueues ? null : (debugQueues ?? this.debugQueues),
      debugJournal: clearDebugJournal
          ? null
          : (debugJournal ?? this.debugJournal),
      debugQueuesQueue: debugQueuesQueue ?? this.debugQueuesQueue,
      debugQueuesState: debugQueuesState ?? this.debugQueuesState,
      debugQueuesLimit: debugQueuesLimit ?? this.debugQueuesLimit,
      debugJournalKindPrefix:
          debugJournalKindPrefix ?? this.debugJournalKindPrefix,
      debugJournalTicketId: debugJournalTicketId ?? this.debugJournalTicketId,
      debugJournalLimit: debugJournalLimit ?? this.debugJournalLimit,
      debugDoctorError: clearDebugDoctorError
          ? null
          : (debugDoctorError ?? this.debugDoctorError),
      debugQueuesError: clearDebugQueuesError
          ? null
          : (debugQueuesError ?? this.debugQueuesError),
      debugJournalError: clearDebugJournalError
          ? null
          : (debugJournalError ?? this.debugJournalError),
      loadError: clearLoadError ? null : (loadError ?? this.loadError),
      isLoading: isLoading ?? this.isLoading,
      hasLoaded: hasLoaded ?? this.hasLoaded,
      isDecisionsLoading: isDecisionsLoading ?? this.isDecisionsLoading,
      hasDecisionsLoaded: hasDecisionsLoaded ?? this.hasDecisionsLoaded,
      isDebugLoading: isDebugLoading ?? this.isDebugLoading,
      isDebugDoctorLoading: isDebugDoctorLoading ?? this.isDebugDoctorLoading,
      isDebugQueuesLoading: isDebugQueuesLoading ?? this.isDebugQueuesLoading,
      isDebugJournalLoading:
          isDebugJournalLoading ?? this.isDebugJournalLoading,
      isExportingBundle: isExportingBundle ?? this.isExportingBundle,
      lastExportedBundle: clearLastExportedBundle
          ? null
          : (lastExportedBundle ?? this.lastExportedBundle),
      bundleExportNonce: bundleExportNonce ?? this.bundleExportNonce,
      isSaving: isSaving ?? this.isSaving,
      saveSuccessNonce: saveSuccessNonce ?? this.saveSuccessNonce,
      saveErrorNonce: saveErrorNonce ?? this.saveErrorNonce,
      lastSaveAction: clearLastSaveAction
          ? null
          : (lastSaveAction ?? this.lastSaveAction),
      lastSaveTargetId: clearLastSaveTargetId
          ? null
          : (lastSaveTargetId ?? this.lastSaveTargetId),
      saveError: clearSaveError ? null : (saveError ?? this.saveError),
      memorySaveError: clearMemorySaveError
          ? null
          : (memorySaveError ?? this.memorySaveError),
    );
  }

  @override
  List<Object?> get props => [
    decisionLog,
    memories,
    standardKeys,
    memoryDetailCache,
    loadingMemoryDetailIds,
    memoryDetailErrors,
    memorySearchTerms,
    memorySearchResults,
    isSearchingMemories,
    usageSlice,
    debugDoctor,
    debugQueues,
    debugJournal,
    debugQueuesQueue,
    debugQueuesState,
    debugQueuesLimit,
    debugJournalKindPrefix,
    debugJournalTicketId,
    debugJournalLimit,
    debugDoctorError,
    debugQueuesError,
    debugJournalError,
    loadError,
    isLoading,
    hasLoaded,
    isDecisionsLoading,
    hasDecisionsLoaded,
    isDebugLoading,
    isDebugDoctorLoading,
    isDebugQueuesLoading,
    isDebugJournalLoading,
    isExportingBundle,
    lastExportedBundle,
    bundleExportNonce,
    isSaving,
    saveSuccessNonce,
    saveErrorNonce,
    lastSaveAction,
    lastSaveTargetId,
    saveError,
    memorySaveError,
  ];
}

sealed class InsightsEvent extends Equatable {
  const InsightsEvent();

  @override
  List<Object?> get props => [];
}

final class InsightsDecisionAdded extends InsightsEvent {
  final String kind;
  final String topic;
  final String quote;
  final String? scope;

  const InsightsDecisionAdded({
    required this.kind,
    required this.topic,
    required this.quote,
    this.scope,
  });

  @override
  List<Object?> get props => [kind, topic, quote, scope];
}

final class InsightsDecisionUpdated extends InsightsEvent {
  final int id;
  final String kind;
  final String topic;
  final String quote;
  final String? scope;

  const InsightsDecisionUpdated({
    required this.id,
    required this.kind,
    required this.topic,
    required this.quote,
    this.scope,
  });

  @override
  List<Object?> get props => [id, kind, topic, quote, scope];
}

final class InsightsDecisionDeleted extends InsightsEvent {
  final int id;

  const InsightsDecisionDeleted(this.id);

  @override
  List<Object?> get props => [id];
}

final class InsightsHealthItemRetried extends InsightsEvent {
  final String kind;
  final int id;

  const InsightsHealthItemRetried({required this.kind, required this.id});

  @override
  List<Object?> get props => [kind, id];
}

final class InsightsHealthItemDismissed extends InsightsEvent {
  final String kind;
  final int id;

  const InsightsHealthItemDismissed({required this.kind, required this.id});

  @override
  List<Object?> get props => [kind, id];
}

final class InsightsMemorySaved extends InsightsEvent {
  final int? id;
  final String horizon;
  final String scopeKind;
  final String? scopeId;
  final String trust;
  final String key;
  final String abstractText;
  final String? content;

  const InsightsMemorySaved({
    this.id,
    required this.horizon,
    required this.scopeKind,
    this.scopeId,
    this.trust = 'confirmed',
    required this.key,
    required this.abstractText,
    this.content,
  });

  @override
  List<Object?> get props => [
    id,
    horizon,
    scopeKind,
    scopeId,
    trust,
    key,
    abstractText,
    content,
  ];
}

final class InsightsMemoryDeleted extends InsightsEvent {
  final int id;

  const InsightsMemoryDeleted(this.id);

  @override
  List<Object?> get props => [id];
}

final class InsightsMemoryPromoted extends InsightsEvent {
  final int id;
  final String? scopeKind;
  final String? scopeId;
  final String? key;
  final String? abstractText;
  final String? content;

  const InsightsMemoryPromoted({
    required this.id,
    this.scopeKind,
    this.scopeId,
    this.key,
    this.abstractText,
    this.content,
  });

  @override
  List<Object?> get props => [
    id,
    scopeKind,
    scopeId,
    key,
    abstractText,
    content,
  ];
}

final class InsightsMemoryPromotionDismissed extends InsightsEvent {
  final int id;

  const InsightsMemoryPromotionDismissed(this.id);

  @override
  List<Object?> get props => [id];
}

final class InsightsMemorySaveErrorCleared extends InsightsEvent {
  const InsightsMemorySaveErrorCleared();
}

final class InsightsSaveErrorCleared extends InsightsEvent {
  const InsightsSaveErrorCleared();
}

final class InsightsRefreshRequested extends InsightsEvent {
  const InsightsRefreshRequested();
}

final class InsightsDebugRefreshed extends InsightsEvent {
  final String? queuesQueue;
  final String? queuesState;
  final int? queuesLimit;
  final String? journalKindPrefix;
  final String? journalTicketId;
  final int? journalLimit;
  final bool includeDoctor;
  final bool includeQueues;
  final bool includeJournal;

  const InsightsDebugRefreshed({
    this.queuesQueue,
    this.queuesState,
    this.queuesLimit,
    this.journalKindPrefix,
    this.journalTicketId,
    this.journalLimit,
    this.includeDoctor = true,
    this.includeQueues = true,
    this.includeJournal = true,
  });

  @override
  List<Object?> get props => [
    queuesQueue,
    queuesState,
    queuesLimit,
    journalKindPrefix,
    journalTicketId,
    journalLimit,
    includeDoctor,
    includeQueues,
    includeJournal,
  ];
}

final class InsightsDebugBundleExported extends InsightsEvent {
  final String scope;
  final String? ref;
  final String format;

  const InsightsDebugBundleExported({
    this.scope = 'hub',
    this.ref,
    this.format = 'markdown',
  });

  @override
  List<Object?> get props => [scope, ref, format];
}

final class InsightsDecisionsStageActivated extends InsightsEvent {
  const InsightsDecisionsStageActivated();
}

final class InsightsDecisionsStageDeactivated extends InsightsEvent {
  const InsightsDecisionsStageDeactivated();
}

final class InsightsObservabilityTabActivated extends InsightsEvent {
  final ObservabilitySubTab tab;

  const InsightsObservabilityTabActivated(this.tab);

  @override
  List<Object?> get props => [tab];
}

final class InsightsObservabilityStageDeactivated extends InsightsEvent {
  const InsightsObservabilityStageDeactivated();
}

final class InsightsUsageReloadRequested extends InsightsEvent {
  const InsightsUsageReloadRequested();
}

final class InsightsMemoryDetailRequested extends InsightsEvent {
  final int id;

  const InsightsMemoryDetailRequested(this.id);

  @override
  List<Object?> get props => [id];
}

final class InsightsMemorySearchChanged extends InsightsEvent {
  final List<String> terms;

  const InsightsMemorySearchChanged(this.terms);

  @override
  List<Object?> get props => [terms];
}

final class _InsightsMemorySearchExecuted extends InsightsEvent {
  final List<String> terms;
  final int generation;

  const _InsightsMemorySearchExecuted(this.terms, this.generation);

  @override
  List<Object?> get props => [terms, generation];
}

final class _InsightsSynced extends InsightsEvent {
  const _InsightsSynced();
}

final class _InsightsRemoteChanged extends InsightsEvent {
  const _InsightsRemoteChanged();
}

final class _InsightsReset extends InsightsEvent {
  const _InsightsReset();
}

const _insightsChangeKinds = {'memory', 'question'};

/// Loads the decision log, layered memories, and usage summary for the session
/// owned by [ConnectionBloc], and records updates.
///
/// Follows the connection the same way as `GovernanceBloc`: on Hub connect or
/// reconnect, fetches only slim pending promotions plus any currently active
/// stage/sub-tab slice; defers off-screen slices to view activation and
/// hydrates full memory bodies on demand via `memories/detail`.
class InsightsBloc extends Bloc<InsightsEvent, InsightsState> {
  final ConnectionSessionPort _connection;
  final Duration searchDebounce;
  late final HubSyncCoordinator _sync;
  bool _remoteReloadActive = false;
  bool _remoteReloadQueued = false;

  bool _decisionsActive = false;
  bool _decisionsLoaded = false;
  bool _decisionsStale = false;

  ObservabilitySubTab? _activeObservabilityTab;
  bool _usageLoaded = false;
  bool _usageStale = false;
  bool _doctorLoaded = false;
  bool _doctorStale = false;
  bool _diagnosticsLoaded = false;
  bool _diagnosticsStale = false;

  Timer? _searchDebounceTimer;
  int _searchGeneration = 0;

  InsightsBloc({
    required ConnectionSessionPort connection,
    this.searchDebounce = const Duration(milliseconds: 250),
  }) : _connection = connection,
       super(const InsightsState()) {
    on<_InsightsSynced>(_onSynced);
    on<InsightsRefreshRequested>(_onRefreshRequested);
    on<_InsightsRemoteChanged>(_onRemoteChanged);
    on<_InsightsReset>(_onReset);
    on<InsightsDecisionsStageActivated>(_onDecisionsStageActivated);
    on<InsightsDecisionsStageDeactivated>(_onDecisionsStageDeactivated);
    on<InsightsObservabilityTabActivated>(_onObservabilityTabActivated);
    on<InsightsUsageReloadRequested>(_onUsageReloadRequested);
    on<InsightsObservabilityStageDeactivated>(_onObservabilityStageDeactivated);
    on<InsightsMemoryDetailRequested>(_onMemoryDetailRequested);
    on<InsightsMemorySearchChanged>(_onMemorySearchChanged);
    on<_InsightsMemorySearchExecuted>(_onMemorySearchExecuted);
    on<InsightsDecisionAdded>(_onDecisionAdded);
    on<InsightsDecisionUpdated>(_onDecisionUpdated);
    on<InsightsDecisionDeleted>(_onDecisionDeleted);
    on<InsightsMemorySaved>(_onMemorySaved);
    on<InsightsMemoryDeleted>(_onMemoryDeleted);
    on<InsightsMemoryPromoted>(_onMemoryPromoted);
    on<InsightsMemoryPromotionDismissed>(_onMemoryPromotionDismissed);
    on<InsightsMemorySaveErrorCleared>(
      (event, emit) => emit(state.copyWith(clearMemorySaveError: true)),
    );
    on<InsightsSaveErrorCleared>(
      (event, emit) => emit(state.copyWith(clearSaveError: true)),
    );
    on<InsightsHealthItemRetried>(_onHealthItemRetried);
    on<InsightsHealthItemDismissed>(_onHealthItemDismissed);
    on<InsightsDebugRefreshed>(_onDebugRefreshed);
    on<InsightsDebugBundleExported>(_onDebugBundleExported);
    _sync = HubSyncCoordinator(
      sessionPort: connection,
      onSync: (session, {required fresh}) => add(const _InsightsSynced()),
      onReset: () => add(const _InsightsReset()),
      changeFilter: (event) => _insightsChangeKinds.contains(event.kind),
      onChange: (event, session) {
        if (!isClosed) add(const _InsightsRemoteChanged());
      },
    );
  }

  InsightsRepository? get _client =>
      _connection.currentSession.repositories?.insights;

  Future<MemoriesResponse> _fetchMemoriesSafe(
    InsightsRepository client, {
    bool pendingPromotionOnly = false,
    bool includeArchived = false,
    bool includeContent = false,
    String? query,
  }) async {
    try {
      return await client.memories(
        pendingPromotionOnly: pendingPromotionOnly,
        includeArchived: includeArchived,
        includeContent: includeContent,
        query: query,
      );
    } on SuperAgentApiException catch (e) {
      if (e.status == 404 || e.status == 501) {
        return const MemoriesResponse();
      }
      rethrow;
    }
  }

  Future<({List<DecisionLogEntryView>? data, String? error})>
  _fetchDecisionLogIsolated(InsightsRepository client) async {
    try {
      return (data: await client.decisionLog(), error: null);
    } on SuperAgentApiException catch (e) {
      if (e.status == 404 || e.status == 501) {
        return (data: const <DecisionLogEntryView>[], error: null);
      }
      return (data: null, error: formatHubError(e, fallbackPrefix: '加载定论列表失败'));
    } catch (e) {
      return (data: null, error: formatHubError(e, fallbackPrefix: '加载定论列表失败'));
    }
  }

  Future<({UsageSummaryView? data, String? error})> _fetchUsageIsolated(
    InsightsRepository client,
  ) async {
    try {
      return (data: await client.usage(), error: null);
    } on SuperAgentApiException catch (e) {
      if (e.status == 404 || e.status == 501) {
        return (data: null, error: null);
      }
      return (data: null, error: formatHubError(e, fallbackPrefix: '加载用量统计失败'));
    } catch (e) {
      return (data: null, error: formatHubError(e, fallbackPrefix: '加载用量统计失败'));
    }
  }

  Future<({MemoriesResponse? data, String? error})> _fetchMemoriesIsolated(
    InsightsRepository client, {
    bool pendingPromotionOnly = false,
    bool includeArchived = false,
    bool includeContent = false,
  }) async {
    try {
      return (
        data: await client.memories(
          pendingPromotionOnly: pendingPromotionOnly,
          includeArchived: includeArchived,
          includeContent: includeContent,
        ),
        error: null,
      );
    } on SuperAgentApiException catch (e) {
      if (e.status == 404 || e.status == 501) {
        return (data: const MemoriesResponse(), error: null);
      }
      return (
        data: null,
        error: formatHubError(e, fallbackPrefix: '加载记忆与定论失败'),
      );
    } catch (e) {
      return (
        data: null,
        error: formatHubError(e, fallbackPrefix: '加载记忆与定论失败'),
      );
    }
  }

  Future<List<MemoryEntryView>> _searchMemoriesOnHub(
    InsightsRepository client,
    List<String> terms,
  ) async {
    final normalized = [
      for (final t in terms)
        if (t.trim().isNotEmpty) t.trim(),
    ];
    if (normalized.isEmpty) return const [];
    if (normalized.length == 1) {
      final res = await _fetchMemoriesSafe(
        client,
        includeArchived: true,
        includeContent: false,
        query: normalized.first,
      );
      return res.memories;
    }
    final uniqueTerms = normalized.toSet().toList();
    final responses = await Future.wait([
      for (final term in uniqueTerms)
        _fetchMemoriesSafe(
          client,
          includeArchived: true,
          includeContent: false,
          query: term,
        ),
    ]);
    var intersectionIds = responses.first.memories.map((m) => m.id).toSet();
    for (var i = 1; i < responses.length; i++) {
      final nextIds = responses[i].memories.map((m) => m.id).toSet();
      intersectionIds = intersectionIds.intersection(nextIds);
      if (intersectionIds.isEmpty) return const [];
    }
    return responses.first.memories
        .where((m) => intersectionIds.contains(m.id))
        .toList();
  }

  Future<({DebugDoctorView? data, String? error})> _fetchDebugDoctorIsolated(
    InsightsRepository client,
  ) async {
    try {
      return (data: await client.debugDoctor(), error: null);
    } on SuperAgentApiException catch (e) {
      if (e.status == 403 || e.status == 404 || e.status == 501) {
        return (data: null, error: null);
      }
      return (
        data: null,
        error: formatHubError(e, fallbackPrefix: '加载 Doctor 自检失败'),
      );
    } catch (e) {
      return (
        data: null,
        error: formatHubError(e, fallbackPrefix: '加载 Doctor 自检失败'),
      );
    }
  }

  Future<({DebugQueuesView? data, String? error})> _fetchDebugQueuesIsolated(
    InsightsRepository client, {
    required String queue,
    required String state,
    required int limit,
  }) async {
    try {
      return (
        data: await client.debugQueues(
          queue: queue,
          state: state,
          limit: limit,
        ),
        error: null,
      );
    } on SuperAgentApiException catch (e) {
      if (e.status == 403 || e.status == 404 || e.status == 501) {
        return (data: null, error: null);
      }
      return (data: null, error: formatHubError(e, fallbackPrefix: '加载队列监控失败'));
    } catch (e) {
      return (data: null, error: formatHubError(e, fallbackPrefix: '加载队列监控失败'));
    }
  }

  Future<({DebugJournalView? data, String? error})> _fetchDebugJournalIsolated(
    InsightsRepository client, {
    String kindPrefix = '',
    String ticketId = '',
    required int limit,
  }) async {
    try {
      final trimmedTicketId = ticketId.trim();
      return (
        data: await client.debugJournal(
          kindPrefix: kindPrefix.isEmpty ? null : kindPrefix,
          ticketId: trimmedTicketId.isEmpty ? null : trimmedTicketId,
          limit: limit,
        ),
        error: null,
      );
    } on SuperAgentApiException catch (e) {
      if (e.status == 403 || e.status == 404 || e.status == 501) {
        return (data: null, error: null);
      }
      return (data: null, error: formatHubError(e, fallbackPrefix: '加载事件流失败'));
    } catch (e) {
      return (data: null, error: formatHubError(e, fallbackPrefix: '加载事件流失败'));
    }
  }

  Future<void> _onSynced(_InsightsSynced event, Emitter<InsightsState> emit) =>
      _syncInsights(emit);

  Future<void> _onRefreshRequested(
    InsightsRefreshRequested event,
    Emitter<InsightsState> emit,
  ) => _syncInsights(emit);

  Future<void> _syncInsights(Emitter<InsightsState> emit) async {
    final active = _client;
    if (active == null) return;
    final isAdmin = _connection.currentSession.isAdmin;
    final loadDecisions = _decisionsActive;
    final loadUsage = _activeObservabilityTab == ObservabilitySubTab.overview;
    final loadDoctor =
        isAdmin && _activeObservabilityTab == ObservabilitySubTab.health;
    final loadDiagnostics =
        isAdmin && _activeObservabilityTab == ObservabilitySubTab.diagnostics;

    _decisionsStale = true;
    _usageStale = true;
    _doctorStale = true;
    _diagnosticsStale = true;

    emit(
      state.copyWith(
        isLoading: true,
        clearLoadError: true,
        isDecisionsLoading: loadDecisions ? true : state.isDecisionsLoading,
        usageSlice: loadUsage ? state.usageSlice.loading() : null,
        isDebugDoctorLoading: loadDoctor,
        isDebugQueuesLoading: loadDiagnostics,
        isDebugJournalLoading: loadDiagnostics,
        memoryDetailCache: const {},
        loadingMemoryDetailIds: const {},
        memoryDetailErrors: const {},
        clearMemorySearchResults: true,
      ),
    );
    final memoriesFuture = loadDecisions
        ? _fetchMemoriesIsolated(
            active,
            includeArchived: true,
            includeContent: false,
          )
        : _fetchMemoriesIsolated(
            active,
            pendingPromotionOnly: true,
            includeContent: false,
          );
    final decisionsFuture = loadDecisions
        ? _fetchDecisionLogIsolated(active)
        : null;
    final usageFuture = loadUsage ? _fetchUsageIsolated(active) : null;
    final doctorFuture = loadDoctor ? _fetchDebugDoctorIsolated(active) : null;
    final queuesFuture = loadDiagnostics
        ? _fetchDebugQueuesIsolated(
            active,
            queue: state.debugQueuesQueue,
            state: state.debugQueuesState,
            limit: state.debugQueuesLimit,
          )
        : null;
    final journalFuture = loadDiagnostics
        ? _fetchDebugJournalIsolated(
            active,
            kindPrefix: state.debugJournalKindPrefix,
            ticketId: state.debugJournalTicketId,
            limit: state.debugJournalLimit,
          )
        : null;

    final futures = <Future<Object?>>[
      memoriesFuture,
      ?decisionsFuture,
      ?usageFuture,
      ?doctorFuture,
      ?queuesFuture,
      ?journalFuture,
    ];
    final results = await Future.wait(futures);
    if (isClosed || !identical(_client, active)) return;

    var idx = 0;
    final memRes = results[idx++] as ({MemoriesResponse? data, String? error});
    final decisionsRes = decisionsFuture != null
        ? results[idx++] as ({List<DecisionLogEntryView>? data, String? error})
        : null;
    final usageRes = usageFuture != null
        ? results[idx++] as ({UsageSummaryView? data, String? error})
        : null;
    final doctorRes = doctorFuture != null
        ? results[idx++] as ({DebugDoctorView? data, String? error})
        : null;
    final queuesRes = queuesFuture != null
        ? results[idx++] as ({DebugQueuesView? data, String? error})
        : null;
    final journalRes = journalFuture != null
        ? results[idx++] as ({DebugJournalView? data, String? error})
        : null;

    final listLoadError = memRes.error ?? decisionsRes?.error;
    if (loadDecisions && listLoadError == null) {
      _decisionsLoaded = true;
      _decisionsStale = false;
    }
    if (loadUsage && usageRes?.error == null) {
      _usageLoaded = true;
      _usageStale = false;
    }
    if (loadDoctor) {
      _doctorLoaded = true;
      _doctorStale = false;
    }
    if (loadDiagnostics) {
      _diagnosticsLoaded = true;
      _diagnosticsStale = false;
    }

    emit(
      state.copyWith(
        decisionLog: decisionsRes?.data,
        memories: memRes.data?.memories,
        standardKeys: memRes.data?.standardKeys,
        usageSlice: usageRes == null
            ? null
            : usageRes.error != null
            ? state.usageSlice.failed(usageRes.error!)
            : state.usageSlice.loaded(usageRes.data ?? state.usageSlice.data),
        loadError: listLoadError,
        clearLoadError: listLoadError == null,
        debugDoctor: doctorRes?.data,
        clearDebugDoctor: !isAdmin || (loadDoctor && doctorRes?.data == null),
        debugDoctorError: doctorRes?.error,
        clearDebugDoctorError:
            !isAdmin || (loadDoctor && doctorRes?.error == null),
        debugQueues: queuesRes?.data,
        clearDebugQueues:
            !isAdmin || (loadDiagnostics && queuesRes?.data == null),
        debugQueuesError: queuesRes?.error,
        clearDebugQueuesError:
            !isAdmin || (loadDiagnostics && queuesRes?.error == null),
        debugJournal: journalRes?.data,
        clearDebugJournal:
            !isAdmin || (loadDiagnostics && journalRes?.data == null),
        debugJournalError: journalRes?.error,
        clearDebugJournalError:
            !isAdmin || (loadDiagnostics && journalRes?.error == null),
        isLoading: false,
        hasLoaded: true,
        isDecisionsLoading: false,
        hasDecisionsLoaded: (loadDecisions && listLoadError == null)
            ? true
            : state.hasDecisionsLoaded,
        isDebugDoctorLoading: false,
        isDebugQueuesLoading: false,
        isDebugJournalLoading: false,
      ),
    );
    final firstError = listLoadError ?? usageRes?.error;
    if (firstError != null) {
      _connection.reportError(firstError);
    }
  }

  Future<void> _onDecisionsStageActivated(
    InsightsDecisionsStageActivated event,
    Emitter<InsightsState> emit,
  ) async {
    _decisionsActive = true;
    final active = _client;
    if (active == null) return;
    if (_decisionsLoaded && !_decisionsStale) return;
    emit(state.copyWith(isDecisionsLoading: true, clearLoadError: true));
    final results = await Future.wait([
      _fetchDecisionLogIsolated(active),
      _fetchMemoriesIsolated(
        active,
        includeArchived: true,
        includeContent: false,
      ),
    ]);
    if (isClosed || !identical(_client, active)) return;
    final decisionsRes =
        results[0] as ({List<DecisionLogEntryView>? data, String? error});
    final memRes = results[1] as ({MemoriesResponse? data, String? error});
    final listLoadError = memRes.error ?? decisionsRes.error;
    if (listLoadError == null) {
      _decisionsLoaded = true;
      _decisionsStale = false;
    }
    emit(
      state.copyWith(
        decisionLog: decisionsRes.data,
        memories: memRes.data?.memories,
        standardKeys: memRes.data?.standardKeys,
        loadError: listLoadError,
        clearLoadError: listLoadError == null,
        isDecisionsLoading: false,
        hasDecisionsLoaded: listLoadError == null
            ? true
            : state.hasDecisionsLoaded,
        hasLoaded: true,
      ),
    );
    if (listLoadError != null) {
      _connection.reportError(listLoadError);
    }
  }

  void _onDecisionsStageDeactivated(
    InsightsDecisionsStageDeactivated event,
    Emitter<InsightsState> emit,
  ) {
    _decisionsActive = false;
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = null;
    _searchGeneration++;
    if (state.memorySearchTerms.isNotEmpty ||
        state.memorySearchResults != null ||
        state.isSearchingMemories) {
      emit(
        state.copyWith(
          memorySearchTerms: const [],
          clearMemorySearchResults: true,
          isSearchingMemories: false,
        ),
      );
    }
  }

  Future<void> _onObservabilityTabActivated(
    InsightsObservabilityTabActivated event,
    Emitter<InsightsState> emit,
  ) async {
    _activeObservabilityTab = event.tab;
    final active = _client;
    if (active == null) return;
    final isAdmin = _connection.currentSession.isAdmin;

    switch (event.tab) {
      case ObservabilitySubTab.overview:
        if (_usageLoaded && !_usageStale && !state.usageSlice.hasError) return;
        await _reloadUsage(active, emit);
      case ObservabilitySubTab.health:
        if (!isAdmin || (_doctorLoaded && !_doctorStale)) return;
        emit(
          state.copyWith(
            isDebugDoctorLoading: true,
            clearDebugDoctorError: true,
          ),
        );
        final doctorRes = await _fetchDebugDoctorIsolated(active);
        if (isClosed || !identical(_client, active)) return;
        _doctorLoaded = true;
        _doctorStale = false;
        emit(
          state.copyWith(
            debugDoctor: doctorRes.data,
            clearDebugDoctor: doctorRes.data == null,
            debugDoctorError: doctorRes.error,
            clearDebugDoctorError: doctorRes.error == null,
            isDebugDoctorLoading: false,
          ),
        );
      case ObservabilitySubTab.diagnostics:
        if (!isAdmin || (_diagnosticsLoaded && !_diagnosticsStale)) return;
        emit(
          state.copyWith(
            isDebugQueuesLoading: true,
            isDebugJournalLoading: true,
            clearDebugQueuesError: true,
            clearDebugJournalError: true,
          ),
        );
        final results = await Future.wait([
          _fetchDebugQueuesIsolated(
            active,
            queue: state.debugQueuesQueue,
            state: state.debugQueuesState,
            limit: state.debugQueuesLimit,
          ),
          _fetchDebugJournalIsolated(
            active,
            kindPrefix: state.debugJournalKindPrefix,
            ticketId: state.debugJournalTicketId,
            limit: state.debugJournalLimit,
          ),
        ]);
        if (isClosed || !identical(_client, active)) return;
        final queuesRes =
            results[0] as ({DebugQueuesView? data, String? error});
        final journalRes =
            results[1] as ({DebugJournalView? data, String? error});
        _diagnosticsLoaded = true;
        _diagnosticsStale = false;
        emit(
          state.copyWith(
            debugQueues: queuesRes.data,
            clearDebugQueues: queuesRes.data == null,
            debugQueuesError: queuesRes.error,
            clearDebugQueuesError: queuesRes.error == null,
            debugJournal: journalRes.data,
            clearDebugJournal: journalRes.data == null,
            debugJournalError: journalRes.error,
            clearDebugJournalError: journalRes.error == null,
            isDebugQueuesLoading: false,
            isDebugJournalLoading: false,
          ),
        );
    }
  }

  void _onObservabilityStageDeactivated(
    InsightsObservabilityStageDeactivated event,
    Emitter<InsightsState> emit,
  ) {
    _activeObservabilityTab = null;
  }

  Future<void> _onUsageReloadRequested(
    InsightsUsageReloadRequested event,
    Emitter<InsightsState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    await _reloadUsage(active, emit);
  }

  Future<void> _reloadUsage(
    InsightsRepository active,
    Emitter<InsightsState> emit,
  ) async {
    emit(state.copyWith(usageSlice: state.usageSlice.loading()));
    final usageRes = await _fetchUsageIsolated(active);
    if (isClosed || !identical(_client, active)) return;
    if (usageRes.error == null) {
      _usageLoaded = true;
      _usageStale = false;
      emit(
        state.copyWith(
          usageSlice: state.usageSlice.loaded(
            usageRes.data ?? state.usageSlice.data,
          ),
          hasLoaded: true,
        ),
      );
    } else {
      emit(
        state.copyWith(usageSlice: state.usageSlice.failed(usageRes.error!)),
      );
      _connection.reportError(usageRes.error!);
    }
  }

  Future<void> _onMemoryDetailRequested(
    InsightsMemoryDetailRequested event,
    Emitter<InsightsState> emit,
  ) async {
    final id = event.id;
    if (state.memoryDetailCache.containsKey(id) ||
        state.loadingMemoryDetailIds.contains(id)) {
      return;
    }
    // If full content is already present inline (e.g. older Hub), cache it without an RPC.
    for (final m in [...state.memories, ...?state.memorySearchResults]) {
      if (m.id == id && m.content != null && m.content!.isNotEmpty) {
        emit(
          state.copyWith(
            memoryDetailCache: {...state.memoryDetailCache, id: m.content!},
            memoryDetailErrors: {...state.memoryDetailErrors}..remove(id),
          ),
        );
        return;
      }
    }
    final active = _client;
    if (active == null) return;
    emit(
      state.copyWith(
        loadingMemoryDetailIds: {...state.loadingMemoryDetailIds, id},
        memoryDetailErrors: {...state.memoryDetailErrors}..remove(id),
      ),
    );
    try {
      final detail = await active.memoryDetail(id);
      if (isClosed || !identical(_client, active)) return;
      emit(
        state.copyWith(
          memoryDetailCache: {
            ...state.memoryDetailCache,
            id: detail.content ?? '',
          },
          loadingMemoryDetailIds: {...state.loadingMemoryDetailIds}..remove(id),
          memoryDetailErrors: {...state.memoryDetailErrors}..remove(id),
        ),
      );
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      final msg = formatHubError(e, fallbackPrefix: '加载记忆详情失败');
      emit(
        state.copyWith(
          loadingMemoryDetailIds: {...state.loadingMemoryDetailIds}..remove(id),
          memoryDetailErrors: {...state.memoryDetailErrors, id: msg},
        ),
      );
    }
  }

  void _onMemorySearchChanged(
    InsightsMemorySearchChanged event,
    Emitter<InsightsState> emit,
  ) {
    final normalized = [
      for (final t in event.terms)
        if (t.trim().isNotEmpty) t.trim(),
    ];
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = null;
    _searchGeneration++;
    final gen = _searchGeneration;

    if (normalized.isEmpty) {
      if (state.memorySearchTerms.isNotEmpty ||
          state.memorySearchResults != null ||
          state.isSearchingMemories) {
        emit(
          state.copyWith(
            memorySearchTerms: const [],
            clearMemorySearchResults: true,
            isSearchingMemories: false,
          ),
        );
      }
      return;
    }

    emit(
      state.copyWith(memorySearchTerms: normalized, isSearchingMemories: true),
    );
    if (searchDebounce <= Duration.zero) {
      add(_InsightsMemorySearchExecuted(normalized, gen));
    } else {
      _searchDebounceTimer = Timer(searchDebounce, () {
        if (!isClosed) {
          add(_InsightsMemorySearchExecuted(normalized, gen));
        }
      });
    }
  }

  Future<void> _onMemorySearchExecuted(
    _InsightsMemorySearchExecuted event,
    Emitter<InsightsState> emit,
  ) async {
    if (event.generation != _searchGeneration) return;
    final active = _client;
    if (active == null) {
      emit(state.copyWith(isSearchingMemories: false));
      return;
    }
    try {
      final results = await _searchMemoriesOnHub(active, event.terms);
      if (isClosed ||
          !identical(_client, active) ||
          event.generation != _searchGeneration) {
        return;
      }
      emit(
        state.copyWith(
          memorySearchResults: results,
          isSearchingMemories: false,
        ),
      );
    } catch (_) {
      if (isClosed ||
          !identical(_client, active) ||
          event.generation != _searchGeneration) {
        return;
      }
      emit(state.copyWith(isSearchingMemories: false));
    }
  }

  Future<void> _onDebugRefreshed(
    InsightsDebugRefreshed event,
    Emitter<InsightsState> emit,
  ) async {
    final active = _client;
    if (active == null || !_connection.currentSession.isAdmin) return;
    final queuesQueue = event.queuesQueue ?? state.debugQueuesQueue;
    final queuesState = event.queuesState ?? state.debugQueuesState;
    final queuesLimit = event.queuesLimit ?? state.debugQueuesLimit;
    final prefix = event.journalKindPrefix ?? state.debugJournalKindPrefix;
    final ticketId = (event.journalTicketId ?? state.debugJournalTicketId)
        .trim();
    final journalLimit = event.journalLimit ?? state.debugJournalLimit;
    final includeDoctor = event.includeDoctor;
    final includeQueues = event.includeQueues;
    final includeJournal = event.includeJournal;
    emit(
      state.copyWith(
        isDebugLoading: true,
        isDebugDoctorLoading: includeDoctor ? true : state.isDebugDoctorLoading,
        isDebugQueuesLoading: includeQueues ? true : state.isDebugQueuesLoading,
        isDebugJournalLoading: includeJournal
            ? true
            : state.isDebugJournalLoading,
        debugQueuesQueue: queuesQueue,
        debugQueuesState: queuesState,
        debugQueuesLimit: queuesLimit,
        debugJournalKindPrefix: prefix,
        debugJournalTicketId: ticketId,
        debugJournalLimit: journalLimit,
        clearDebugDoctorError: includeDoctor,
        clearDebugQueuesError: includeQueues,
        clearDebugJournalError: includeJournal,
      ),
    );
    final doctorFuture = includeDoctor
        ? _fetchDebugDoctorIsolated(active)
        : Future.value((
            data: state.debugDoctor,
            error: state.debugDoctorError,
          ));
    final queuesFuture = includeQueues
        ? _fetchDebugQueuesIsolated(
            active,
            queue: queuesQueue,
            state: queuesState,
            limit: queuesLimit,
          )
        : Future.value((
            data: state.debugQueues,
            error: state.debugQueuesError,
          ));
    final journalFuture = includeJournal
        ? _fetchDebugJournalIsolated(
            active,
            kindPrefix: prefix,
            ticketId: ticketId,
            limit: journalLimit,
          )
        : Future.value((
            data: state.debugJournal,
            error: state.debugJournalError,
          ));
    final results = await Future.wait([
      doctorFuture,
      queuesFuture,
      journalFuture,
    ]);
    final doctorRes = results[0] as ({DebugDoctorView? data, String? error});
    final queuesRes = results[1] as ({DebugQueuesView? data, String? error});
    final journalRes = results[2] as ({DebugJournalView? data, String? error});
    emit(
      state.copyWith(
        debugDoctor: doctorRes.data,
        clearDebugDoctor: includeDoctor && doctorRes.data == null,
        debugDoctorError: doctorRes.error,
        clearDebugDoctorError: includeDoctor && doctorRes.error == null,
        debugQueues: queuesRes.data,
        clearDebugQueues: includeQueues && queuesRes.data == null,
        debugQueuesError: queuesRes.error,
        clearDebugQueuesError: includeQueues && queuesRes.error == null,
        debugJournal: journalRes.data,
        clearDebugJournal: includeJournal && journalRes.data == null,
        debugJournalError: journalRes.error,
        clearDebugJournalError: includeJournal && journalRes.error == null,
        isDebugLoading: false,
        isDebugDoctorLoading: false,
        isDebugQueuesLoading: false,
        isDebugJournalLoading: false,
      ),
    );
    final firstError =
        (includeDoctor ? doctorRes.error : null) ??
        (includeQueues ? queuesRes.error : null) ??
        (includeJournal ? journalRes.error : null);
    if (firstError != null) {
      _connection.reportError(firstError);
    }
  }

  Future<void> _onDebugBundleExported(
    InsightsDebugBundleExported event,
    Emitter<InsightsState> emit,
  ) async {
    final active = _client;
    if (active == null || !_connection.currentSession.isAdmin) return;
    emit(state.copyWith(isExportingBundle: true));
    try {
      final res = await active.debugBundle(
        scope: event.scope,
        ref: event.ref,
        format: event.format,
      );
      final String text;
      if (event.format == 'json') {
        text = const JsonEncoder.withIndent('  ')
            .convert(res.bundle ?? const <String, dynamic>{});
      } else {
        text =
            res.markdown ??
            const JsonEncoder.withIndent('  ')
                .convert(res.bundle ?? const <String, dynamic>{});
      }
      emit(
        state.copyWith(
          isExportingBundle: false,
          lastExportedBundle: text,
          bundleExportNonce: state.bundleExportNonce + 1,
        ),
      );
      _connection.clearError();
    } catch (e) {
      emit(state.copyWith(isExportingBundle: false));
      _connection.reportError(formatHubError(e, fallbackPrefix: '导出诊断包失败'));
    }
  }

  Future<void> _onRemoteChanged(
    _InsightsRemoteChanged event,
    Emitter<InsightsState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    if (_remoteReloadActive) {
      _remoteReloadQueued = true;
      return;
    }
    _remoteReloadActive = true;
    try {
      do {
        _remoteReloadQueued = false;
        if (!_decisionsActive) {
          _decisionsStale = true;
          final memRes = await _fetchMemoriesIsolated(
            active,
            pendingPromotionOnly: true,
            includeContent: false,
          );
          if (isClosed || !identical(_client, active)) return;
          final data = memRes.data;
          if (data != null) {
            emit(
              state.copyWith(
                memories: data.memories,
                standardKeys: data.standardKeys.isNotEmpty
                    ? data.standardKeys
                    : state.standardKeys,
                memoryDetailCache: const {},
                memoryDetailErrors: const {},
              ),
            );
          }
        } else {
          final searchTerms = state.memorySearchTerms;
          final results = await Future.wait([
            _fetchDecisionLogIsolated(active),
            _fetchMemoriesIsolated(
              active,
              includeArchived: true,
              includeContent: false,
            ),
            if (searchTerms.isNotEmpty)
              _searchMemoriesOnHub(
                active,
                searchTerms,
              ).then<List<MemoryEntryView>?>((v) => v, onError: (_) => null),
          ]);
          if (isClosed || !identical(_client, active)) return;
          final decisionsRes =
              results[0] as ({List<DecisionLogEntryView>? data, String? error});
          final memRes =
              results[1] as ({MemoriesResponse? data, String? error});
          final searchResults = searchTerms.isNotEmpty
              ? results[2] as List<MemoryEntryView>?
              : null;
          final listLoadError = memRes.error ?? decisionsRes.error;
          if (listLoadError == null) {
            _decisionsLoaded = true;
            _decisionsStale = false;
          }
          if (decisionsRes.data != null ||
              memRes.data != null ||
              searchResults != null) {
            emit(
              state.copyWith(
                decisionLog: decisionsRes.data,
                memories: memRes.data?.memories,
                standardKeys: memRes.data?.standardKeys,
                clearLoadError: listLoadError == null,
                memoryDetailCache: memRes.data != null ? const {} : null,
                memoryDetailErrors: memRes.data != null ? const {} : null,
                memorySearchResults: searchResults,
              ),
            );
          }
        }
      } while (_remoteReloadQueued && !isClosed && identical(_client, active));
    } catch (_) {
      // Background refresh failures shouldn't hijack an active error banner.
    } finally {
      _remoteReloadActive = false;
    }
  }

  void _onReset(_InsightsReset event, Emitter<InsightsState> emit) {
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = null;
    _searchGeneration++;
    _decisionsLoaded = false;
    _decisionsStale = false;
    _usageLoaded = false;
    _usageStale = false;
    _doctorLoaded = false;
    _doctorStale = false;
    _diagnosticsLoaded = false;
    _diagnosticsStale = false;
    emit(const InsightsState());
  }

  Future<MemoriesResponse> _refreshMemoriesAfterMutation(
    InsightsRepository active,
  ) {
    if (_decisionsActive || _decisionsLoaded) {
      return _fetchMemoriesSafe(
        active,
        includeArchived: true,
        includeContent: false,
      );
    }
    _decisionsStale = true;
    return _fetchMemoriesSafe(
      active,
      pendingPromotionOnly: true,
      includeContent: false,
    );
  }

  Future<void> _onMemorySaved(
    InsightsMemorySaved event,
    Emitter<InsightsState> emit,
  ) async {
    final targetId = '${event.id ?? event.key}';
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          isSaving: false,
          memorySaveError: '未连接到 Hub，无法保存记忆',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'memory.save',
          lastSaveTargetId: targetId,
        ),
      );
      return;
    }
    emit(state.copyWith(isSaving: true, clearMemorySaveError: true));
    try {
      final saved = await active.saveMemory(
        id: event.id,
        horizon: event.horizon,
        scopeKind: event.scopeKind,
        scopeId: event.scopeId,
        trust: event.trust,
        key: event.key,
        abstractText: event.abstractText,
        content: event.content,
      );
      final memRes = await _refreshMemoriesAfterMutation(active);
      if (isClosed || !identical(_client, active)) return;
      final nextCache = {...state.memoryDetailCache};
      if (event.id != null) nextCache.remove(event.id);
      nextCache[saved.id] = saved.content ?? '';
      final nextErrors = {...state.memoryDetailErrors}
        ..remove(event.id)
        ..remove(saved.id);
      emit(
        state.copyWith(
          memories: memRes.memories,
          standardKeys: memRes.standardKeys,
          memoryDetailCache: nextCache,
          memoryDetailErrors: nextErrors,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'memory.save',
          lastSaveTargetId: targetId,
          clearMemorySaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      final msg = formatHubError(e, fallbackPrefix: '保存记忆失败');
      emit(
        state.copyWith(
          isSaving: false,
          memorySaveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'memory.save',
          lastSaveTargetId: targetId,
        ),
      );
      _connection.reportError(msg);
    }
  }

  Future<void> _onMemoryDeleted(
    InsightsMemoryDeleted event,
    Emitter<InsightsState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    try {
      await active.deleteMemory(event.id);
      final memRes = await _refreshMemoriesAfterMutation(active);
      if (isClosed || !identical(_client, active)) return;
      emit(
        state.copyWith(
          memories: memRes.memories,
          standardKeys: memRes.standardKeys,
          memoryDetailCache: {...state.memoryDetailCache}..remove(event.id),
          memoryDetailErrors: {...state.memoryDetailErrors}..remove(event.id),
        ),
      );
      _connection.clearError();
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      _connection.reportError(formatHubError(e, fallbackPrefix: '删除记忆失败'));
    }
  }

  Future<void> _onMemoryPromoted(
    InsightsMemoryPromoted event,
    Emitter<InsightsState> emit,
  ) async {
    final targetId = '${event.id}';
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          isSaving: false,
          memorySaveError: '未连接到 Hub，无法提炼记忆',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'memory.promote',
          lastSaveTargetId: targetId,
        ),
      );
      return;
    }
    emit(state.copyWith(isSaving: true, clearMemorySaveError: true));
    try {
      await active.promoteMemory(
        id: event.id,
        scopeKind: event.scopeKind,
        scopeId: event.scopeId,
        key: event.key,
        abstractText: event.abstractText,
        content: event.content,
      );
      final memRes = await _refreshMemoriesAfterMutation(active);
      if (isClosed || !identical(_client, active)) return;
      emit(
        state.copyWith(
          memories: memRes.memories,
          standardKeys: memRes.standardKeys,
          memoryDetailCache: {...state.memoryDetailCache}..remove(event.id),
          memoryDetailErrors: {...state.memoryDetailErrors}..remove(event.id),
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'memory.promote',
          lastSaveTargetId: targetId,
          clearMemorySaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      final msg = formatHubError(e, fallbackPrefix: '提炼记忆失败');
      emit(
        state.copyWith(
          isSaving: false,
          memorySaveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'memory.promote',
          lastSaveTargetId: targetId,
        ),
      );
      _connection.reportError(msg);
    }
  }

  Future<void> _onMemoryPromotionDismissed(
    InsightsMemoryPromotionDismissed event,
    Emitter<InsightsState> emit,
  ) async {
    final active = _client;
    if (active == null || state.isSaving) return;
    emit(state.copyWith(isSaving: true, clearMemorySaveError: true));
    try {
      await active.dismissMemoryPromotion(event.id);
      final memRes = await _refreshMemoriesAfterMutation(active);
      if (isClosed || !identical(_client, active)) return;
      emit(
        state.copyWith(
          memories: memRes.memories,
          standardKeys: memRes.standardKeys,
          memoryDetailCache: {...state.memoryDetailCache}..remove(event.id),
          memoryDetailErrors: {...state.memoryDetailErrors}..remove(event.id),
          isSaving: false,
        ),
      );
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      final msg = formatHubError(e, fallbackPrefix: '忽略提炼建议失败');
      emit(
        state.copyWith(
          isSaving: false,
          memorySaveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'memory.dismiss_promotion',
          lastSaveTargetId: '${event.id}',
        ),
      );
      _connection.reportError(msg);
    }
  }

  Future<void> _onDecisionAdded(
    InsightsDecisionAdded event,
    Emitter<InsightsState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      await active.addDecisionLog(
        kind: event.kind,
        topic: event.topic,
        quote: event.quote,
        scope: event.scope,
      );
      final decisions = await active.decisionLog();
      emit(
        state.copyWith(
          decisionLog: decisions,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'decision.add',
          clearLastSaveTargetId: true,
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '记录定论失败');
      emit(
        state.copyWith(
          isSaving: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'decision.add',
          clearLastSaveTargetId: true,
        ),
      );
      _connection.reportError(msg);
    }
  }

  Future<void> _onDecisionUpdated(
    InsightsDecisionUpdated event,
    Emitter<InsightsState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      await active.updateDecisionLog(
        id: event.id,
        kind: event.kind,
        topic: event.topic,
        quote: event.quote,
        scope: event.scope ?? '',
      );
      final decisions = await active.decisionLog();
      emit(
        state.copyWith(
          decisionLog: decisions,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'decision.update',
          lastSaveTargetId: '${event.id}',
          clearSaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '更新定论失败');
      emit(
        state.copyWith(
          isSaving: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'decision.update',
          lastSaveTargetId: '${event.id}',
        ),
      );
      _connection.reportError(msg);
    }
  }

  Future<void> _onDecisionDeleted(
    InsightsDecisionDeleted event,
    Emitter<InsightsState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    try {
      await active.deleteDecisionLog(event.id);
      final decisions = await active.decisionLog();
      emit(state.copyWith(decisionLog: decisions));
      _connection.clearError();
    } catch (e) {
      _connection.reportError(formatHubError(e, fallbackPrefix: '删除定论失败'));
    }
  }

  Future<void> _onHealthItemRetried(
    InsightsHealthItemRetried event,
    Emitter<InsightsState> emit,
  ) async {
    final active = _client;
    if (active == null || state.isSaving) return;
    final targetId = '${event.kind}:${event.id}';
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      await active.retryHealthItem(kind: event.kind, id: event.id);
      if (isClosed || !identical(_client, active)) return;
      emit(state.copyWith(isSaving: false));
      _connection.requestHealthRefresh();
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      final msg = formatHubError(e, fallbackPrefix: '重试异常项失败');
      emit(
        state.copyWith(
          isSaving: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'health.retry',
          lastSaveTargetId: targetId,
        ),
      );
      _connection.reportError(msg);
    }
  }

  Future<void> _onHealthItemDismissed(
    InsightsHealthItemDismissed event,
    Emitter<InsightsState> emit,
  ) async {
    if (state.isSaving) return;
    final targetId = '${event.kind}:${event.id}';
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          isSaving: false,
          saveError: '尚未连接到 Hub，无法忽略异常项',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'health.dismiss',
          lastSaveTargetId: targetId,
        ),
      );
      return;
    }
    emit(state.copyWith(isSaving: true, clearSaveError: true));
    try {
      await active.dismissHealthItem(kind: event.kind, id: event.id);
      if (isClosed || !identical(_client, active)) return;
      emit(state.copyWith(isSaving: false));
      _connection.requestHealthRefresh();
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      final msg = formatHubError(e, fallbackPrefix: '忽略异常项失败');
      emit(
        state.copyWith(
          isSaving: false,
          saveError: msg,
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'health.dismiss',
          lastSaveTargetId: targetId,
        ),
      );
      _connection.reportError(msg);
    }
  }

  @override
  Future<void> close() async {
    _searchDebounceTimer?.cancel();
    _searchDebounceTimer = null;
    await _sync.dispose();
    return super.close();
  }
}
