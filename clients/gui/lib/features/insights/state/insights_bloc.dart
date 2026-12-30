import 'dart:async';
import 'dart:convert';

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../data/repositories/insights_repository.dart';
import '../../../data/sync/connection_session_port.dart';
import '../../../data/sync/hub_sync_coordinator.dart';

/// Decision log, layered memories, usage summary, and admin debug diagnostics
/// of the connected Hub.
class InsightsState extends Equatable {
  static const int defaultDebugQueuesLimit = 20;
  static const int defaultDebugJournalLimit = 40;

  final List<DecisionLogEntryView> decisionLog;
  final List<MemoryEntryView> memories;
  final List<MemoryStandardKeyInfo> standardKeys;
  final UsageSummaryView usage;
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
    this.usage = const UsageSummaryView(),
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
  });

  int get pendingPromotionCount =>
      memories.where((m) => m.hasPendingPromotion).length;

  /// First active diagnostics error across Doctor, queues, and journal panels.
  String? get debugError =>
      debugDoctorError ?? debugQueuesError ?? debugJournalError;

  InsightsState copyWith({
    List<DecisionLogEntryView>? decisionLog,
    List<MemoryEntryView>? memories,
    List<MemoryStandardKeyInfo>? standardKeys,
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
    return InsightsState(
      decisionLog: decisionLog ?? this.decisionLog,
      memories: memories ?? this.memories,
      standardKeys: standardKeys ?? this.standardKeys,
      usage: usage ?? this.usage,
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
    usage,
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
/// Follows the connection the same way as `GovernanceBloc`: reloads when
/// [HubConnectionState.syncGeneration] changes or `hub.changed` fires for
/// memories/questions, resets when the session ends, and reports failures
/// through [ConnectionErrorReported].
class InsightsBloc extends Bloc<InsightsEvent, InsightsState> {
  final ConnectionSessionPort _connection;
  late final HubSyncCoordinator _sync;
  bool _remoteReloadActive = false;
  bool _remoteReloadQueued = false;

  InsightsBloc({required ConnectionSessionPort connection})
    : _connection = connection,
      super(const InsightsState()) {
    on<_InsightsSynced>(_onSynced);
    on<InsightsRefreshRequested>(_onRefreshRequested);
    on<_InsightsRemoteChanged>(_onRemoteChanged);
    on<_InsightsReset>(_onReset);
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

  Future<MemoriesResponse> _fetchMemoriesSafe(InsightsRepository client) async {
    try {
      return await client.memories(includeArchived: true);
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
    InsightsRepository client,
  ) async {
    try {
      return (data: await client.memories(includeArchived: true), error: null);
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
    emit(
      state.copyWith(
        isLoading: true,
        clearLoadError: true,
        isDebugDoctorLoading: isAdmin,
        isDebugQueuesLoading: isAdmin,
        isDebugJournalLoading: isAdmin,
      ),
    );
    final results = await Future.wait([
      _fetchDecisionLogIsolated(active),
      _fetchUsageIsolated(active),
      _fetchMemoriesIsolated(active),
      if (isAdmin) _fetchDebugDoctorIsolated(active),
      if (isAdmin)
        _fetchDebugQueuesIsolated(
          active,
          queue: state.debugQueuesQueue,
          state: state.debugQueuesState,
          limit: state.debugQueuesLimit,
        ),
      if (isAdmin)
        _fetchDebugJournalIsolated(
          active,
          kindPrefix: state.debugJournalKindPrefix,
          ticketId: state.debugJournalTicketId,
          limit: state.debugJournalLimit,
        ),
    ]);
    if (isClosed) return;
    final decisionsRes =
        results[0] as ({List<DecisionLogEntryView>? data, String? error});
    final usageRes = results[1] as ({UsageSummaryView? data, String? error});
    final memRes = results[2] as ({MemoriesResponse? data, String? error});
    final doctorRes = isAdmin
        ? results[3] as ({DebugDoctorView? data, String? error})
        : (data: null, error: null);
    final queuesRes = isAdmin
        ? results[4] as ({DebugQueuesView? data, String? error})
        : (data: null, error: null);
    final journalRes = isAdmin
        ? results[5] as ({DebugJournalView? data, String? error})
        : (data: null, error: null);
    final listLoadError = memRes.error ?? decisionsRes.error;
    emit(
      state.copyWith(
        decisionLog: decisionsRes.data,
        memories: memRes.data?.memories,
        standardKeys: memRes.data?.standardKeys,
        usage: usageRes.data,
        loadError: listLoadError,
        clearLoadError: listLoadError == null,
        debugDoctor: doctorRes.data,
        clearDebugDoctor: !isAdmin || doctorRes.data == null,
        debugDoctorError: doctorRes.error,
        clearDebugDoctorError: !isAdmin || doctorRes.error == null,
        debugQueues: queuesRes.data,
        clearDebugQueues: !isAdmin || queuesRes.data == null,
        debugQueuesError: queuesRes.error,
        clearDebugQueuesError: !isAdmin || queuesRes.error == null,
        debugJournal: journalRes.data,
        clearDebugJournal: !isAdmin || journalRes.data == null,
        debugJournalError: journalRes.error,
        clearDebugJournalError: !isAdmin || journalRes.error == null,
        isLoading: false,
        hasLoaded: true,
        isDebugDoctorLoading: false,
        isDebugQueuesLoading: false,
        isDebugJournalLoading: false,
      ),
    );
    final firstError = listLoadError ?? usageRes.error;
    if (firstError != null) {
      _connection.reportError(firstError);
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
        final decisions = await active.decisionLog();
        final memRes = await _fetchMemoriesSafe(active);
        if (!isClosed) {
          emit(
            state.copyWith(
              decisionLog: decisions,
              memories: memRes.memories,
              standardKeys: memRes.standardKeys,
              clearLoadError: true,
            ),
          );
        }
      } while (_remoteReloadQueued && !isClosed);
    } catch (_) {
      // Background refresh failures shouldn't hijack an active error banner.
    } finally {
      _remoteReloadActive = false;
    }
  }

  void _onReset(_InsightsReset event, Emitter<InsightsState> emit) {
    emit(const InsightsState());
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
      await active.saveMemory(
        id: event.id,
        horizon: event.horizon,
        scopeKind: event.scopeKind,
        scopeId: event.scopeId,
        trust: event.trust,
        key: event.key,
        abstractText: event.abstractText,
        content: event.content,
      );
      final memRes = await _fetchMemoriesSafe(active);
      emit(
        state.copyWith(
          memories: memRes.memories,
          standardKeys: memRes.standardKeys,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'memory.save',
          lastSaveTargetId: targetId,
          clearMemorySaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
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
      final memRes = await _fetchMemoriesSafe(active);
      emit(
        state.copyWith(
          memories: memRes.memories,
          standardKeys: memRes.standardKeys,
        ),
      );
      _connection.clearError();
    } catch (e) {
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
      final memRes = await _fetchMemoriesSafe(active);
      emit(
        state.copyWith(
          memories: memRes.memories,
          standardKeys: memRes.standardKeys,
          isSaving: false,
          saveSuccessNonce: state.saveSuccessNonce + 1,
          lastSaveAction: 'memory.promote',
          lastSaveTargetId: targetId,
          clearMemorySaveError: true,
        ),
      );
      _connection.clearError();
    } catch (e) {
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
    if (active == null) return;
    try {
      await active.dismissMemoryPromotion(event.id);
      final memRes = await _fetchMemoriesSafe(active);
      emit(
        state.copyWith(
          memories: memRes.memories,
          standardKeys: memRes.standardKeys,
        ),
      );
    } catch (e) {
      _connection.reportError(formatHubError(e, fallbackPrefix: '忽略提炼建议失败'));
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
    if (active == null) return;
    try {
      await active.retryHealthItem(kind: event.kind, id: event.id);
      _connection.requestHealthRefresh();
    } catch (e) {
      _connection.reportError(formatHubError(e, fallbackPrefix: '重试异常项失败'));
    }
  }

  Future<void> _onHealthItemDismissed(
    InsightsHealthItemDismissed event,
    Emitter<InsightsState> emit,
  ) async {
    final targetId = '${event.kind}:${event.id}';
    final active = _client;
    if (active == null) {
      emit(
        state.copyWith(
          saveError: '尚未连接到 Hub，无法忽略异常项',
          saveErrorNonce: state.saveErrorNonce + 1,
          lastSaveAction: 'health.dismiss',
          lastSaveTargetId: targetId,
        ),
      );
      return;
    }
    try {
      await active.dismissHealthItem(kind: event.kind, id: event.id);
      if (isClosed || _client != active) return;
      _connection.requestHealthRefresh();
    } catch (e) {
      if (isClosed || _client != active) return;
      final msg = formatHubError(e, fallbackPrefix: '忽略异常项失败');
      emit(
        state.copyWith(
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
    await _sync.dispose();
    return super.close();
  }
}
