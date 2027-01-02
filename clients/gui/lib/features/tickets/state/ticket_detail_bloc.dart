import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;

import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../core/models/hub_models.dart';
import '../../../core/state/async_data_slice.dart';
import '../../../data/repositories/ticket_repository.dart';
import '../../../data/sync/connection_session_port.dart';
import '../../../data/sync/hub_sync_coordinator.dart';
import 'ticket_board_cubit.dart';
import 'ticket_merge.dart';

/// Accumulated on-demand raw stream tail state for one worker Assignment.
class RunStreamState extends Equatable {
  static const int maxEvents = 1500;
  static const int maxStderrBytes = 65536;

  final String assignmentId;
  final List<RunStreamLine> events;
  final String stderr;
  final int nextOffset;
  final int nextStderrOffset;
  final bool running;
  final bool restricted;
  final String? restrictionReason;
  final bool hasMore;
  final bool loading;
  final String? error;

  const RunStreamState({
    required this.assignmentId,
    this.events = const [],
    this.stderr = '',
    this.nextOffset = 0,
    this.nextStderrOffset = 0,
    this.running = false,
    this.restricted = false,
    this.restrictionReason,
    this.hasMore = false,
    this.loading = false,
    this.error,
  });

  RunStreamState copyWith({
    List<RunStreamLine>? events,
    String? stderr,
    int? nextOffset,
    int? nextStderrOffset,
    bool? running,
    bool? restricted,
    String? restrictionReason,
    bool clearRestrictionReason = false,
    bool? hasMore,
    bool? loading,
    String? error,
    bool clearError = false,
  }) {
    return RunStreamState(
      assignmentId: assignmentId,
      events: events ?? this.events,
      stderr: stderr ?? this.stderr,
      nextOffset: nextOffset ?? this.nextOffset,
      nextStderrOffset: nextStderrOffset ?? this.nextStderrOffset,
      running: running ?? this.running,
      restricted: restricted ?? this.restricted,
      restrictionReason: clearRestrictionReason
          ? null
          : (restrictionReason ?? this.restrictionReason),
      hasMore: hasMore ?? this.hasMore,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
    );
  }

  @override
  List<Object?> get props => [
    assignmentId,
    events,
    stderr,
    nextOffset,
    nextStderrOffset,
    running,
    restricted,
    restrictionReason,
    hasMore,
    loading,
    error,
  ];
}

/// Lifecycle mutation kind recorded on [TicketDetailState.lastActionOutcome].
enum TicketActionKind { close, archive, unarchive, rewind, branch }

/// Confirmed outcome of a ticket lifecycle mutation (`close` / `archive` /
/// `unarchive`), surfaced to shell-level toast listeners via
/// [TicketDetailState.actionOutcomeNonce].
class TicketActionOutcome extends Equatable {
  final TicketActionKind kind;
  final String ticketId;
  final bool succeeded;
  final String? errorMessage;

  const TicketActionOutcome.success({
    required this.kind,
    required this.ticketId,
  }) : succeeded = true,
       errorMessage = null;

  const TicketActionOutcome.failure({
    required this.kind,
    required this.ticketId,
    required String this.errorMessage,
  }) : succeeded = false;

  @override
  List<Object?> get props => [kind, ticketId, succeeded, errorMessage];
}

/// The ticket open in the Right Panel, or none.
class TicketDetailState extends Equatable {
  final String? openTicketId;

  /// The open ticket's summary from the board; null while it is not listed.
  final TicketSummary? ticket;
  final List<TicketMessage> messages;
  final List<TicketInput> inputs;
  final List<TicketActivity> activity;
  final Map<String, dynamic>? assignee;
  final List<TraceEntryView> trace;
  final Map<String, TraceEntryView> runDetails;
  final Set<String> loadingRunIds;
  final Map<String, RunStreamState> runStreams;
  final AsyncDataSlice<SessionContextView?> contextSnapshotSlice;
  final String contextTarget;
  final bool compactingContext;
  final List<DeliverableView> deliverables;
  final List<DeliverableView> globalDeliverables;
  final bool globalDeliverablesLoaded;
  final bool globalDeliverablesStale;
  final bool globalDeliverablesHasMore;
  final bool loadingGlobalDeliverables;
  final String? globalDeliverablesError;
  final String? deliverableSearchQuery;
  final String? deliverableSearchProject;
  final List<DeliverableView> deliverableSearchResults;
  final bool searchingDeliverables;
  final String? deliverableSearchError;
  final Map<int, String> deliverableBodies;
  final Map<int, int> deliverableBodyAt;
  final Set<int> loadingDeliverableBodyIds;
  final Map<int, String> deliverableBodyErrors;
  final WhyExplanation? why;
  final bool isLoading;
  final bool stopping;
  final bool retrying;
  final bool redirecting;
  final Set<String> mutatingQueuedInputIds;
  final List<TicketCheckpointView> checkpoints;
  final bool checkpointsIsGitWorkspace;
  final bool checkpointsHasUncommittedChanges;
  final bool loadingCheckpoints;
  final bool rewinding;
  final bool branching;
  final String? checkpointsError;
  final Map<String, TicketCheckpointDiff> checkpointDiffs;
  final Set<String> loadingCheckpointDiffIds;
  final Map<String, String> checkpointDiffErrors;
  final List<TicketTodoItem> todos;
  final bool todosLoaded;
  final bool todosMutating;
  final String? todosError;
  final Set<String> submittedFeedbackLabels;
  final String? lastFeedbackLabel;

  /// Monotonically increasing counter incremented whenever a ticket lifecycle
  /// mutation (`close` / `archive` / `unarchive`) finishes (success or error).
  final int actionOutcomeNonce;

  /// Typed result corresponding to [actionOutcomeNonce].
  final TicketActionOutcome? lastActionOutcome;

  const TicketDetailState({
    this.openTicketId,
    this.ticket,
    this.messages = const [],
    this.inputs = const [],
    this.activity = const [],
    this.assignee,
    this.trace = const [],
    this.runDetails = const {},
    this.loadingRunIds = const {},
    this.runStreams = const {},
    this.contextSnapshotSlice = const AsyncDataSlice<SessionContextView?>(
      data: null,
    ),
    this.contextTarget = 'ticket',
    this.compactingContext = false,
    this.deliverables = const [],
    this.globalDeliverables = const [],
    this.globalDeliverablesLoaded = false,
    this.globalDeliverablesStale = false,
    this.globalDeliverablesHasMore = false,
    this.loadingGlobalDeliverables = false,
    this.globalDeliverablesError,
    this.deliverableSearchQuery,
    this.deliverableSearchProject,
    this.deliverableSearchResults = const [],
    this.searchingDeliverables = false,
    this.deliverableSearchError,
    this.deliverableBodies = const {},
    this.deliverableBodyAt = const {},
    this.loadingDeliverableBodyIds = const {},
    this.deliverableBodyErrors = const {},
    this.why,
    this.isLoading = false,
    this.stopping = false,
    this.retrying = false,
    this.redirecting = false,
    this.mutatingQueuedInputIds = const {},
    this.checkpoints = const [],
    this.checkpointsIsGitWorkspace = true,
    this.checkpointsHasUncommittedChanges = false,
    this.loadingCheckpoints = false,
    this.rewinding = false,
    this.branching = false,
    this.checkpointsError,
    this.checkpointDiffs = const {},
    this.loadingCheckpointDiffIds = const {},
    this.checkpointDiffErrors = const {},
    this.todos = const [],
    this.todosLoaded = false,
    this.todosMutating = false,
    this.todosError,
    this.submittedFeedbackLabels = const {},
    this.lastFeedbackLabel,
    this.actionOutcomeNonce = 0,
    this.lastActionOutcome,
  });

  /// Read-only accessors backed by [contextSnapshotSlice].
  SessionContextView? get contextSnapshot => contextSnapshotSlice.data;
  bool get loadingContext => contextSnapshotSlice.isLoading;
  String? get contextError => contextSnapshotSlice.error;

  /// Returns true when [deliverableBodies] has a cached body for [reportId]
  /// that is at least as fresh as [expectedAt] (when supplied).
  bool hasCachedDeliverableBody(int reportId, {int? expectedAt}) {
    if (!deliverableBodies.containsKey(reportId)) return false;
    if (expectedAt == null) return true;
    final cachedAt = deliverableBodyAt[reportId];
    return cachedAt != null && cachedAt >= expectedAt;
  }

  /// Run (`assignment.ended` or `assignment.started`) entries from the trace.
  List<TraceEntryView> get runEntries => trace
      .where(
        (e) =>
            e.kind == 'assignment.ended' ||
            e.kind == 'assignment.started' ||
            (e.kind == 'role.reported' && e.data['direct'] == true),
      )
      .toList();

  int get openTodoCount => todos.where((item) => !item.isCompleted).length;
  int get completedTodoCount => todos.where((item) => item.isCompleted).length;

  TicketDetailState copyWith({
    TicketSummary? ticket,
    bool clearTicket = false,
    List<TicketMessage>? messages,
    List<TicketInput>? inputs,
    List<TicketActivity>? activity,
    Map<String, dynamic>? assignee,
    bool clearAssignee = false,
    List<TraceEntryView>? trace,
    Map<String, TraceEntryView>? runDetails,
    Set<String>? loadingRunIds,
    Map<String, RunStreamState>? runStreams,
    AsyncDataSlice<SessionContextView?>? contextSnapshotSlice,
    String? contextTarget,
    bool? compactingContext,
    List<DeliverableView>? deliverables,
    List<DeliverableView>? globalDeliverables,
    bool? globalDeliverablesLoaded,
    bool? globalDeliverablesStale,
    bool? globalDeliverablesHasMore,
    bool? loadingGlobalDeliverables,
    String? globalDeliverablesError,
    bool clearGlobalDeliverablesError = false,
    String? deliverableSearchQuery,
    bool clearDeliverableSearchQuery = false,
    String? deliverableSearchProject,
    bool clearDeliverableSearchProject = false,
    List<DeliverableView>? deliverableSearchResults,
    bool? searchingDeliverables,
    String? deliverableSearchError,
    bool clearDeliverableSearchError = false,
    Map<int, String>? deliverableBodies,
    Map<int, int>? deliverableBodyAt,
    Set<int>? loadingDeliverableBodyIds,
    Map<int, String>? deliverableBodyErrors,
    WhyExplanation? why,
    bool clearWhy = false,
    bool? isLoading,
    bool? stopping,
    bool? retrying,
    bool? redirecting,
    Set<String>? mutatingQueuedInputIds,
    List<TicketCheckpointView>? checkpoints,
    bool? checkpointsIsGitWorkspace,
    bool? checkpointsHasUncommittedChanges,
    bool? loadingCheckpoints,
    bool? rewinding,
    bool? branching,
    String? checkpointsError,
    bool clearCheckpointsError = false,
    Map<String, TicketCheckpointDiff>? checkpointDiffs,
    Set<String>? loadingCheckpointDiffIds,
    Map<String, String>? checkpointDiffErrors,
    List<TicketTodoItem>? todos,
    bool? todosLoaded,
    bool? todosMutating,
    String? todosError,
    bool clearTodosError = false,
    Set<String>? submittedFeedbackLabels,
    String? lastFeedbackLabel,
    bool clearLastFeedback = false,
    int? actionOutcomeNonce,
    TicketActionOutcome? lastActionOutcome,
    bool clearLastActionOutcome = false,
  }) {
    return TicketDetailState(
      openTicketId: openTicketId,
      ticket: clearTicket ? null : (ticket ?? this.ticket),
      messages: messages ?? this.messages,
      inputs: inputs ?? this.inputs,
      activity: activity ?? this.activity,
      assignee: clearAssignee ? null : (assignee ?? this.assignee),
      trace: trace ?? this.trace,
      runDetails: runDetails ?? this.runDetails,
      loadingRunIds: loadingRunIds ?? this.loadingRunIds,
      runStreams: runStreams ?? this.runStreams,
      contextSnapshotSlice: contextSnapshotSlice ?? this.contextSnapshotSlice,
      contextTarget: contextTarget ?? this.contextTarget,
      compactingContext: compactingContext ?? this.compactingContext,
      deliverables: deliverables ?? this.deliverables,
      globalDeliverables: globalDeliverables ?? this.globalDeliverables,
      globalDeliverablesLoaded:
          globalDeliverablesLoaded ?? this.globalDeliverablesLoaded,
      globalDeliverablesStale:
          globalDeliverablesStale ?? this.globalDeliverablesStale,
      globalDeliverablesHasMore:
          globalDeliverablesHasMore ?? this.globalDeliverablesHasMore,
      loadingGlobalDeliverables:
          loadingGlobalDeliverables ?? this.loadingGlobalDeliverables,
      globalDeliverablesError: clearGlobalDeliverablesError
          ? null
          : (globalDeliverablesError ?? this.globalDeliverablesError),
      deliverableSearchQuery: clearDeliverableSearchQuery
          ? null
          : (deliverableSearchQuery ?? this.deliverableSearchQuery),
      deliverableSearchProject: clearDeliverableSearchProject
          ? null
          : (deliverableSearchProject ?? this.deliverableSearchProject),
      deliverableSearchResults:
          deliverableSearchResults ?? this.deliverableSearchResults,
      searchingDeliverables:
          searchingDeliverables ?? this.searchingDeliverables,
      deliverableSearchError: clearDeliverableSearchError
          ? null
          : (deliverableSearchError ?? this.deliverableSearchError),
      deliverableBodies: deliverableBodies ?? this.deliverableBodies,
      deliverableBodyAt: deliverableBodyAt ?? this.deliverableBodyAt,
      loadingDeliverableBodyIds:
          loadingDeliverableBodyIds ?? this.loadingDeliverableBodyIds,
      deliverableBodyErrors:
          deliverableBodyErrors ?? this.deliverableBodyErrors,
      why: clearWhy ? null : (why ?? this.why),
      isLoading: isLoading ?? this.isLoading,
      stopping: stopping ?? this.stopping,
      retrying: retrying ?? this.retrying,
      redirecting: redirecting ?? this.redirecting,
      mutatingQueuedInputIds:
          mutatingQueuedInputIds ?? this.mutatingQueuedInputIds,
      checkpoints: checkpoints ?? this.checkpoints,
      checkpointsIsGitWorkspace:
          checkpointsIsGitWorkspace ?? this.checkpointsIsGitWorkspace,
      checkpointsHasUncommittedChanges:
          checkpointsHasUncommittedChanges ??
          this.checkpointsHasUncommittedChanges,
      loadingCheckpoints: loadingCheckpoints ?? this.loadingCheckpoints,
      rewinding: rewinding ?? this.rewinding,
      branching: branching ?? this.branching,
      checkpointsError: clearCheckpointsError
          ? null
          : (checkpointsError ?? this.checkpointsError),
      checkpointDiffs: checkpointDiffs ?? this.checkpointDiffs,
      loadingCheckpointDiffIds:
          loadingCheckpointDiffIds ?? this.loadingCheckpointDiffIds,
      checkpointDiffErrors: checkpointDiffErrors ?? this.checkpointDiffErrors,
      todos: todos ?? this.todos,
      todosLoaded: todosLoaded ?? this.todosLoaded,
      todosMutating: todosMutating ?? this.todosMutating,
      todosError: clearTodosError ? null : (todosError ?? this.todosError),
      submittedFeedbackLabels:
          submittedFeedbackLabels ?? this.submittedFeedbackLabels,
      lastFeedbackLabel: clearLastFeedback
          ? null
          : (lastFeedbackLabel ?? this.lastFeedbackLabel),
      actionOutcomeNonce: actionOutcomeNonce ?? this.actionOutcomeNonce,
      lastActionOutcome: clearLastActionOutcome
          ? null
          : (lastActionOutcome ?? this.lastActionOutcome),
    );
  }

  @override
  List<Object?> get props => [
    openTicketId,
    ticket,
    messages,
    inputs,
    activity,
    assignee,
    trace,
    runDetails,
    loadingRunIds,
    runStreams,
    contextSnapshotSlice,
    contextTarget,
    compactingContext,
    deliverables,
    globalDeliverables,
    globalDeliverablesLoaded,
    globalDeliverablesStale,
    globalDeliverablesHasMore,
    loadingGlobalDeliverables,
    globalDeliverablesError,
    deliverableSearchQuery,
    deliverableSearchProject,
    deliverableSearchResults,
    searchingDeliverables,
    deliverableSearchError,
    deliverableBodies,
    deliverableBodyAt,
    loadingDeliverableBodyIds,
    deliverableBodyErrors,
    why,
    isLoading,
    stopping,
    retrying,
    redirecting,
    mutatingQueuedInputIds,
    checkpoints,
    checkpointsIsGitWorkspace,
    checkpointsHasUncommittedChanges,
    loadingCheckpoints,
    rewinding,
    branching,
    checkpointsError,
    checkpointDiffs,
    loadingCheckpointDiffIds,
    checkpointDiffErrors,
    todos,
    todosLoaded,
    todosMutating,
    todosError,
    submittedFeedbackLabels,
    lastFeedbackLabel,
    actionOutcomeNonce,
    lastActionOutcome,
  ];
}

sealed class TicketDetailEvent extends Equatable {
  const TicketDetailEvent();

  @override
  List<Object?> get props => [];
}

/// Opens [ticketId] in the Right Panel side drawer without leaving the current section.
final class TicketPanelOpened extends TicketDetailEvent {
  final String ticketId;

  const TicketPanelOpened(this.ticketId);

  @override
  List<Object?> get props => [ticketId];
}

/// Closes the ticket open in the Right Panel and returns to Workspace Overview.
final class TicketPanelClosed extends TicketDetailEvent {
  const TicketPanelClosed();
}

/// Reports whether the ticket inspector's Execution tab (`InspectorTab.execution`)
/// is currently visible so trace fetches are gated when hidden.
final class TicketExecutionVisibilityChanged extends TicketDetailEvent {
  final bool visible;

  const TicketExecutionVisibilityChanged(this.visible);

  @override
  List<Object?> get props => [visible];
}

/// Reports whether the Execution view's Diagnostics mode
/// (`_ExecutionViewMode.diagnostics`) is currently visible so run archive
/// analysis fetches are gated when hidden.
final class TicketDiagnosticsVisibilityChanged extends TicketDetailEvent {
  final bool visible;

  const TicketDiagnosticsVisibilityChanged(this.visible);

  @override
  List<Object?> get props => [visible];
}

/// Loads bounded deliverable summaries across tickets for the Deliverables Library / Quick Search.
final class GlobalDeliverablesRequested extends TicketDetailEvent {
  final int? limit;

  const GlobalDeliverablesRequested({this.limit});

  @override
  List<Object?> get props => [limit];
}

final class _GlobalDeliverablesInvalidated extends TicketDetailEvent {
  final String kind;

  const _GlobalDeliverablesInvalidated(this.kind);

  @override
  List<Object?> get props => [kind];
}

/// Schedules a debounced Hub full-text search for deliverables matching
/// positive free-text [query] tokens (and optional [project] scope).
final class DeliverableSearchChanged extends TicketDetailEvent {
  final String query;
  final String? project;
  final bool immediate;
  final bool force;

  const DeliverableSearchChanged({
    required this.query,
    this.project,
    this.immediate = false,
    this.force = false,
  });

  @override
  List<Object?> get props => [query, project, immediate, force];
}

/// Immediately clears any pending or active remote deliverable search state
/// without issuing a Hub request.
final class DeliverableSearchCleared extends TicketDetailEvent {
  const DeliverableSearchCleared();
}

final class _DeliverableSearchExecuted extends TicketDetailEvent {
  final String query;
  final String? project;
  final int seq;

  const _DeliverableSearchExecuted({
    required this.query,
    required this.project,
    required this.seq,
  });

  @override
  List<Object?> get props => [query, project, seq];
}

/// Lazily fetches the full Markdown body for a single deliverable summary.
final class DeliverableBodyRequested extends TicketDetailEvent {
  final int reportId;
  final int? expectedAt;
  final int? planId;

  const DeliverableBodyRequested(this.reportId, {this.expectedAt, this.planId});

  @override
  List<Object?> get props => [reportId, expectedAt, planId];
}

final class TicketStopRequested extends TicketDetailEvent {
  final String ticketId;
  final String? reason;

  const TicketStopRequested({required this.ticketId, this.reason});

  @override
  List<Object?> get props => [ticketId, reason];
}

final class TicketQueuedInputUpdateRequested extends TicketDetailEvent {
  final String ticketId;
  final String inputId;
  final String text;

  const TicketQueuedInputUpdateRequested({
    required this.ticketId,
    required this.inputId,
    required this.text,
  });

  @override
  List<Object?> get props => [ticketId, inputId, text];
}

final class TicketQueuedInputCancelRequested extends TicketDetailEvent {
  final String ticketId;
  final String inputId;

  const TicketQueuedInputCancelRequested({
    required this.ticketId,
    required this.inputId,
  });

  @override
  List<Object?> get props => [ticketId, inputId];
}

final class TicketInterruptAndRedirectRequested extends TicketDetailEvent {
  final String ticketId;
  final String? reason;

  const TicketInterruptAndRedirectRequested({
    required this.ticketId,
    this.reason,
  });

  @override
  List<Object?> get props => [ticketId, reason];
}

final class TicketInputsRefreshRequested extends TicketDetailEvent {
  final String ticketId;

  const TicketInputsRefreshRequested(this.ticketId);

  @override
  List<Object?> get props => [ticketId];
}

final class TicketRetryRequested extends TicketDetailEvent {
  final String ticketId;
  final bool fresh;
  final String? profile;

  const TicketRetryRequested({
    required this.ticketId,
    this.fresh = false,
    this.profile,
  });

  @override
  List<Object?> get props => [ticketId, fresh, profile];
}

final class TicketRunDetailRequested extends TicketDetailEvent {
  final String assignmentId;

  const TicketRunDetailRequested(this.assignmentId);

  @override
  List<Object?> get props => [assignmentId];
}

/// Incrementally pulls raw `stream.jsonl` and `stderr.log` entries for [assignmentId].
///
/// Gated by Execution/Diagnostics visibility (`_executionVisible || _diagnosticsVisible`)
/// to stay consistent with trace polling and prevent background stream fetches
/// when the Execution inspector is hidden.
final class TicketRunStreamRequested extends TicketDetailEvent {
  final String assignmentId;
  final bool reset;

  const TicketRunStreamRequested(this.assignmentId, {this.reset = false});

  @override
  List<Object?> get props => [assignmentId, reset];
}

final class TicketContextRequested extends TicketDetailEvent {
  /// `'ticket'` (inspects current open ticket) or `'main'` (inspects Router).
  final String target;

  const TicketContextRequested({this.target = 'ticket'});

  @override
  List<Object?> get props => [target];
}

final class TicketMainContextCompactRequested extends TicketDetailEvent {
  final String? instructions;

  const TicketMainContextCompactRequested({this.instructions});

  @override
  List<Object?> get props => [instructions];
}

final class TicketCloseRequested extends TicketDetailEvent {
  final String ticketId;
  final String? reason;

  const TicketCloseRequested({required this.ticketId, this.reason});

  @override
  List<Object?> get props => [ticketId, reason];
}

final class TicketArchiveRequested extends TicketDetailEvent {
  final String ticketId;
  final String? reason;

  const TicketArchiveRequested({required this.ticketId, this.reason});

  @override
  List<Object?> get props => [ticketId, reason];
}

final class TicketUnarchiveRequested extends TicketDetailEvent {
  final String ticketId;

  const TicketUnarchiveRequested({required this.ticketId});

  @override
  List<Object?> get props => [ticketId];
}

final class TicketCheckpointsRequested extends TicketDetailEvent {
  final String ticketId;

  const TicketCheckpointsRequested({required this.ticketId});

  @override
  List<Object?> get props => [ticketId];
}

final class TicketCheckpointDiffRequested extends TicketDetailEvent {
  final String ticketId;
  final String checkpointId;
  final bool forceRefresh;

  const TicketCheckpointDiffRequested({
    required this.ticketId,
    required this.checkpointId,
    this.forceRefresh = false,
  });

  @override
  List<Object?> get props => [ticketId, checkpointId, forceRefresh];
}

final class TicketRewindRequested extends TicketDetailEvent {
  final String ticketId;
  final String? checkpointId;
  final Completer<TicketRewindResult>? completer;

  const TicketRewindRequested({
    required this.ticketId,
    this.checkpointId,
    this.completer,
  });

  @override
  List<Object?> get props => [ticketId, checkpointId];
}

final class TicketBranchRequested extends TicketDetailEvent {
  final String ticketId;
  final String? checkpointId;
  final String? name;
  final String? prompt;
  final Completer<TicketBranchResult>? completer;

  const TicketBranchRequested({
    required this.ticketId,
    this.checkpointId,
    this.name,
    this.prompt,
    this.completer,
  });

  @override
  List<Object?> get props => [ticketId, checkpointId, name, prompt];
}

final class TicketTodosRefreshRequested extends TicketDetailEvent {
  final String ticketId;

  const TicketTodosRefreshRequested(this.ticketId);

  @override
  List<Object?> get props => [ticketId];
}

final class TicketTodoCreateRequested extends TicketDetailEvent {
  final String ticketId;
  final String content;
  final String? status;

  const TicketTodoCreateRequested({
    required this.ticketId,
    required this.content,
    this.status,
  });

  @override
  List<Object?> get props => [ticketId, content, status];
}

final class TicketTodoUpdateRequested extends TicketDetailEvent {
  final String ticketId;
  final String id;
  final String? content;
  final String? status;

  const TicketTodoUpdateRequested({
    required this.ticketId,
    required this.id,
    this.content,
    this.status,
  });

  @override
  List<Object?> get props => [ticketId, id, content, status];
}

final class TicketTodoToggleRequested extends TicketDetailEvent {
  final String ticketId;
  final String id;

  const TicketTodoToggleRequested({required this.ticketId, required this.id});

  @override
  List<Object?> get props => [ticketId, id];
}

final class TicketTodoDeleteRequested extends TicketDetailEvent {
  final String ticketId;
  final String id;

  const TicketTodoDeleteRequested({required this.ticketId, required this.id});

  @override
  List<Object?> get props => [ticketId, id];
}

final class TicketFeedbackSubmitted extends TicketDetailEvent {
  final String ref;
  final String label;
  final String? note;

  const TicketFeedbackSubmitted({
    required this.ref,
    required this.label,
    this.note,
  });

  @override
  List<Object?> get props => [ref, label, note];
}

/// Reloads [ticketId]'s messages, activity, trace and why (into the view when
/// it is open; its activity into the board either way). Sent by
/// `MainSessionBloc` after a reply. [assigneeHint] comes from the reply's own
/// `updates` snapshot.
final class TicketRefreshRequested extends TicketDetailEvent {
  final String ticketId;
  final Map<String, dynamic>? assigneeHint;

  const TicketRefreshRequested(this.ticketId, {this.assigneeHint});

  @override
  List<Object?> get props => [ticketId, assigneeHint];
}

/// Fired by the poll timer while a ticket is open: pulls new run activity
/// (interim text, tool calls) and replies without a full reload.
final class TicketDetailPolled extends TicketDetailEvent {
  final Completer<void>? _done;

  const TicketDetailPolled([this._done]);
}

final class _TicketDetailSynced extends TicketDetailEvent {
  const _TicketDetailSynced();
}

final class _TicketDetailReset extends TicketDetailEvent {
  const _TicketDetailReset();
}

final class _TicketSummaryChanged extends TicketDetailEvent {
  final String ticketId;
  final TicketSummary? ticket;

  const _TicketSummaryChanged(this.ticketId, this.ticket);

  @override
  List<Object?> get props => [ticketId, ticket];
}

final class _TicketActivitySynced extends TicketDetailEvent {
  final String ticketId;
  final List<TicketActivity> incoming;

  const _TicketActivitySynced(this.ticketId, this.incoming);

  @override
  List<Object?> get props => [ticketId, incoming];
}

final class _TicketRunArchiveLoaded extends TicketDetailEvent {
  final String ticketId;
  final String assignmentId;
  final TraceEntryView detail;
  final int epoch;
  final int seq;

  const _TicketRunArchiveLoaded({
    required this.ticketId,
    required this.assignmentId,
    required this.detail,
    required this.epoch,
    required this.seq,
  });

  @override
  List<Object?> get props => [ticketId, assignmentId, detail, epoch, seq];
}

/// Opens, polls and acts on one ticket (close, feedback).
///
/// Follows [ConnectionBloc] (reloads the open ticket on every sync, clears on
/// session end) and mirrors the open ticket's summary from
/// [TicketBoardCubit]. Failures go to the connection's error banner.
class TicketDetailBloc extends Bloc<TicketDetailEvent, TicketDetailState> {
  final ConnectionSessionPort _connection;
  final TicketBoardCubit _board;

  /// Fast fallback interval between incremental pulls for the open ticket when
  /// the WebSocket is disconnected; null disables polling (tests, since a
  /// periodic timer never lets `pumpAndSettle` return).
  final Duration? pollInterval;

  /// Relaxed catch-up interval used when the WebSocket is connected.
  final Duration? connectedPollInterval;

  /// Debounce window before forwarding free-text deliverable queries to Hub.
  final Duration deliverableSearchDebounceDuration;
  static const int globalDeliverablesLimit = 200;
  static const int deliverableSearchLimit = 200;
  static const int _maxCachedTickets = 30;
  static const int _maxCachedDeliverableBodies = 30;
  static const Set<String> _deliverableChangeKinds = {
    'report.received',
    'role.reported',
    'plan.artifact_published',
    'plan.artifact_removed',
    'plan.deleted',
    'plan.archived',
    'plan.unarchived',
    'plan',
    'ticket',
    'ticket.pr_bound',
    'ticket.titled',
    'ticket.rewound',
    'hub.changed',
  };
  final LinkedHashMap<String, _TicketDetailSnapshot> _snapshotCache =
      LinkedHashMap<String, _TicketDetailSnapshot>();
  final LinkedHashMap<int, String> _deliverableBodyCache =
      LinkedHashMap<int, String>();
  final Map<int, int> _deliverableBodyAt = <int, int>{};
  int _runArchiveEpoch = 0;
  int _nextRunArchiveSeq = 0;
  final Map<String, int> _runArchiveSeq = <String, int>{};
  final Map<String, int> _inFlightRunArchiveCursor = <String, int>{};
  final Map<
    String,
    ({TicketRepository client, Future<List<TraceEntryView>> future})
  >
  _inFlightTraceFetches =
      <
        String,
        ({TicketRepository client, Future<List<TraceEntryView>> future})
      >{};
  int _deliverableBodyEpoch = 0;
  int _nextDeliverableBodySeq = 0;
  final Map<int, int> _deliverableBodySeq = <int, int>{};
  final Map<int, int?> _deliverableBodyInFlightAt = <int, int?>{};
  int _checkpointDiffEpoch = 0;
  int _globalDeliverablesLimit = globalDeliverablesLimit;
  int _globalDeliverablesFetchSeq = 0;
  bool _globalDeliverablesDirtyDuringFetch = false;
  Timer? _deliverableSearchDebounce;
  int _deliverableSearchSeq = 0;
  final Map<String, int> _inputsCursors = <String, int>{};
  final Map<String, int> _traceCursors = <String, int>{};
  final Set<String> _traceLoadedTickets = <String>{};
  final Set<String> _traceStaleTickets = <String>{};
  bool _executionVisible = false;
  bool _diagnosticsVisible = false;
  late final HubSyncCoordinator _sync;
  late final StreamSubscription<TicketBoardState> _boardSub;

  bool get _shouldFetchTrace => _executionVisible || _diagnosticsVisible;

  bool _needsTraceFetch(String ticketId) =>
      !_traceLoadedTickets.contains(ticketId) ||
      _traceStaleTickets.contains(ticketId);

  int? _incrementalTraceSinceSeq(
    String ticketId,
    List<TraceEntryView> current,
  ) {
    if (!_traceLoadedTickets.contains(ticketId)) return null;
    final stateCursor = traceCursorFor(current);
    final storedCursor = _traceCursors[ticketId] ?? 0;
    final cursor = stateCursor > storedCursor ? stateCursor : storedCursor;
    return cursor > 0 ? cursor : null;
  }

  void _invalidateRunArchiveFetches() {
    _runArchiveEpoch++;
    _runArchiveSeq.clear();
    _inFlightRunArchiveCursor.clear();
  }

  final Map<String, int> _todosRefreshSeq = {};
  final Map<String, int> _todosMutationSeq = {};

  int _nextTodosRefreshSeq(String ticketId) {
    final next = (_todosRefreshSeq[ticketId] ?? 0) + 1;
    _todosRefreshSeq[ticketId] = next;
    return next;
  }

  int _nextTodosMutationSeq(String ticketId) {
    final next = (_todosMutationSeq[ticketId] ?? 0) + 1;
    _todosMutationSeq[ticketId] = next;
    return next;
  }

  void _invalidateCheckpointDiffs() {
    _checkpointDiffEpoch++;
  }

  void _cacheDeliverableBody(int reportId, String body, {int? at}) {
    _deliverableBodyCache.remove(reportId);
    _deliverableBodyCache[reportId] = body;
    if (at != null) {
      _deliverableBodyAt[reportId] = at;
    } else {
      _deliverableBodyAt.remove(reportId);
    }
    while (_deliverableBodyCache.length > _maxCachedDeliverableBodies) {
      final evicted = _deliverableBodyCache.keys.first;
      _deliverableBodyCache.remove(evicted);
      _deliverableBodyAt.remove(evicted);
    }
  }

  Map<int, String> _snapshotDeliverableBodies() =>
      Map<int, String>.unmodifiable(_deliverableBodyCache);

  Map<int, int> _snapshotDeliverableBodyAt() =>
      Map<int, int>.unmodifiable(_deliverableBodyAt);

  static bool _isCuratedDeliverableChangeKind(String kind) =>
      kind == 'plan' ||
      kind == 'hub.changed' ||
      kind.startsWith('plan.artifact') ||
      kind == 'plan.deleted' ||
      kind == 'plan.archived' ||
      kind == 'plan.unarchived';

  bool _evictCuratedDeliverableBodies() {
    var changed = false;
    final curatedCachedIds = _deliverableBodyCache.keys
        .where((id) => id < 0)
        .toList();
    for (final id in curatedCachedIds) {
      _deliverableBodyCache.remove(id);
      _deliverableBodyAt.remove(id);
      changed = true;
    }
    final curatedInFlightIds = _deliverableBodySeq.keys
        .where((id) => id < 0)
        .toList();
    for (final id in curatedInFlightIds) {
      _deliverableBodySeq.remove(id);
      _deliverableBodyInFlightAt.remove(id);
      changed = true;
    }
    return changed;
  }

  TicketDetailBloc({
    required ConnectionSessionPort connection,
    required TicketBoardCubit board,
    this.pollInterval,
    this.connectedPollInterval,
    this.deliverableSearchDebounceDuration = const Duration(milliseconds: 250),
  }) : _connection = connection,
       _board = board,
       super(const TicketDetailState()) {
    on<TicketPanelOpened>(_onPanelOpened);
    on<TicketPanelClosed>(_onPanelClosed);
    on<TicketExecutionVisibilityChanged>(_onExecutionVisibilityChanged);
    on<TicketDiagnosticsVisibilityChanged>(_onDiagnosticsVisibilityChanged);
    on<GlobalDeliverablesRequested>(_onGlobalDeliverablesRequested);
    on<_GlobalDeliverablesInvalidated>(_onGlobalDeliverablesInvalidated);
    on<DeliverableSearchChanged>(_onDeliverableSearchChanged);
    on<DeliverableSearchCleared>(_onDeliverableSearchCleared);
    on<_DeliverableSearchExecuted>(_onDeliverableSearchExecuted);
    on<DeliverableBodyRequested>(_onDeliverableBodyRequested);
    on<TicketStopRequested>(_onStopRequested);
    on<TicketQueuedInputUpdateRequested>(_onQueuedInputUpdateRequested);
    on<TicketQueuedInputCancelRequested>(_onQueuedInputCancelRequested);
    on<TicketInterruptAndRedirectRequested>(_onInterruptAndRedirectRequested);
    on<TicketInputsRefreshRequested>(_onInputsRefreshRequested);
    on<TicketRetryRequested>(_onRetryRequested);
    on<TicketRunDetailRequested>(_onRunDetailRequested);
    on<TicketRunStreamRequested>(_onRunStreamRequested);
    on<TicketContextRequested>(_onContextRequested);
    on<TicketMainContextCompactRequested>(_onMainContextCompactRequested);
    on<TicketCloseRequested>(_onCloseRequested);
    on<TicketArchiveRequested>(_onArchiveRequested);
    on<TicketUnarchiveRequested>(_onUnarchiveRequested);
    on<TicketCheckpointsRequested>(_onCheckpointsRequested);
    on<TicketCheckpointDiffRequested>(_onCheckpointDiffRequested);
    on<TicketRewindRequested>(_onRewindRequested);
    on<TicketBranchRequested>(_onBranchRequested);
    on<TicketTodosRefreshRequested>(_onTodosRefreshRequested);
    on<TicketTodoCreateRequested>(_onTodoCreateRequested);
    on<TicketTodoUpdateRequested>(_onTodoUpdateRequested);
    on<TicketTodoToggleRequested>(_onTodoToggleRequested);
    on<TicketTodoDeleteRequested>(_onTodoDeleteRequested);
    on<TicketFeedbackSubmitted>(_onFeedbackSubmitted);
    on<TicketRefreshRequested>(_onRefreshRequested);
    on<TicketDetailPolled>(_onPolled);
    on<_TicketDetailSynced>(_onSynced);
    on<_TicketDetailReset>(_onReset);
    on<_TicketSummaryChanged>((event, emit) {
      if (state.openTicketId != event.ticketId) return;
      emit(
        state.copyWith(ticket: event.ticket, clearTicket: event.ticket == null),
      );
    });
    on<_TicketActivitySynced>((event, emit) {
      if (state.openTicketId != event.ticketId) return;
      final merged = upsertActivityList(state.activity, event.incoming);
      if (identical(merged, state.activity)) return;
      final nextState = state.copyWith(activity: merged);
      _cacheSnapshot(
        event.ticketId,
        _TicketDetailSnapshot(
          messages: nextState.messages,
          inputs: nextState.inputs,
          activity: nextState.activity,
          assignee: nextState.assignee,
          trace: nextState.trace,
          deliverables: nextState.deliverables,
          why: nextState.why,
          checkpoints: nextState.checkpoints,
          checkpointsIsGitWorkspace: nextState.checkpointsIsGitWorkspace,
          checkpointsHasUncommittedChanges:
              nextState.checkpointsHasUncommittedChanges,
          todos: nextState.todos,
          todosLoaded: nextState.todosLoaded,
        ),
      );
      emit(nextState);
    });
    on<_TicketRunArchiveLoaded>((event, emit) {
      if (event.epoch == _runArchiveEpoch &&
          _runArchiveSeq[event.assignmentId] == event.seq) {
        _inFlightRunArchiveCursor.remove(event.assignmentId);
      }
      if (event.epoch != _runArchiveEpoch ||
          _runArchiveSeq[event.assignmentId] != event.seq ||
          state.openTicketId != event.ticketId) {
        return;
      }
      if (state.runDetails[event.assignmentId] == event.detail) return;
      emit(
        state.copyWith(
          runDetails: {...state.runDetails, event.assignmentId: event.detail},
        ),
      );
    });
    _boardSub = board.stream.listen((b) {
      final id = state.openTicketId;
      if (id == null) return;
      final summary = b.byId(id);
      if (summary != state.ticket) add(_TicketSummaryChanged(id, summary));
      final boardActivities = b.activitiesFor(id);
      if (boardActivities.isNotEmpty) {
        final next = upsertActivityList(state.activity, boardActivities);
        if (!identical(next, state.activity)) {
          add(_TicketActivitySynced(id, boardActivities));
        }
      }
    });
    _sync = HubSyncCoordinator(
      sessionPort: connection,
      autoRefreshOnChange: false,
      onSync: (session, {required fresh}) => add(const _TicketDetailSynced()),
      onReset: () => add(const _TicketDetailReset()),
      changeFilter: (event) =>
          _deliverableChangeKinds.contains(event.kind) ||
          event.kind.startsWith('plan.artifact') ||
          event.kind == 'ticket.todos' ||
          event.kind == 'ticket.inputs',
      onChange: (event, session) {
        if (isClosed) return;
        if (event.kind == 'ticket.todos') {
          final targetId = event.ticketId;
          if (targetId != null && targetId == state.openTicketId) {
            add(TicketTodosRefreshRequested(targetId));
          }
          return;
        }
        if (event.kind == 'ticket.inputs') {
          final targetId = event.ticketId;
          if (targetId != null && targetId == state.openTicketId) {
            add(TicketInputsRefreshRequested(targetId));
          }
          return;
        }
        add(_GlobalDeliverablesInvalidated(event.kind));
      },
      pollInterval: pollInterval,
      connectedPollInterval: connectedPollInterval,
      onPoll: (_) {
        if (isClosed) return null;
        final done = Completer<void>();
        add(TicketDetailPolled(done));
        return done.future;
      },
    );
  }

  TicketRepository? get _client =>
      _connection.currentSession.repositories?.tickets;

  Future<TranscriptExportResult> exportTicket(
    String ticketId, {
    bool includeTimestamps = true,
    bool includeToolSummaries = true,
  }) {
    final client = _client;
    if (client == null) {
      return Future.error(StateError('尚未连接到 Hub'));
    }
    return client.exportTicket(
      ticketId,
      includeTimestamps: includeTimestamps,
      includeToolSummaries: includeToolSummaries,
    );
  }

  void _reportError(Object e, String fallback) {
    _connection.reportError(formatHubError(e, fallbackPrefix: fallback));
  }

  Future<
    ({
      List<TicketMessage> msgs,
      List<TicketInput> inputs,
      List<TicketActivity> activity,
      Map<String, dynamic>? assignee,
      List<TraceEntryView>? trace,
      List<DeliverableView> deliverables,
      bool deliverablesLoaded,
      WhyExplanation? why,
      TicketCheckpointsSnapshot? checkpointsSnapshot,
      TicketTodosSnapshot? todosSnapshot,
    })
  >
  _loadTicket(
    TicketRepository client,
    String ticketId, {
    required bool includeTrace,
  }) async {
    final results = await Future.wait<Object?>([
      client.messages(ticketId),
      includeTrace
          ? client
                .trace(ticketId)
                .then<List<TraceEntryView>?>((v) => v, onError: (_, _) => null)
          : Future<List<TraceEntryView>?>.value(null),
      client
          .why(ticketId)
          .then<WhyExplanation?>((v) => v, onError: (_, _) => null),
      client
          .deliverables(ticketId: ticketId, includeBody: false)
          .then<List<DeliverableView>?>((v) => v, onError: (_, _) => null),
      client
          .checkpoints(ticketId)
          .then<TicketCheckpointsSnapshot?>((v) => v, onError: (_, _) => null),
      client
          .todos(ticketId)
          .then<TicketTodosSnapshot?>((v) => v, onError: (_, _) => null),
    ]);
    final conversation = results[0] as TicketConversation;
    final trace = results[1] as List<TraceEntryView>?;
    final why = results[2] as WhyExplanation?;
    final rawDeliverables = results[3] as List<DeliverableView>?;
    final deliverables = rawDeliverables ?? const <DeliverableView>[];
    final checkpointsSnapshot = results[4] as TicketCheckpointsSnapshot?;
    final todosSnapshot = results[5] as TicketTodosSnapshot?;
    return (
      msgs: conversation.messages,
      inputs: conversation.inputs,
      activity: conversation.activity,
      assignee: conversation.assignee,
      trace: trace,
      deliverables: deliverables,
      deliverablesLoaded: rawDeliverables != null,
      why: why,
      checkpointsSnapshot: checkpointsSnapshot,
      todosSnapshot: todosSnapshot,
    );
  }

  void _cacheSnapshot(String ticketId, _TicketDetailSnapshot snapshot) {
    _snapshotCache.remove(ticketId);
    _snapshotCache[ticketId] = snapshot;
    while (_snapshotCache.length > _maxCachedTickets) {
      final evictedId = _snapshotCache.keys.first;
      _snapshotCache.remove(evictedId);
      if (evictedId != state.openTicketId) {
        _inputsCursors.remove(evictedId);
        _traceCursors.remove(evictedId);
        _traceLoadedTickets.remove(evictedId);
        _traceStaleTickets.remove(evictedId);
      }
    }
  }

  _TicketDetailSnapshot? _readCachedSnapshot(String ticketId) {
    final hit = _snapshotCache.remove(ticketId);
    if (hit != null) {
      _snapshotCache[ticketId] = hit;
    }
    return hit;
  }

  String? _findRunArchiveToFetch(
    List<TraceEntryView> trace,
    Map<String, TraceEntryView> currentRunDetails,
  ) {
    String? latestAssignmentId;
    bool latestIsRunning = false;
    for (final e in trace.reversed) {
      if (e.kind == 'assignment.ended' && e.assignmentId != null) {
        latestAssignmentId = e.assignmentId;
        latestIsRunning = false;
        break;
      }
      if (e.kind == 'assignment.started' && e.assignmentId != null) {
        latestAssignmentId = e.assignmentId;
        latestIsRunning = true;
        break;
      }
    }
    if (latestAssignmentId != null &&
        (latestIsRunning ||
            !currentRunDetails.containsKey(latestAssignmentId))) {
      return latestAssignmentId;
    }
    return null;
  }

  void _fetchRunArchiveInBackground(
    TicketRepository client,
    String ticketId,
    String assignmentId,
  ) {
    final traceCursor = _traceCursors[ticketId] ?? traceCursorFor(state.trace);
    if (_inFlightRunArchiveCursor[assignmentId] == traceCursor ||
        state.loadingRunIds.contains(assignmentId)) {
      return;
    }
    final epoch = _runArchiveEpoch;
    final seq = ++_nextRunArchiveSeq;
    _runArchiveSeq[assignmentId] = seq;
    _inFlightRunArchiveCursor[assignmentId] = traceCursor;
    unawaited(() async {
      var dispatchedLoaded = false;
      try {
        final runDetail = await client.runArchive(assignmentId);
        if (isClosed ||
            epoch != _runArchiveEpoch ||
            _runArchiveSeq[assignmentId] != seq ||
            state.openTicketId != ticketId) {
          return;
        }
        dispatchedLoaded = true;
        add(
          _TicketRunArchiveLoaded(
            ticketId: ticketId,
            assignmentId: assignmentId,
            detail: runDetail,
            epoch: epoch,
            seq: seq,
          ),
        );
      } catch (_) {
        // Run archive analysis is optional; ignore if unavailable.
      } finally {
        if (!dispatchedLoaded &&
            epoch == _runArchiveEpoch &&
            _runArchiveSeq[assignmentId] == seq) {
          _inFlightRunArchiveCursor.remove(assignmentId);
        }
      }
    }());
  }

  /// Loads [ticketId] fully: its activity replaces the board's cache entry,
  /// and the rest lands in the view if the ticket is (still) open.
  Future<void> _reload(
    TicketRepository client,
    String ticketId,
    Emitter<TicketDetailState> emit, {
    Map<String, dynamic>? assigneeHint,
  }) async {
    final needsSummaryHydration = _board.state.summaryById(ticketId) == null;
    final includeTrace = _shouldFetchTrace;
    TicketSummary? hydratedSummary;
    final loadedFuture = _loadTicket(
      client,
      ticketId,
      includeTrace: includeTrace,
    );
    final summaryFuture = needsSummaryHydration
        ? client
              .tickets(ticketIds: [ticketId])
              .then<TicketSummary?>(
                (list) => list.isNotEmpty ? list.first : null,
                onError: (_, _) => null,
              )
        : Future<TicketSummary?>.value(null);
    final loaded = await loadedFuture;
    hydratedSummary = await summaryFuture;
    if (hydratedSummary != null && !isClosed) {
      _board.upsertTickets([hydratedSummary]);
    }
    _inputsCursors[ticketId] = inputCursorFor(loaded.inputs);
    _board.mergeActivities(ticketId, loaded.activity, replace: true);
    final assignee = assigneeHint ?? loaded.assignee;
    final existingCached = _snapshotCache[ticketId];
    final List<TraceEntryView> nextTrace;
    if (loaded.trace != null) {
      nextTrace = upsertTraceList(const [], loaded.trace!, replace: true);
      _traceCursors[ticketId] = traceCursorFor(nextTrace);
      _traceLoadedTickets.add(ticketId);
      _traceStaleTickets.remove(ticketId);
    } else {
      nextTrace =
          (state.openTicketId == ticketId
              ? state.trace
              : existingCached?.trace) ??
          const <TraceEntryView>[];
      if (!includeTrace) {
        _traceStaleTickets.add(ticketId);
      }
    }
    final nextCheckpoints =
        loaded.checkpointsSnapshot?.checkpoints ??
        (state.openTicketId == ticketId
            ? state.checkpoints
            : existingCached?.checkpoints) ??
        const <TicketCheckpointView>[];
    final nextIsGitWorkspace =
        loaded.checkpointsSnapshot?.isGitWorkspace ??
        (state.openTicketId == ticketId
            ? state.checkpointsIsGitWorkspace
            : existingCached?.checkpointsIsGitWorkspace) ??
        true;
    final nextHasUncommitted =
        loaded.checkpointsSnapshot?.hasUncommittedChanges ??
        (state.openTicketId == ticketId
            ? state.checkpointsHasUncommittedChanges
            : existingCached?.checkpointsHasUncommittedChanges) ??
        false;
    final nextTodos =
        loaded.todosSnapshot?.todos ??
        (state.openTicketId == ticketId
            ? state.todos
            : existingCached?.todos) ??
        const <TicketTodoItem>[];
    final nextTodosLoaded =
        loaded.todosSnapshot != null ||
        (state.openTicketId == ticketId
            ? state.todosLoaded
            : (existingCached?.todosLoaded ?? false));
    final prevDeliverables =
        (state.openTicketId == ticketId
            ? state.deliverables
            : existingCached?.deliverables) ??
        const <DeliverableView>[];
    final bodyCacheDelta = loaded.deliverablesLoaded
        ? _reconcileTicketDeliverableBodyCache(
            prevDeliverables: prevDeliverables,
            nextDeliverables: loaded.deliverables,
          )
        : (bodiesChanged: false, loadingIds: null, bodyErrors: null);
    _cacheSnapshot(
      ticketId,
      _TicketDetailSnapshot(
        messages: loaded.msgs,
        inputs: loaded.inputs,
        activity: loaded.activity,
        assignee: assignee,
        trace: nextTrace,
        deliverables: loaded.deliverables,
        why: loaded.why,
        checkpoints: nextCheckpoints,
        checkpointsIsGitWorkspace: nextIsGitWorkspace,
        checkpointsHasUncommittedChanges: nextHasUncommitted,
        todos: nextTodos,
        todosLoaded: nextTodosLoaded,
      ),
    );
    if (state.openTicketId != ticketId) {
      if (bodyCacheDelta.bodiesChanged ||
          bodyCacheDelta.loadingIds != null ||
          bodyCacheDelta.bodyErrors != null) {
        emit(
          state.copyWith(
            deliverableBodies: bodyCacheDelta.bodiesChanged
                ? _snapshotDeliverableBodies()
                : null,
            deliverableBodyAt: bodyCacheDelta.bodiesChanged
                ? _snapshotDeliverableBodyAt()
                : null,
            loadingDeliverableBodyIds: bodyCacheDelta.loadingIds,
            deliverableBodyErrors: bodyCacheDelta.bodyErrors,
          ),
        );
      }
      return;
    }
    final resolvedTicket = _board.state.byId(ticketId) ?? hydratedSummary;
    final runArchiveAssignmentId = _diagnosticsVisible
        ? _findRunArchiveToFetch(nextTrace, state.runDetails)
        : null;
    emit(
      state.copyWith(
        ticket: resolvedTicket,
        clearTicket: resolvedTicket == null,
        messages: loaded.msgs,
        inputs: loaded.inputs,
        activity: loaded.activity,
        assignee: assignee,
        clearAssignee: assignee == null,
        trace: nextTrace,
        deliverables: loaded.deliverables,
        deliverableBodies: bodyCacheDelta.bodiesChanged
            ? _snapshotDeliverableBodies()
            : null,
        deliverableBodyAt: bodyCacheDelta.bodiesChanged
            ? _snapshotDeliverableBodyAt()
            : null,
        loadingDeliverableBodyIds: bodyCacheDelta.loadingIds,
        deliverableBodyErrors: bodyCacheDelta.bodyErrors,
        why: loaded.why,
        clearWhy: loaded.why == null,
        checkpoints: nextCheckpoints,
        checkpointsIsGitWorkspace: nextIsGitWorkspace,
        checkpointsHasUncommittedChanges: nextHasUncommitted,
        todos: nextTodos,
        todosLoaded: nextTodosLoaded,
        clearTodosError: true,
        isLoading: false,
      ),
    );
    if (runArchiveAssignmentId != null) {
      _fetchRunArchiveInBackground(client, ticketId, runArchiveAssignmentId);
    }
  }

  /// Preserves fresh cached bodies during a single-ticket reload and evicts
  /// only entries belonging to the reloaded ticket whose `at` timestamp
  /// changed or that were removed from that ticket. Cached bodies for other
  /// tickets remain untouched.
  ({bool bodiesChanged, Set<int>? loadingIds, Map<int, String>? bodyErrors})
  _reconcileTicketDeliverableBodyCache({
    required List<DeliverableView> prevDeliverables,
    required List<DeliverableView> nextDeliverables,
  }) {
    final prevAtById = <int, int>{
      for (final d in prevDeliverables) d.reportId: d.at,
    };
    final nextAtById = <int, int>{
      for (final d in nextDeliverables) d.reportId: d.at,
    };
    final evictedIds = <int>[];
    for (final id in _deliverableBodyCache.keys) {
      final nextAt = nextAtById[id];
      final cachedAt = _deliverableBodyAt[id];
      if (nextAt != null) {
        if ((cachedAt != null && cachedAt != nextAt) ||
            (prevAtById.containsKey(id) && prevAtById[id] != nextAt)) {
          evictedIds.add(id);
        }
      } else if (prevAtById.containsKey(id)) {
        evictedIds.add(id);
      }
    }
    for (final id in evictedIds) {
      _deliverableBodyCache.remove(id);
      _deliverableBodyAt.remove(id);
    }

    Set<int>? nextLoading;
    for (final id in state.loadingDeliverableBodyIds) {
      final nextAt = nextAtById[id];
      final inFlightAt = _deliverableBodyInFlightAt[id];
      final staleInFlight = nextAt != null
          ? ((inFlightAt != null && inFlightAt != nextAt) ||
                (prevAtById.containsKey(id) && prevAtById[id] != nextAt))
          : prevAtById.containsKey(id);
      if (staleInFlight) {
        _deliverableBodySeq.remove(id);
        _deliverableBodyInFlightAt.remove(id);
        nextLoading ??= Set<int>.from(state.loadingDeliverableBodyIds);
        nextLoading.remove(id);
      }
    }

    Map<int, String>? nextErrors;
    if (state.deliverableBodyErrors.isNotEmpty) {
      for (final id in state.deliverableBodyErrors.keys) {
        final nextAt = nextAtById[id];
        final changedOnTicket = nextAt != null
            ? (prevAtById.containsKey(id) && prevAtById[id] != nextAt)
            : prevAtById.containsKey(id);
        if (changedOnTicket || evictedIds.contains(id)) {
          nextErrors ??= Map<int, String>.from(state.deliverableBodyErrors);
          nextErrors.remove(id);
        }
      }
    }

    return (
      bodiesChanged: evictedIds.isNotEmpty,
      loadingIds: nextLoading,
      bodyErrors: nextErrors,
    );
  }

  Future<void> _openTicket(
    String ticketId,
    Emitter<TicketDetailState> emit,
  ) async {
    final switching = ticketId != state.openTicketId;
    if (switching) {
      _invalidateRunArchiveFetches();
      _invalidateCheckpointDiffs();
    }
    _board.setPinnedTicketId(ticketId);
    final cached = switching ? _readCachedSnapshot(ticketId) : null;
    final initialTicket = _board.state.byId(ticketId);
    emit(
      TicketDetailState(
        openTicketId: ticketId,
        ticket: initialTicket,
        messages: switching ? (cached?.messages ?? const []) : state.messages,
        inputs: switching ? (cached?.inputs ?? const []) : state.inputs,
        activity: switching ? (cached?.activity ?? const []) : state.activity,
        assignee: switching ? cached?.assignee : state.assignee,
        trace: switching ? (cached?.trace ?? const []) : state.trace,
        runDetails: switching ? const {} : state.runDetails,
        loadingRunIds: switching ? const {} : state.loadingRunIds,
        runStreams: switching ? const {} : state.runStreams,
        contextSnapshotSlice: switching
            ? const AsyncDataSlice<SessionContextView?>(data: null)
            : state.contextSnapshotSlice,
        contextTarget: switching ? 'ticket' : state.contextTarget,
        deliverables: switching
            ? (cached?.deliverables ?? const [])
            : state.deliverables,
        globalDeliverables: state.globalDeliverables,
        globalDeliverablesLoaded: state.globalDeliverablesLoaded,
        globalDeliverablesStale: state.globalDeliverablesStale,
        globalDeliverablesHasMore: state.globalDeliverablesHasMore,
        loadingGlobalDeliverables: state.loadingGlobalDeliverables,
        globalDeliverablesError: state.globalDeliverablesError,
        deliverableSearchQuery: state.deliverableSearchQuery,
        deliverableSearchProject: state.deliverableSearchProject,
        deliverableSearchResults: state.deliverableSearchResults,
        searchingDeliverables: state.searchingDeliverables,
        deliverableSearchError: state.deliverableSearchError,
        deliverableBodies: state.deliverableBodies,
        deliverableBodyAt: state.deliverableBodyAt,
        loadingDeliverableBodyIds: state.loadingDeliverableBodyIds,
        deliverableBodyErrors: state.deliverableBodyErrors,
        why: switching ? cached?.why : state.why,
        checkpoints: switching
            ? (cached?.checkpoints ?? const [])
            : state.checkpoints,
        checkpointsIsGitWorkspace: switching
            ? (cached?.checkpointsIsGitWorkspace ?? true)
            : state.checkpointsIsGitWorkspace,
        checkpointsHasUncommittedChanges: switching
            ? (cached?.checkpointsHasUncommittedChanges ?? false)
            : state.checkpointsHasUncommittedChanges,
        checkpointDiffs: switching ? const {} : state.checkpointDiffs,
        loadingCheckpointDiffIds: switching
            ? const {}
            : state.loadingCheckpointDiffIds,
        checkpointDiffErrors: switching ? const {} : state.checkpointDiffErrors,
        todos: switching ? (cached?.todos ?? const []) : state.todos,
        todosLoaded: switching
            ? (cached?.todosLoaded ?? false)
            : state.todosLoaded,
        todosMutating: false,
        todosError: switching ? null : state.todosError,
        isLoading:
            initialTicket == null ||
            (switching ? cached == null : state.messages.isEmpty),
        submittedFeedbackLabels: switching
            ? const {}
            : state.submittedFeedbackLabels,
        lastFeedbackLabel: switching ? null : state.lastFeedbackLabel,
        actionOutcomeNonce: state.actionOutcomeNonce,
        lastActionOutcome: state.lastActionOutcome,
      ),
    );
    _connection.clearError();
    final active = _client;
    if (active == null) {
      emit(state.copyWith(isLoading: false));
      return;
    }
    try {
      await _reload(active, ticketId, emit);
    } catch (e) {
      if (state.openTicketId == ticketId) {
        emit(state.copyWith(isLoading: false));
      }
      _reportError(e, '加载消息失败');
    }
  }

  Future<void> _onPanelOpened(
    TicketPanelOpened event,
    Emitter<TicketDetailState> emit,
  ) => _openTicket(event.ticketId, emit);

  void _onPanelClosed(
    TicketPanelClosed event,
    Emitter<TicketDetailState> emit,
  ) {
    _invalidateRunArchiveFetches();
    _invalidateCheckpointDiffs();
    _board.setPinnedTicketId(null);
    emit(
      TicketDetailState(
        globalDeliverables: state.globalDeliverables,
        globalDeliverablesLoaded: state.globalDeliverablesLoaded,
        globalDeliverablesStale: state.globalDeliverablesStale,
        globalDeliverablesHasMore: state.globalDeliverablesHasMore,
        loadingGlobalDeliverables: state.loadingGlobalDeliverables,
        globalDeliverablesError: state.globalDeliverablesError,
        deliverableSearchQuery: state.deliverableSearchQuery,
        deliverableSearchProject: state.deliverableSearchProject,
        deliverableSearchResults: state.deliverableSearchResults,
        searchingDeliverables: state.searchingDeliverables,
        deliverableSearchError: state.deliverableSearchError,
        deliverableBodies: state.deliverableBodies,
        deliverableBodyAt: state.deliverableBodyAt,
        loadingDeliverableBodyIds: state.loadingDeliverableBodyIds,
        deliverableBodyErrors: state.deliverableBodyErrors,
        contextTarget: 'main',
        actionOutcomeNonce: state.actionOutcomeNonce,
        lastActionOutcome: state.lastActionOutcome,
      ),
    );
  }

  void _onGlobalDeliverablesInvalidated(
    _GlobalDeliverablesInvalidated event,
    Emitter<TicketDetailState> emit,
  ) {
    if (state.loadingGlobalDeliverables) {
      _globalDeliverablesDirtyDuringFetch = true;
    }
    final shouldMarkStale =
        (state.globalDeliverablesLoaded ||
            state.globalDeliverables.isNotEmpty) &&
        !state.globalDeliverablesStale;
    final evictCurated = _isCuratedDeliverableChangeKind(event.kind);
    final curatedEvicted = evictCurated && _evictCuratedDeliverableBodies();
    final hasCuratedLoading =
        evictCurated && state.loadingDeliverableBodyIds.any((id) => id < 0);
    final hasCuratedErrors =
        evictCurated && state.deliverableBodyErrors.keys.any((id) => id < 0);
    if (!shouldMarkStale &&
        !curatedEvicted &&
        !hasCuratedLoading &&
        !hasCuratedErrors) {
      return;
    }
    emit(
      state.copyWith(
        globalDeliverablesStale: shouldMarkStale ? true : null,
        deliverableBodies: curatedEvicted ? _snapshotDeliverableBodies() : null,
        deliverableBodyAt: curatedEvicted ? _snapshotDeliverableBodyAt() : null,
        loadingDeliverableBodyIds: hasCuratedLoading
            ? state.loadingDeliverableBodyIds.where((id) => id >= 0).toSet()
            : null,
        deliverableBodyErrors: hasCuratedErrors
            ? Map<int, String>.fromEntries(
                state.deliverableBodyErrors.entries.where((e) => e.key >= 0),
              )
            : null,
      ),
    );
  }

  Future<void> _onGlobalDeliverablesRequested(
    GlobalDeliverablesRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    if (event.limit != null) {
      _globalDeliverablesLimit = math.max(
        _globalDeliverablesLimit,
        event.limit!,
      );
    }
    final requestedLimit = _globalDeliverablesLimit;
    final fetchSeq = ++_globalDeliverablesFetchSeq;
    _globalDeliverablesDirtyDuringFetch = false;
    emit(
      state.copyWith(
        loadingGlobalDeliverables: true,
        clearGlobalDeliverablesError: true,
      ),
    );
    try {
      final rawItems = await active.deliverables(
        limit: requestedLimit + 1,
        includeBody: false,
      );
      if (!identical(_client, active) ||
          fetchSeq != _globalDeliverablesFetchSeq) {
        return;
      }
      final hasMore = rawItems.length > requestedLimit;
      final items = hasMore ? rawItems.sublist(0, requestedLimit) : rawItems;

      final prevAtById = <int, int>{
        for (final d in state.globalDeliverables) d.reportId: d.at,
      };
      final nextAtById = <int, int>{for (final d in items) d.reportId: d.at};
      final evictedIds = <int>[];
      for (final id in _deliverableBodyCache.keys) {
        final nextAt = nextAtById[id];
        final cachedAt = _deliverableBodyAt[id];
        if (nextAt == null ||
            (cachedAt != null && cachedAt < nextAt) ||
            (prevAtById.containsKey(id) && prevAtById[id] != nextAt)) {
          evictedIds.add(id);
        }
      }
      for (final id in evictedIds) {
        _deliverableBodyCache.remove(id);
        _deliverableBodyAt.remove(id);
      }
      final nextLoading = Set<int>.from(state.loadingDeliverableBodyIds);
      for (final id in nextLoading.toList()) {
        final nextAt = nextAtById[id];
        if (prevAtById.containsKey(id) && prevAtById[id] != nextAt) {
          _deliverableBodySeq.remove(id);
          _deliverableBodyInFlightAt.remove(id);
          nextLoading.remove(id);
        }
      }

      emit(
        state.copyWith(
          globalDeliverables: items,
          globalDeliverablesLoaded: true,
          globalDeliverablesStale: _globalDeliverablesDirtyDuringFetch,
          globalDeliverablesHasMore: hasMore,
          loadingGlobalDeliverables: false,
          clearGlobalDeliverablesError: true,
          deliverableBodies: _snapshotDeliverableBodies(),
          deliverableBodyAt: _snapshotDeliverableBodyAt(),
          loadingDeliverableBodyIds: nextLoading,
          deliverableBodyErrors: const {},
        ),
      );
    } catch (e) {
      if (!identical(_client, active) ||
          fetchSeq != _globalDeliverablesFetchSeq) {
        return;
      }
      emit(
        state.copyWith(
          loadingGlobalDeliverables: false,
          globalDeliverablesError: formatHubError(e, fallbackPrefix: '加载产物库失败'),
        ),
      );
    }
  }

  void _onDeliverableSearchChanged(
    DeliverableSearchChanged event,
    Emitter<TicketDetailState> emit,
  ) {
    final normalizedQuery = event.query.trim();
    final trimmedProject = event.project?.trim();
    final normalizedProject =
        (trimmedProject != null && trimmedProject.isNotEmpty)
        ? trimmedProject
        : null;

    if (normalizedQuery.isEmpty) {
      _clearDeliverableSearch(emit);
      return;
    }

    if (!event.force &&
        state.deliverableSearchQuery == normalizedQuery &&
        state.deliverableSearchProject == normalizedProject &&
        (state.searchingDeliverables || state.deliverableSearchError == null)) {
      return;
    }

    _deliverableSearchDebounce?.cancel();
    _deliverableSearchDebounce = null;
    final seq = ++_deliverableSearchSeq;

    emit(
      state.copyWith(
        deliverableSearchQuery: normalizedQuery,
        deliverableSearchProject: normalizedProject,
        clearDeliverableSearchProject: normalizedProject == null,
        deliverableSearchResults: const [],
        searchingDeliverables: true,
        clearDeliverableSearchError: true,
      ),
    );

    if (event.immediate || deliverableSearchDebounceDuration <= Duration.zero) {
      add(
        _DeliverableSearchExecuted(
          query: normalizedQuery,
          project: normalizedProject,
          seq: seq,
        ),
      );
      return;
    }

    _deliverableSearchDebounce = Timer(deliverableSearchDebounceDuration, () {
      _deliverableSearchDebounce = null;
      if (!isClosed && seq == _deliverableSearchSeq) {
        add(
          _DeliverableSearchExecuted(
            query: normalizedQuery,
            project: normalizedProject,
            seq: seq,
          ),
        );
      }
    });
  }

  void _onDeliverableSearchCleared(
    DeliverableSearchCleared event,
    Emitter<TicketDetailState> emit,
  ) {
    _clearDeliverableSearch(emit);
  }

  void _clearDeliverableSearch(Emitter<TicketDetailState> emit) {
    _deliverableSearchDebounce?.cancel();
    _deliverableSearchDebounce = null;
    _deliverableSearchSeq++;
    if (state.deliverableSearchQuery == null &&
        state.deliverableSearchProject == null &&
        state.deliverableSearchResults.isEmpty &&
        !state.searchingDeliverables &&
        state.deliverableSearchError == null) {
      return;
    }
    emit(
      state.copyWith(
        clearDeliverableSearchQuery: true,
        clearDeliverableSearchProject: true,
        deliverableSearchResults: const [],
        searchingDeliverables: false,
        clearDeliverableSearchError: true,
      ),
    );
  }

  Future<void> _onDeliverableSearchExecuted(
    _DeliverableSearchExecuted event,
    Emitter<TicketDetailState> emit,
  ) async {
    if (event.seq != _deliverableSearchSeq) return;
    final active = _client;
    if (active == null) {
      emit(state.copyWith(searchingDeliverables: false));
      return;
    }
    try {
      final items = await active.deliverables(
        query: event.query,
        project: event.project,
        limit: deliverableSearchLimit,
        includeBody: false,
      );
      if (!identical(_client, active) || event.seq != _deliverableSearchSeq) {
        return;
      }
      emit(
        state.copyWith(
          deliverableSearchResults: items,
          searchingDeliverables: false,
          clearDeliverableSearchError: true,
        ),
      );
    } catch (e) {
      if (!identical(_client, active) || event.seq != _deliverableSearchSeq) {
        return;
      }
      emit(
        state.copyWith(
          searchingDeliverables: false,
          deliverableSearchError: formatHubError(e, fallbackPrefix: '搜索产物正文失败'),
        ),
      );
    }
  }

  Future<void> _onDeliverableBodyRequested(
    DeliverableBodyRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    final reportId = event.reportId;
    var evictedStale = false;
    if (_deliverableBodyCache.containsKey(reportId)) {
      final cachedAt = _deliverableBodyAt[reportId];
      final isFresh =
          event.expectedAt == null ||
          (cachedAt != null && cachedAt >= event.expectedAt!);
      if (isFresh) {
        final existing = _deliverableBodyCache.remove(reportId)!;
        _deliverableBodyCache[reportId] = existing;
        return;
      }
      _deliverableBodyCache.remove(reportId);
      _deliverableBodyAt.remove(reportId);
      evictedStale = true;
    }
    if (state.loadingDeliverableBodyIds.contains(reportId)) {
      final inFlightAt = _deliverableBodyInFlightAt[reportId];
      final needsNewer =
          event.expectedAt != null &&
          (inFlightAt == null || inFlightAt < event.expectedAt!);
      if (!needsNewer) return;
    }

    final epoch = _deliverableBodyEpoch;
    final seq = ++_nextDeliverableBodySeq;
    _deliverableBodySeq[reportId] = seq;
    _deliverableBodyInFlightAt[reportId] = event.expectedAt;

    final nextErrors = Map<int, String>.from(state.deliverableBodyErrors)
      ..remove(reportId);
    emit(
      state.copyWith(
        deliverableBodies: evictedStale ? _snapshotDeliverableBodies() : null,
        deliverableBodyAt: evictedStale ? _snapshotDeliverableBodyAt() : null,
        loadingDeliverableBodyIds: {
          ...state.loadingDeliverableBodyIds,
          reportId,
        },
        deliverableBodyErrors: nextErrors,
      ),
    );
    try {
      final items = await active.deliverables(
        reportId: reportId,
        planId: event.planId,
        includeBody: true,
        limit: 1,
      );
      if (!identical(_client, active) ||
          epoch != _deliverableBodyEpoch ||
          _deliverableBodySeq[reportId] != seq) {
        return;
      }
      _deliverableBodySeq.remove(reportId);
      _deliverableBodyInFlightAt.remove(reportId);
      final loadedItem = items.isNotEmpty ? items.first : null;
      final loadedBody = loadedItem?.body;
      final resolvedBody = loadedBody ?? '';
      final resolvedAt = switch ((loadedItem?.at, event.expectedAt)) {
        (final int itemAt, final int expAt) => math.max(itemAt, expAt),
        (final int itemAt, null) => itemAt,
        (null, final int expAt) => expAt,
        (null, null) => null,
      };
      _cacheDeliverableBody(reportId, resolvedBody, at: resolvedAt);
      final nextLoading = Set<int>.from(state.loadingDeliverableBodyIds)
        ..remove(reportId);
      final clearedErrors = Map<int, String>.from(state.deliverableBodyErrors)
        ..remove(reportId);
      emit(
        state.copyWith(
          deliverableBodies: _snapshotDeliverableBodies(),
          deliverableBodyAt: _snapshotDeliverableBodyAt(),
          loadingDeliverableBodyIds: nextLoading,
          deliverableBodyErrors: clearedErrors,
        ),
      );
    } catch (e) {
      if (!identical(_client, active) ||
          epoch != _deliverableBodyEpoch ||
          _deliverableBodySeq[reportId] != seq) {
        return;
      }
      _deliverableBodySeq.remove(reportId);
      _deliverableBodyInFlightAt.remove(reportId);
      final nextLoading = Set<int>.from(state.loadingDeliverableBodyIds)
        ..remove(reportId);
      final nextErrors = Map<int, String>.from(state.deliverableBodyErrors)
        ..[reportId] = formatHubError(e, fallbackPrefix: '加载产物内容失败');
      emit(
        state.copyWith(
          loadingDeliverableBodyIds: nextLoading,
          deliverableBodyErrors: nextErrors,
        ),
      );
    }
  }

  Future<void> _onStopRequested(
    TicketStopRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(stopping: true));
    try {
      await active.stopTicket(ticketId: event.ticketId, reason: event.reason);
      await Future.wait([
        _board.refresh(active),
        if (state.openTicketId == event.ticketId)
          _reload(active, event.ticketId, emit),
      ]);
      emit(state.copyWith(stopping: false));
      _connection.clearError();
    } catch (e) {
      emit(state.copyWith(stopping: false));
      _reportError(e, '停止工单失败');
    }
  }

  Future<void> _refreshInputsAfterMutation(
    TicketRepository active,
    String ticketId,
    Emitter<TicketDetailState> emit,
  ) async {
    try {
      final conv = await active.messages(ticketId);
      if (isClosed || state.openTicketId != ticketId) return;
      _inputsCursors[ticketId] = inputCursorFor(conv.inputs);
      emit(state.copyWith(inputs: conv.inputs));
    } catch (_) {}
  }

  Future<void> _onInputsRefreshRequested(
    TicketInputsRefreshRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null || state.openTicketId != event.ticketId) return;
    await _refreshInputsAfterMutation(active, event.ticketId, emit);
  }

  Future<void> _onQueuedInputUpdateRequested(
    TicketQueuedInputUpdateRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    if (state.mutatingQueuedInputIds.contains(event.inputId)) return;
    final trimmed = event.text.trim();
    if (trimmed.isEmpty) return;
    emit(
      state.copyWith(
        mutatingQueuedInputIds: {
          ...state.mutatingQueuedInputIds,
          event.inputId,
        },
      ),
    );
    try {
      final inputs = await active.updateQueuedInput(
        ticketId: event.ticketId,
        inputId: event.inputId,
        text: trimmed,
      );
      if (isClosed) return;
      final nextMutating = Set<String>.from(state.mutatingQueuedInputIds)
        ..remove(event.inputId);
      if (state.openTicketId == event.ticketId) {
        _inputsCursors[event.ticketId] = inputCursorFor(inputs);
        emit(
          state.copyWith(inputs: inputs, mutatingQueuedInputIds: nextMutating),
        );
      } else {
        emit(state.copyWith(mutatingQueuedInputIds: nextMutating));
      }
    } catch (e) {
      if (isClosed) return;
      final nextMutating = Set<String>.from(state.mutatingQueuedInputIds)
        ..remove(event.inputId);
      emit(state.copyWith(mutatingQueuedInputIds: nextMutating));
      if (e is SuperAgentApiException && e.status == 409) {
        await Future.wait([
          _board.refresh(active),
          if (state.openTicketId == event.ticketId)
            _refreshInputsAfterMutation(active, event.ticketId, emit),
        ]);
        _connection.reportError(
          _queuedInputConflictMessage(e, fallback: '该排队消息已被当前轮次读取，已刷新排队列表'),
        );
      } else {
        _reportError(e, '更新排队消息失败');
      }
    }
  }

  Future<void> _onQueuedInputCancelRequested(
    TicketQueuedInputCancelRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    if (state.mutatingQueuedInputIds.contains(event.inputId)) return;
    emit(
      state.copyWith(
        mutatingQueuedInputIds: {
          ...state.mutatingQueuedInputIds,
          event.inputId,
        },
      ),
    );
    try {
      final inputs = await active.cancelQueuedInput(
        ticketId: event.ticketId,
        inputId: event.inputId,
      );
      if (isClosed) return;
      final nextMutating = Set<String>.from(state.mutatingQueuedInputIds)
        ..remove(event.inputId);
      if (state.openTicketId == event.ticketId) {
        _inputsCursors[event.ticketId] = inputCursorFor(inputs);
        emit(
          state.copyWith(inputs: inputs, mutatingQueuedInputIds: nextMutating),
        );
      } else {
        emit(state.copyWith(mutatingQueuedInputIds: nextMutating));
      }
    } catch (e) {
      if (isClosed) return;
      final nextMutating = Set<String>.from(state.mutatingQueuedInputIds)
        ..remove(event.inputId);
      emit(state.copyWith(mutatingQueuedInputIds: nextMutating));
      if (e is SuperAgentApiException && e.status == 409) {
        await Future.wait([
          _board.refresh(active),
          if (state.openTicketId == event.ticketId)
            _refreshInputsAfterMutation(active, event.ticketId, emit),
        ]);
        _connection.reportError(
          _queuedInputConflictMessage(e, fallback: '该排队消息已被当前轮次读取，已刷新排队列表'),
        );
      } else {
        _reportError(e, '移除排队消息失败');
      }
    }
  }

  Future<void> _onInterruptAndRedirectRequested(
    TicketInterruptAndRedirectRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null || state.redirecting) return;
    emit(state.copyWith(redirecting: true));
    try {
      final inputs = await active.interruptAndRedirectTicket(
        ticketId: event.ticketId,
        reason: event.reason,
      );
      if (isClosed) return;
      if (state.openTicketId == event.ticketId) {
        _inputsCursors[event.ticketId] = inputCursorFor(inputs);
        emit(state.copyWith(inputs: inputs));
      }
      await Future.wait([
        _board.refresh(active),
        if (state.openTicketId == event.ticketId)
          _reload(active, event.ticketId, emit),
      ]);
      if (!isClosed) {
        emit(state.copyWith(redirecting: false));
      }
    } catch (e) {
      if (isClosed) return;
      emit(state.copyWith(redirecting: false));
      if (e is SuperAgentApiException && e.status == 409) {
        await Future.wait([
          _board.refresh(active),
          if (state.openTicketId == event.ticketId)
            _refreshInputsAfterMutation(active, event.ticketId, emit),
        ]);
        _connection.reportError(
          _queuedInputConflictMessage(e, fallback: '排队消息已被当前轮次读取，已刷新排队列表'),
        );
      } else {
        _reportError(e, '中断并立即发送失败');
      }
    }
  }

  String _queuedInputConflictMessage(
    SuperAgentApiException error, {
    required String fallback,
  }) {
    final code = error.details?['code']?.toString().trim();
    return switch (code) {
      'INPUT_ALREADY_BOUND' => '该排队消息已被当前轮次读取，已刷新排队列表',
      'TICKET_ALREADY_ENDED' => '该工单已结束，无法操作排队消息，已刷新状态',
      'NO_PENDING_INPUTS' => '当前没有待发送的排队消息，已刷新排队列表',
      _ => fallback,
    };
  }

  Future<void> _onRetryRequested(
    TicketRetryRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    emit(state.copyWith(retrying: true));
    try {
      await active.retryTicket(
        ticketId: event.ticketId,
        fresh: event.fresh,
        profile: event.profile,
      );
      await Future.wait([
        _board.refresh(active),
        if (state.openTicketId == event.ticketId)
          _reload(active, event.ticketId, emit),
      ]);
      emit(state.copyWith(retrying: false));
      _connection.clearError();
    } catch (e) {
      emit(state.copyWith(retrying: false));
      _reportError(e, '重试工单失败');
    }
  }

  Future<void> _onRunDetailRequested(
    TicketRunDetailRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    final id = event.assignmentId;
    if (state.loadingRunIds.contains(id)) return;
    final ticketId = state.openTicketId;
    final epoch = _runArchiveEpoch;
    final seq = ++_nextRunArchiveSeq;
    _runArchiveSeq[id] = seq;
    _inFlightRunArchiveCursor.remove(id);
    emit(state.copyWith(loadingRunIds: {...state.loadingRunIds, id}));
    try {
      final entry = await active.runArchive(id);
      if (epoch != _runArchiveEpoch || state.openTicketId != ticketId) return;
      final nextLoading = Set<String>.from(state.loadingRunIds)..remove(id);
      if (_runArchiveSeq[id] == seq) {
        emit(
          state.copyWith(
            runDetails: {...state.runDetails, id: entry},
            loadingRunIds: nextLoading,
          ),
        );
      } else {
        emit(state.copyWith(loadingRunIds: nextLoading));
      }
    } catch (e) {
      if (epoch != _runArchiveEpoch || state.openTicketId != ticketId) return;
      final nextLoading = Set<String>.from(state.loadingRunIds)..remove(id);
      emit(state.copyWith(loadingRunIds: nextLoading));
      _reportError(e, '加载执行记录详情失败');
    }
  }

  Future<void> _onRunStreamRequested(
    TicketRunStreamRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    final ticketId = state.openTicketId;
    if (active == null || ticketId == null || !_shouldFetchTrace) return;
    final id = event.assignmentId;
    final prev = event.reset ? null : state.runStreams[id];
    if (prev != null && prev.loading) return;
    final baseState = prev ?? RunStreamState(assignmentId: id);
    emit(
      state.copyWith(
        runStreams: {
          ...state.runStreams,
          id: baseState.copyWith(loading: true, clearError: true),
        },
      ),
    );
    try {
      final chunk = await active.runStream(
        id,
        offset: baseState.nextOffset,
        stderrOffset: baseState.nextStderrOffset,
      );
      if (state.openTicketId != ticketId) return;
      final existing = event.reset
          ? RunStreamState(assignmentId: id)
          : (state.runStreams[id] ?? RunStreamState(assignmentId: id));
      final combinedEvents = [...existing.events, ...chunk.events];
      final trimmedEvents = combinedEvents.length > RunStreamState.maxEvents
          ? combinedEvents.sublist(
              combinedEvents.length - RunStreamState.maxEvents,
            )
          : combinedEvents;
      final combinedStderr = existing.stderr + chunk.stderr;
      final trimmedStderr =
          combinedStderr.length > RunStreamState.maxStderrBytes
          ? combinedStderr.substring(
              combinedStderr.length - RunStreamState.maxStderrBytes,
            )
          : combinedStderr;
      emit(
        state.copyWith(
          runStreams: {
            ...state.runStreams,
            id: RunStreamState(
              assignmentId: id,
              events: List<RunStreamLine>.unmodifiable(trimmedEvents),
              stderr: trimmedStderr,
              nextOffset: chunk.nextOffset,
              nextStderrOffset: chunk.nextStderrOffset,
              running: chunk.running,
              restricted: chunk.restricted,
              restrictionReason: chunk.restrictionReason,
              hasMore: chunk.hasMore,
              loading: false,
            ),
          },
        ),
      );
    } catch (e) {
      if (state.openTicketId != ticketId) return;
      final current = state.runStreams[id] ?? RunStreamState(assignmentId: id);
      emit(
        state.copyWith(
          runStreams: {
            ...state.runStreams,
            id: current.copyWith(loading: false, error: formatHubError(e)),
          },
        ),
      );
    }
  }

  Future<void> _onCloseRequested(
    TicketCloseRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    try {
      await active.closeTicket(ticketId: event.ticketId, reason: event.reason);
      await Future.wait([
        _board.refresh(active),
        _reload(active, event.ticketId, emit),
      ]);
      _connection.clearError();
      emit(
        state.copyWith(
          actionOutcomeNonce: state.actionOutcomeNonce + 1,
          lastActionOutcome: TicketActionOutcome.success(
            kind: TicketActionKind.close,
            ticketId: event.ticketId,
          ),
        ),
      );
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '关闭工单失败');
      _connection.reportError(msg);
      emit(
        state.copyWith(
          actionOutcomeNonce: state.actionOutcomeNonce + 1,
          lastActionOutcome: TicketActionOutcome.failure(
            kind: TicketActionKind.close,
            ticketId: event.ticketId,
            errorMessage: msg,
          ),
        ),
      );
    }
  }

  Future<void> _onArchiveRequested(
    TicketArchiveRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    try {
      await active.archiveTicket(
        ticketId: event.ticketId,
        reason: event.reason,
      );
      if (isClosed || !identical(_client, active)) return;
      _board.patchPhase(
        event.ticketId,
        TicketPhase.archived,
        _board.state.summaryById(event.ticketId)?.endedReason,
        archivedReason: event.reason,
      );
      await Future.wait([
        _board.refresh(active),
        if (state.openTicketId == event.ticketId)
          _reload(active, event.ticketId, emit),
      ]);
      if (isClosed || !identical(_client, active)) return;
      TicketSummary? archivedSummary;
      final currentSummary = _board.state.summaryById(event.ticketId);
      final needsHydration =
          currentSummary?.phase.isArchived != true ||
          (currentSummary?.archivedAt == null &&
              currentSummary?.archivedBy == null);
      if ((state.openTicketId == event.ticketId ||
              _board.isTicketPinned(event.ticketId)) &&
          needsHydration) {
        final fetched = await active.tickets(ticketIds: [event.ticketId]);
        if (!isClosed &&
            identical(_client, active) &&
            (state.openTicketId == event.ticketId ||
                _board.isTicketPinned(event.ticketId)) &&
            fetched.isNotEmpty) {
          _board.upsertTickets(fetched);
          if (state.openTicketId == event.ticketId) {
            archivedSummary =
                _board.state.byId(event.ticketId) ?? fetched.first;
          }
        }
      }
      if (isClosed || !identical(_client, active)) return;
      _connection.clearError();
      emit(
        state.copyWith(
          ticket: state.openTicketId == event.ticketId ? archivedSummary : null,
          actionOutcomeNonce: state.actionOutcomeNonce + 1,
          lastActionOutcome: TicketActionOutcome.success(
            kind: TicketActionKind.archive,
            ticketId: event.ticketId,
          ),
        ),
      );
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '归档工单失败');
      _connection.reportError(msg);
      emit(
        state.copyWith(
          actionOutcomeNonce: state.actionOutcomeNonce + 1,
          lastActionOutcome: TicketActionOutcome.failure(
            kind: TicketActionKind.archive,
            ticketId: event.ticketId,
            errorMessage: msg,
          ),
        ),
      );
    }
  }

  Future<void> _onUnarchiveRequested(
    TicketUnarchiveRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    try {
      await active.unarchiveTicket(ticketId: event.ticketId);
      await Future.wait([
        _board.refresh(active),
        if (state.openTicketId == event.ticketId)
          _reload(active, event.ticketId, emit),
      ]);
      _connection.clearError();
      emit(
        state.copyWith(
          actionOutcomeNonce: state.actionOutcomeNonce + 1,
          lastActionOutcome: TicketActionOutcome.success(
            kind: TicketActionKind.unarchive,
            ticketId: event.ticketId,
          ),
        ),
      );
    } catch (e) {
      final msg = formatHubError(e, fallbackPrefix: '取消归档失败');
      _connection.reportError(msg);
      emit(
        state.copyWith(
          actionOutcomeNonce: state.actionOutcomeNonce + 1,
          lastActionOutcome: TicketActionOutcome.failure(
            kind: TicketActionKind.unarchive,
            ticketId: event.ticketId,
            errorMessage: msg,
          ),
        ),
      );
    }
  }

  Future<void> _onCheckpointsRequested(
    TicketCheckpointsRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    _invalidateCheckpointDiffs();
    emit(
      state.copyWith(
        loadingCheckpoints: true,
        clearCheckpointsError: true,
        checkpointDiffs: const {},
        loadingCheckpointDiffIds: const {},
        checkpointDiffErrors: const {},
      ),
    );
    try {
      final snapshot = await active.checkpoints(event.ticketId);
      if (isClosed || !identical(_client, active)) return;
      if (state.openTicketId != event.ticketId) return;
      final nextState = state.copyWith(
        loadingCheckpoints: false,
        checkpoints: snapshot.checkpoints,
        checkpointsIsGitWorkspace: snapshot.isGitWorkspace,
        checkpointsHasUncommittedChanges: snapshot.hasUncommittedChanges,
        clearCheckpointsError: true,
      );
      _cacheSnapshot(
        event.ticketId,
        _TicketDetailSnapshot(
          messages: nextState.messages,
          inputs: nextState.inputs,
          activity: nextState.activity,
          assignee: nextState.assignee,
          trace: nextState.trace,
          deliverables: nextState.deliverables,
          why: nextState.why,
          checkpoints: nextState.checkpoints,
          checkpointsIsGitWorkspace: nextState.checkpointsIsGitWorkspace,
          checkpointsHasUncommittedChanges:
              nextState.checkpointsHasUncommittedChanges,
        ),
      );
      emit(nextState);
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      if (state.openTicketId != event.ticketId) return;
      emit(
        state.copyWith(
          loadingCheckpoints: false,
          checkpointsError: formatHubError(e, fallbackPrefix: '加载检查点失败'),
        ),
      );
    }
  }

  /// Rewinds [ticketId] to [checkpointId] (or the latest checkpoint when null)
  /// and returns the [TicketRewindResult] for inline caller feedback.
  Future<TicketRewindResult> rewindTicketNow({
    required String ticketId,
    String? checkpointId,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    if (state.rewinding) {
      throw const SuperAgentApiException(409, '正在回退检查点，请稍候');
    }
    final completer = Completer<TicketRewindResult>();
    add(
      TicketRewindRequested(
        ticketId: ticketId,
        checkpointId: checkpointId,
        completer: completer,
      ),
    );
    return completer.future;
  }

  /// Creates an isolated child branch ticket from [ticketId] (optionally at
  /// [checkpointId]) and returns the [TicketBranchResult].
  Future<TicketBranchResult> branchTicketNow({
    required String ticketId,
    String? checkpointId,
    String? name,
    String? prompt,
  }) async {
    final active = _client;
    if (active == null) {
      throw const SuperAgentApiException(503, '尚未连接到 Hub');
    }
    if (state.branching) {
      throw const SuperAgentApiException(409, '正在创建分支工单，请稍候');
    }
    final completer = Completer<TicketBranchResult>();
    add(
      TicketBranchRequested(
        ticketId: ticketId,
        checkpointId: checkpointId,
        name: name,
        prompt: prompt,
        completer: completer,
      ),
    );
    return completer.future;
  }

  Future<void> _onCheckpointDiffRequested(
    TicketCheckpointDiffRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    if (state.openTicketId != event.ticketId) return;
    if (!event.forceRefresh &&
        (state.checkpointDiffs.containsKey(event.checkpointId) ||
            state.loadingCheckpointDiffIds.contains(event.checkpointId))) {
      return;
    }
    final epoch = _checkpointDiffEpoch;
    final nextLoading = Set<String>.from(state.loadingCheckpointDiffIds)
      ..add(event.checkpointId);
    final nextErrors = Map<String, String>.from(state.checkpointDiffErrors)
      ..remove(event.checkpointId);
    emit(
      state.copyWith(
        loadingCheckpointDiffIds: nextLoading,
        checkpointDiffErrors: nextErrors,
      ),
    );
    try {
      final diff = await active.checkpointDiff(
        ticketId: event.ticketId,
        checkpointId: event.checkpointId,
      );
      if (isClosed ||
          !identical(_client, active) ||
          epoch != _checkpointDiffEpoch ||
          state.openTicketId != event.ticketId) {
        return;
      }
      final updatedDiffs = Map<String, TicketCheckpointDiff>.from(
        state.checkpointDiffs,
      )..[event.checkpointId] = diff;
      final updatedLoading = Set<String>.from(state.loadingCheckpointDiffIds)
        ..remove(event.checkpointId);
      final updatedErrors = Map<String, String>.from(state.checkpointDiffErrors)
        ..remove(event.checkpointId);
      emit(
        state.copyWith(
          checkpointDiffs: updatedDiffs,
          loadingCheckpointDiffIds: updatedLoading,
          checkpointDiffErrors: updatedErrors,
        ),
      );
    } catch (e) {
      if (isClosed ||
          !identical(_client, active) ||
          epoch != _checkpointDiffEpoch ||
          state.openTicketId != event.ticketId) {
        return;
      }
      final updatedLoading = Set<String>.from(state.loadingCheckpointDiffIds)
        ..remove(event.checkpointId);
      final updatedErrors = Map<String, String>.from(state.checkpointDiffErrors)
        ..[event.checkpointId] = formatHubError(e, fallbackPrefix: '加载变更预览失败');
      emit(
        state.copyWith(
          loadingCheckpointDiffIds: updatedLoading,
          checkpointDiffErrors: updatedErrors,
        ),
      );
    }
  }

  Future<void> _onRewindRequested(
    TicketRewindRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) {
      event.completer?.completeError(
        const SuperAgentApiException(503, '尚未连接到 Hub'),
      );
      return;
    }
    if (state.rewinding) {
      event.completer?.completeError(
        const SuperAgentApiException(409, '正在回退检查点，请稍候'),
      );
      return;
    }
    _invalidateCheckpointDiffs();
    emit(state.copyWith(rewinding: true, clearCheckpointsError: true));
    try {
      final result = await active.rewindTicket(
        ticketId: event.ticketId,
        checkpointId: event.checkpointId,
      );
      if (isClosed || !identical(_client, active)) {
        if (event.completer != null && !event.completer!.isCompleted) {
          event.completer!.complete(result);
        }
        return;
      }
      final snapshot = await active.checkpoints(event.ticketId);
      if (isClosed || !identical(_client, active)) {
        if (event.completer != null && !event.completer!.isCompleted) {
          event.completer!.complete(result);
        }
        return;
      }
      await Future.wait([
        _board.refresh(active),
        if (state.openTicketId == event.ticketId)
          _reload(active, event.ticketId, emit),
      ]);
      if (isClosed || !identical(_client, active)) {
        if (event.completer != null && !event.completer!.isCompleted) {
          event.completer!.complete(result);
        }
        return;
      }
      _invalidateCheckpointDiffs();
      _connection.clearError();
      if (state.openTicketId == event.ticketId) {
        final nextState = state.copyWith(
          rewinding: false,
          checkpoints: snapshot.checkpoints,
          checkpointsIsGitWorkspace: snapshot.isGitWorkspace,
          checkpointsHasUncommittedChanges: snapshot.hasUncommittedChanges,
          checkpointDiffs: const {},
          loadingCheckpointDiffIds: const {},
          checkpointDiffErrors: const {},
          actionOutcomeNonce: state.actionOutcomeNonce + 1,
          lastActionOutcome: TicketActionOutcome.success(
            kind: TicketActionKind.rewind,
            ticketId: event.ticketId,
          ),
        );
        _cacheSnapshot(
          event.ticketId,
          _TicketDetailSnapshot(
            messages: nextState.messages,
            inputs: nextState.inputs,
            activity: nextState.activity,
            assignee: nextState.assignee,
            trace: nextState.trace,
            deliverables: nextState.deliverables,
            why: nextState.why,
            checkpoints: nextState.checkpoints,
            checkpointsIsGitWorkspace: nextState.checkpointsIsGitWorkspace,
            checkpointsHasUncommittedChanges:
                nextState.checkpointsHasUncommittedChanges,
          ),
        );
        emit(nextState);
      } else {
        emit(
          state.copyWith(
            rewinding: false,
            actionOutcomeNonce: state.actionOutcomeNonce + 1,
            lastActionOutcome: TicketActionOutcome.success(
              kind: TicketActionKind.rewind,
              ticketId: event.ticketId,
            ),
          ),
        );
      }
      if (event.completer != null && !event.completer!.isCompleted) {
        event.completer!.complete(result);
      }
    } catch (e, st) {
      if (!isClosed && identical(_client, active)) {
        final msg = formatHubError(e, fallbackPrefix: '回退检查点失败');
        _connection.reportError(msg);
        emit(
          state.copyWith(
            rewinding: false,
            checkpointsError: state.openTicketId == event.ticketId ? msg : null,
            actionOutcomeNonce: state.actionOutcomeNonce + 1,
            lastActionOutcome: TicketActionOutcome.failure(
              kind: TicketActionKind.rewind,
              ticketId: event.ticketId,
              errorMessage: msg,
            ),
          ),
        );
      }
      if (event.completer != null && !event.completer!.isCompleted) {
        event.completer!.completeError(e, st);
      }
    }
  }

  Future<void> _onBranchRequested(
    TicketBranchRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) {
      event.completer?.completeError(
        const SuperAgentApiException(503, '尚未连接到 Hub'),
      );
      return;
    }
    if (state.branching) {
      event.completer?.completeError(
        const SuperAgentApiException(409, '正在创建分支工单，请稍候'),
      );
      return;
    }
    emit(state.copyWith(branching: true, clearCheckpointsError: true));
    try {
      final result = await active.branchTicket(
        ticketId: event.ticketId,
        checkpointId: event.checkpointId,
        name: event.name,
        prompt: event.prompt,
      );
      if (isClosed || !identical(_client, active)) {
        if (event.completer != null && !event.completer!.isCompleted) {
          event.completer!.complete(result);
        }
        return;
      }
      await _board.refresh(active);
      if (isClosed || !identical(_client, active)) {
        if (event.completer != null && !event.completer!.isCompleted) {
          event.completer!.complete(result);
        }
        return;
      }
      _connection.clearError();
      emit(
        state.copyWith(
          branching: false,
          actionOutcomeNonce: state.actionOutcomeNonce + 1,
          lastActionOutcome: TicketActionOutcome.success(
            kind: TicketActionKind.branch,
            ticketId: result.ticket.id,
          ),
        ),
      );
      if (event.completer != null && !event.completer!.isCompleted) {
        event.completer!.complete(result);
      }
    } catch (e, st) {
      if (!isClosed && identical(_client, active)) {
        final msg = formatHubError(e, fallbackPrefix: '创建分支工单失败');
        _connection.reportError(msg);
        emit(
          state.copyWith(
            branching: false,
            checkpointsError: state.openTicketId == event.ticketId ? msg : null,
            actionOutcomeNonce: state.actionOutcomeNonce + 1,
            lastActionOutcome: TicketActionOutcome.failure(
              kind: TicketActionKind.branch,
              ticketId: event.ticketId,
              errorMessage: msg,
            ),
          ),
        );
      }
      if (event.completer != null && !event.completer!.isCompleted) {
        event.completer!.completeError(e, st);
      }
    }
  }

  Future<void> _onFeedbackSubmitted(
    TicketFeedbackSubmitted event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    try {
      await active.addFeedback(
        ref: event.ref,
        label: event.label,
        note: event.note,
      );
      if (state.openTicketId == event.ref) {
        emit(
          state.copyWith(
            submittedFeedbackLabels: {
              ...state.submittedFeedbackLabels,
              event.label,
            },
            lastFeedbackLabel: event.label,
          ),
        );
      }
      _connection.clearError();
    } catch (e) {
      _reportError(e, '提交反馈失败');
    }
  }

  Future<void> _onRefreshRequested(
    TicketRefreshRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    try {
      await _reload(
        active,
        event.ticketId,
        emit,
        assigneeHint: event.assigneeHint,
      );
    } catch (e) {
      _reportError(e, '加载消息失败');
    }
  }

  Future<void> _onSynced(
    _TicketDetailSynced event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    if (state.loadingGlobalDeliverables) {
      _globalDeliverablesDirtyDuringFetch = true;
    }
    final shouldMarkStale =
        (state.globalDeliverablesLoaded ||
            state.globalDeliverables.isNotEmpty) &&
        !state.globalDeliverablesStale;
    final curatedEvicted = _evictCuratedDeliverableBodies();
    final hasCuratedLoading = state.loadingDeliverableBodyIds.any(
      (id) => id < 0,
    );
    final hasCuratedErrors = state.deliverableBodyErrors.keys.any(
      (id) => id < 0,
    );
    if (shouldMarkStale ||
        curatedEvicted ||
        hasCuratedLoading ||
        hasCuratedErrors) {
      emit(
        state.copyWith(
          globalDeliverablesStale: shouldMarkStale ? true : null,
          deliverableBodies: curatedEvicted
              ? _snapshotDeliverableBodies()
              : null,
          deliverableBodyAt: curatedEvicted
              ? _snapshotDeliverableBodyAt()
              : null,
          loadingDeliverableBodyIds: hasCuratedLoading
              ? state.loadingDeliverableBodyIds.where((id) => id >= 0).toSet()
              : null,
          deliverableBodyErrors: hasCuratedErrors
              ? Map<int, String>.fromEntries(
                  state.deliverableBodyErrors.entries.where((e) => e.key >= 0),
                )
              : null,
        ),
      );
    }
    final ticketId = state.openTicketId;
    if (ticketId == null) return;
    try {
      await _reload(active, ticketId, emit);
    } catch (e) {
      _reportError(e, '刷新工单失败');
    }
  }

  Future<List<TraceEntryView>> _fetchTraceNow(
    TicketRepository client,
    String ticketId,
    Emitter<TicketDetailState> emit,
  ) {
    final existing = _inFlightTraceFetches[ticketId];
    if (existing != null && identical(existing.client, client)) {
      return existing.future;
    }
    late final Future<List<TraceEntryView>> future;
    future = () async {
      final sinceSeq = _incrementalTraceSinceSeq(ticketId, state.trace);
      try {
        final fetched = await client.trace(ticketId, sinceSeq: sinceSeq);
        if (isClosed ||
            !identical(_client, client) ||
            state.openTicketId != ticketId) {
          return state.trace;
        }
        final nextTrace = sinceSeq != null
            ? upsertTraceList(state.trace, fetched)
            : upsertTraceList(const [], fetched, replace: true);
        final nextCursor = math.max(
          _traceCursors[ticketId] ?? 0,
          traceCursorFor(nextTrace),
        );
        _traceCursors[ticketId] = nextCursor;
        _traceLoadedTickets.add(ticketId);
        _traceStaleTickets.remove(ticketId);
        if (!identical(nextTrace, state.trace)) {
          final nextState = state.copyWith(trace: nextTrace);
          _cacheSnapshot(
            ticketId,
            _TicketDetailSnapshot(
              messages: nextState.messages,
              inputs: nextState.inputs,
              activity: nextState.activity,
              assignee: nextState.assignee,
              trace: nextState.trace,
              deliverables: nextState.deliverables,
              why: nextState.why,
              checkpoints: nextState.checkpoints,
              checkpointsIsGitWorkspace: nextState.checkpointsIsGitWorkspace,
              checkpointsHasUncommittedChanges:
                  nextState.checkpointsHasUncommittedChanges,
            ),
          );
          emit(nextState);
        }
        return nextTrace;
      } catch (_) {
        return state.trace;
      } finally {
        if (identical(_inFlightTraceFetches[ticketId]?.future, future)) {
          _inFlightTraceFetches.remove(ticketId);
        }
      }
    }();
    _inFlightTraceFetches[ticketId] = (client: client, future: future);
    return future;
  }

  Future<void> _onExecutionVisibilityChanged(
    TicketExecutionVisibilityChanged event,
    Emitter<TicketDetailState> emit,
  ) async {
    _executionVisible = event.visible;
    if (!event.visible) {
      _diagnosticsVisible = false;
      return;
    }
    final active = _client;
    final ticketId = state.openTicketId;
    if (active == null || ticketId == null) return;
    if (!_needsTraceFetch(ticketId)) return;
    final nextTrace = await _fetchTraceNow(active, ticketId, emit);
    if (isClosed || !identical(_client, active)) return;
    if (_diagnosticsVisible && state.openTicketId == ticketId) {
      final runArchiveAssignmentId = _findRunArchiveToFetch(
        nextTrace,
        state.runDetails,
      );
      if (runArchiveAssignmentId != null) {
        _fetchRunArchiveInBackground(active, ticketId, runArchiveAssignmentId);
      }
    }
  }

  Future<void> _onDiagnosticsVisibilityChanged(
    TicketDiagnosticsVisibilityChanged event,
    Emitter<TicketDetailState> emit,
  ) async {
    _diagnosticsVisible = event.visible;
    if (!event.visible) return;
    final active = _client;
    final ticketId = state.openTicketId;
    if (active == null || ticketId == null) return;
    var currentTrace = state.trace;
    if (_needsTraceFetch(ticketId)) {
      currentTrace = await _fetchTraceNow(active, ticketId, emit);
      if (isClosed ||
          !identical(_client, active) ||
          state.openTicketId != ticketId ||
          !_diagnosticsVisible) {
        return;
      }
    }
    final runArchiveAssignmentId = _findRunArchiveToFetch(
      currentTrace,
      state.runDetails,
    );
    if (runArchiveAssignmentId != null) {
      _fetchRunArchiveInBackground(active, ticketId, runArchiveAssignmentId);
    }
  }

  void _onReset(_TicketDetailReset event, Emitter<TicketDetailState> emit) {
    _invalidateRunArchiveFetches();
    _invalidateCheckpointDiffs();
    _board.setPinnedTicketId(null);
    _deliverableBodyEpoch++;
    _deliverableBodySeq.clear();
    _deliverableBodyInFlightAt.clear();
    _deliverableBodyCache.clear();
    _deliverableBodyAt.clear();
    _globalDeliverablesLimit = globalDeliverablesLimit;
    _globalDeliverablesFetchSeq++;
    _globalDeliverablesDirtyDuringFetch = false;
    _deliverableSearchDebounce?.cancel();
    _deliverableSearchDebounce = null;
    _deliverableSearchSeq++;
    _snapshotCache.clear();
    _inputsCursors.clear();
    _traceCursors.clear();
    _traceLoadedTickets.clear();
    _traceStaleTickets.clear();
    _inFlightTraceFetches.clear();
    emit(TicketDetailState(actionOutcomeNonce: state.actionOutcomeNonce));
  }

  /// Incremental pull while a ticket is open: appends new replies and run
  /// activity, and keeps the ticket's phase and assignee honest. A failed
  /// pull is transient noise — the health probe reports real outages.
  Future<void> _onPolled(
    TicketDetailPolled event,
    Emitter<TicketDetailState> emit,
  ) async {
    try {
      final active = _client;
      final ticketId = state.openTicketId;
      if (active == null || ticketId == null) return;
      try {
        int? firstRunningId;
        for (final a in state.activity) {
          if (a.isRunning) {
            firstRunningId = a.id;
            break;
          }
        }
        final pollActivityAfter = firstRunningId != null
            ? (firstRunningId - 1).clamp(0, firstRunningId)
            : (state.activity.isEmpty ? 0 : state.activity.last.id);
        final hasQueuedInputs =
            (state.ticket?.phase.isWorking ?? false) &&
            state.inputs.any(
              (i) => i.assignmentId == null && i.id.startsWith('input:'),
            );
        final needsFullInputs =
            hasQueuedInputs ||
            (state.inputs.isEmpty && !_inputsCursors.containsKey(ticketId));
        final stateInputCursor = inputCursorFor(state.inputs);
        final storedInputCursor = _inputsCursors[ticketId] ?? 0;
        final pollInputsAfter = stateInputCursor > storedInputCursor
            ? stateInputCursor
            : storedInputCursor;
        final snap = await active.updates(
          ref: ticketId,
          after: state.messages.isEmpty ? 0 : state.messages.last.id,
          activityAfter: pollActivityAfter,
          waitMs: 0,
          includeInputs: needsFullInputs,
          inputsAfter: needsFullInputs ? null : pollInputsAfter,
        );
        if (state.openTicketId != ticketId) return;
        final seenMsgIds = state.messages.map((m) => m.id).toSet();
        final messages = [
          ...state.messages,
          ...snap.messages.where((m) => !seenMsgIds.contains(m.id)),
        ];
        final activity = upsertActivityList(state.activity, snap.activity);
        final activityChanged = !identical(activity, state.activity);
        if (activityChanged) {
          _board.mergeActivities(ticketId, activity);
        }
        // The sidebar's phase badge comes from the tickets list; patch the open
        // ticket so it tracks the run instead of waiting for a full refresh.
        final phase = snap.phase;
        if (phase != null) {
          _board.patchPhase(
            ticketId,
            phase,
            snap.endedReason,
            archivedReason: snap.archivedReason,
            statusReason: snap.statusReason,
            clearStatusReason:
                phase != TicketPhase.personAnswer && snap.statusReason == null,
            retryAt: snap.retryAt,
          );
        }
        final phaseChanged =
            snap.phase != null && snap.phase != state.ticket?.phase;
        final statusReasonChanged =
            snap.statusReason != null &&
            snap.statusReason != state.ticket?.statusReason;
        var inputs = snap.inputs != null
            ? (needsFullInputs
                  ? List<TicketInput>.unmodifiable(snap.inputs!)
                  : upsertInputList(state.inputs, snap.inputs!))
            : state.inputs;
        if (snap.inputs != null) {
          var nextInputCursor = inputCursorFor(inputs);
          if (snap.inputsCursor != null &&
              snap.inputsCursor! > nextInputCursor) {
            nextInputCursor = snap.inputsCursor!;
          }
          if (nextInputCursor > storedInputCursor ||
              !_inputsCursors.containsKey(ticketId)) {
            _inputsCursors[ticketId] = nextInputCursor;
          }
        }
        var trace = state.trace;
        var checkpoints = state.checkpoints;
        var checkpointsIsGitWorkspace = state.checkpointsIsGitWorkspace;
        var checkpointsHasUncommittedChanges =
            state.checkpointsHasUncommittedChanges;
        String? runArchiveAssignmentId;
        final inputsAdvanced = snap.inputs != null && snap.inputs!.isNotEmpty;
        if (snap.messages.isNotEmpty ||
            activityChanged ||
            phaseChanged ||
            statusReasonChanged ||
            inputsAdvanced) {
          final shouldFetchTrace = _shouldFetchTrace;
          final traceSinceSeq = shouldFetchTrace
              ? _incrementalTraceSinceSeq(ticketId, state.trace)
              : null;
          if (!shouldFetchTrace) {
            _traceStaleTickets.add(ticketId);
          }
          try {
            List<TraceEntryView>? nextTrace;
            TicketCheckpointsSnapshot? nextCheckpoints;
            if (snap.inputs == null) {
              final refreshResults = await Future.wait<Object?>([
                active.messages(ticketId),
                shouldFetchTrace
                    ? active
                          .trace(ticketId, sinceSeq: traceSinceSeq)
                          .then<List<TraceEntryView>?>(
                            (v) => v,
                            onError: (_, _) => null,
                          )
                    : Future<List<TraceEntryView>?>.value(null),
                active
                    .checkpoints(ticketId)
                    .then<TicketCheckpointsSnapshot?>(
                      (v) => v,
                      onError: (_, _) => null,
                    ),
              ]);
              if (state.openTicketId != ticketId) return;
              final conv = refreshResults[0] as TicketConversation;
              inputs = conv.inputs;
              _inputsCursors[ticketId] = inputCursorFor(inputs);
              nextTrace = refreshResults[1] as List<TraceEntryView>?;
              nextCheckpoints = refreshResults[2] as TicketCheckpointsSnapshot?;
            } else {
              final refreshResults = await Future.wait<Object?>([
                shouldFetchTrace
                    ? active
                          .trace(ticketId, sinceSeq: traceSinceSeq)
                          .then<List<TraceEntryView>?>(
                            (v) => v,
                            onError: (_, _) => null,
                          )
                    : Future<List<TraceEntryView>?>.value(null),
                active
                    .checkpoints(ticketId)
                    .then<TicketCheckpointsSnapshot?>(
                      (v) => v,
                      onError: (_, _) => null,
                    ),
              ]);
              if (state.openTicketId != ticketId) return;
              nextTrace = refreshResults[0] as List<TraceEntryView>?;
              nextCheckpoints = refreshResults[1] as TicketCheckpointsSnapshot?;
            }
            if (nextTrace != null) {
              trace = traceSinceSeq != null
                  ? upsertTraceList(state.trace, nextTrace)
                  : upsertTraceList(const [], nextTrace, replace: true);
              _traceCursors[ticketId] = math.max(
                _traceCursors[ticketId] ?? 0,
                traceCursorFor(trace),
              );
              _traceLoadedTickets.add(ticketId);
              _traceStaleTickets.remove(ticketId);
              if (_diagnosticsVisible) {
                runArchiveAssignmentId = _findRunArchiveToFetch(
                  trace,
                  state.runDetails,
                );
              }
            }
            if (nextCheckpoints != null) {
              checkpoints = nextCheckpoints.checkpoints;
              checkpointsIsGitWorkspace = nextCheckpoints.isGitWorkspace;
              checkpointsHasUncommittedChanges =
                  nextCheckpoints.hasUncommittedChanges;
            }
          } catch (_) {}
        }
        final nextState = state.copyWith(
          messages: messages,
          inputs: inputs,
          activity: activity,
          assignee: snap.assignee,
          trace: trace,
          checkpoints: checkpoints,
          checkpointsIsGitWorkspace: checkpointsIsGitWorkspace,
          checkpointsHasUncommittedChanges: checkpointsHasUncommittedChanges,
        );
        _cacheSnapshot(
          ticketId,
          _TicketDetailSnapshot(
            messages: nextState.messages,
            inputs: nextState.inputs,
            activity: nextState.activity,
            assignee: nextState.assignee,
            trace: nextState.trace,
            deliverables: nextState.deliverables,
            why: nextState.why,
            checkpoints: nextState.checkpoints,
            checkpointsIsGitWorkspace: nextState.checkpointsIsGitWorkspace,
            checkpointsHasUncommittedChanges:
                nextState.checkpointsHasUncommittedChanges,
          ),
        );
        emit(nextState);
        if (runArchiveAssignmentId != null) {
          _fetchRunArchiveInBackground(
            active,
            ticketId,
            runArchiveAssignmentId,
          );
        }
      } catch (_) {}
    } finally {
      final done = event._done;
      if (done != null && !done.isCompleted) {
        done.complete();
      }
    }
  }

  Future<void> _onContextRequested(
    TicketContextRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    final mode = event.target == 'main' ? 'main' : 'ticket';
    final apiTarget = mode == 'main' ? 'main' : (state.openTicketId ?? 'main');
    final cachedTarget = state.contextSnapshotSlice.data?.target;
    final switchingTarget =
        state.contextTarget != mode ||
        (cachedTarget != null && cachedTarget != apiTarget);
    emit(
      state.copyWith(
        contextTarget: mode,
        contextSnapshotSlice: switchingTarget
            ? const AsyncDataSlice<SessionContextView?>(
                data: null,
                isLoading: true,
              )
            : state.contextSnapshotSlice.loading(),
      ),
    );
    try {
      final snap = await active.fetchContext(target: apiTarget);
      if (isClosed || !identical(_client, active)) return;
      if (mode == 'ticket' &&
          state.openTicketId != null &&
          apiTarget != state.openTicketId) {
        return;
      }
      emit(
        state.copyWith(
          contextSnapshotSlice: state.contextSnapshotSlice.loaded(snap),
        ),
      );
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      if (mode == 'ticket' &&
          state.openTicketId != null &&
          apiTarget != state.openTicketId) {
        return;
      }
      final msg = formatHubError(e, fallbackPrefix: '加载上下文失败');
      emit(
        state.copyWith(
          contextSnapshotSlice: state.contextSnapshotSlice.failed(msg),
        ),
      );
      _reportError(e, '加载上下文失败');
    }
  }

  Future<void> _onMainContextCompactRequested(
    TicketMainContextCompactRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    final gov = _connection.currentSession.repositories?.governance;
    if (active == null || gov == null || state.compactingContext) return;
    emit(state.copyWith(compactingContext: true));
    try {
      final compacted = await gov.compactMainSession(
        instructions: event.instructions,
      );
      if (isClosed || !identical(_client, active)) return;
      final snap = compacted ?? await active.fetchContext(target: 'main');
      if (isClosed || !identical(_client, active)) return;
      final stillMain =
          state.openTicketId == null || state.contextTarget == 'main';
      emit(
        state.copyWith(
          compactingContext: false,
          contextSnapshotSlice: stillMain
              ? state.contextSnapshotSlice.loaded(snap)
              : state.contextSnapshotSlice,
        ),
      );
      _connection.clearError();
    } catch (e) {
      if (isClosed || !identical(_client, active)) return;
      emit(state.copyWith(compactingContext: false));
      _reportError(e, '压缩主会话上下文失败');
    }
  }

  void _applyTodosUpdate(
    String ticketId,
    List<TicketTodoItem> todos,
    Emitter<TicketDetailState> emit, {
    required bool clearMutating,
  }) {
    final existing = _snapshotCache[ticketId];
    if (existing != null) {
      _cacheSnapshot(
        ticketId,
        _TicketDetailSnapshot(
          messages: existing.messages,
          inputs: existing.inputs,
          activity: existing.activity,
          assignee: existing.assignee,
          trace: existing.trace,
          deliverables: existing.deliverables,
          why: existing.why,
          checkpoints: existing.checkpoints,
          checkpointsIsGitWorkspace: existing.checkpointsIsGitWorkspace,
          checkpointsHasUncommittedChanges:
              existing.checkpointsHasUncommittedChanges,
          todos: todos,
          todosLoaded: true,
        ),
      );
    }
    final summary = _board.state.byId(ticketId);
    if (summary != null) {
      final openCount = todos.where((item) => !item.isCompleted).length;
      if (summary.openTodoCount != openCount ||
          summary.totalTodoCount != todos.length) {
        _board.upsertTickets([
          summary.copyWith(
            openTodoCount: openCount,
            totalTodoCount: todos.length,
          ),
        ]);
      }
    }
    if (state.openTicketId == ticketId) {
      emit(
        state.copyWith(
          todos: todos,
          todosLoaded: true,
          todosMutating: clearMutating ? false : null,
          clearTodosError: true,
        ),
      );
    }
  }

  Future<void> _onTodosRefreshRequested(
    TicketTodosRefreshRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    final refreshSeq = _nextTodosRefreshSeq(event.ticketId);
    final mutationSeqAtStart = _todosMutationSeq[event.ticketId] ?? 0;
    try {
      final snap = await active.todos(event.ticketId);
      if (isClosed ||
          !identical(_client, active) ||
          _todosRefreshSeq[event.ticketId] != refreshSeq ||
          (_todosMutationSeq[event.ticketId] ?? 0) != mutationSeqAtStart) {
        return;
      }
      _applyTodosUpdate(event.ticketId, snap.todos, emit, clearMutating: false);
    } catch (_) {
      // Non-fatal background refresh error.
    }
  }

  Future<void> _onTodoCreateRequested(
    TicketTodoCreateRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    final trimmed = event.content.trim();
    if (active == null || trimmed.isEmpty) return;
    final mutationSeq = _nextTodosMutationSeq(event.ticketId);
    _nextTodosRefreshSeq(event.ticketId);
    if (state.openTicketId == event.ticketId) {
      emit(state.copyWith(todosMutating: true, clearTodosError: true));
    }
    try {
      final res = await active.createTodo(
        ticketId: event.ticketId,
        content: trimmed,
        status: event.status,
      );
      if (isClosed ||
          !identical(_client, active) ||
          _todosMutationSeq[event.ticketId] != mutationSeq) {
        return;
      }
      _nextTodosRefreshSeq(event.ticketId);
      _applyTodosUpdate(event.ticketId, res.todos, emit, clearMutating: true);
    } catch (e) {
      if (isClosed ||
          !identical(_client, active) ||
          _todosMutationSeq[event.ticketId] != mutationSeq) {
        return;
      }
      final msg = formatHubError(e, fallbackPrefix: '添加待办失败');
      if (state.openTicketId == event.ticketId) {
        emit(state.copyWith(todosMutating: false, todosError: msg));
      }
      _connection.reportError(msg);
    }
  }

  Future<void> _onTodoUpdateRequested(
    TicketTodoUpdateRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    final mutationSeq = _nextTodosMutationSeq(event.ticketId);
    _nextTodosRefreshSeq(event.ticketId);
    if (state.openTicketId == event.ticketId) {
      emit(state.copyWith(todosMutating: true, clearTodosError: true));
    }
    try {
      final res = await active.updateTodo(
        ticketId: event.ticketId,
        id: event.id,
        content: event.content,
        status: event.status,
      );
      if (isClosed ||
          !identical(_client, active) ||
          _todosMutationSeq[event.ticketId] != mutationSeq) {
        return;
      }
      _nextTodosRefreshSeq(event.ticketId);
      _applyTodosUpdate(event.ticketId, res.todos, emit, clearMutating: true);
    } catch (e) {
      if (isClosed ||
          !identical(_client, active) ||
          _todosMutationSeq[event.ticketId] != mutationSeq) {
        return;
      }
      final msg = formatHubError(e, fallbackPrefix: '更新待办失败');
      if (state.openTicketId == event.ticketId) {
        emit(state.copyWith(todosMutating: false, todosError: msg));
      }
      _connection.reportError(msg);
    }
  }

  Future<void> _onTodoToggleRequested(
    TicketTodoToggleRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    final mutationSeq = _nextTodosMutationSeq(event.ticketId);
    _nextTodosRefreshSeq(event.ticketId);
    if (state.openTicketId == event.ticketId) {
      emit(state.copyWith(todosMutating: true, clearTodosError: true));
    }
    try {
      final res = await active.toggleTodo(
        ticketId: event.ticketId,
        id: event.id,
      );
      if (isClosed ||
          !identical(_client, active) ||
          _todosMutationSeq[event.ticketId] != mutationSeq) {
        return;
      }
      _nextTodosRefreshSeq(event.ticketId);
      _applyTodosUpdate(event.ticketId, res.todos, emit, clearMutating: true);
    } catch (e) {
      if (isClosed ||
          !identical(_client, active) ||
          _todosMutationSeq[event.ticketId] != mutationSeq) {
        return;
      }
      final msg = formatHubError(e, fallbackPrefix: '切换待办状态失败');
      if (state.openTicketId == event.ticketId) {
        emit(state.copyWith(todosMutating: false, todosError: msg));
      }
      _connection.reportError(msg);
    }
  }

  Future<void> _onTodoDeleteRequested(
    TicketTodoDeleteRequested event,
    Emitter<TicketDetailState> emit,
  ) async {
    final active = _client;
    if (active == null) return;
    final mutationSeq = _nextTodosMutationSeq(event.ticketId);
    _nextTodosRefreshSeq(event.ticketId);
    if (state.openTicketId == event.ticketId) {
      emit(state.copyWith(todosMutating: true, clearTodosError: true));
    }
    try {
      final todos = await active.deleteTodo(
        ticketId: event.ticketId,
        id: event.id,
      );
      if (isClosed ||
          !identical(_client, active) ||
          _todosMutationSeq[event.ticketId] != mutationSeq) {
        return;
      }
      _nextTodosRefreshSeq(event.ticketId);
      _applyTodosUpdate(event.ticketId, todos, emit, clearMutating: true);
    } catch (e) {
      if (isClosed ||
          !identical(_client, active) ||
          _todosMutationSeq[event.ticketId] != mutationSeq) {
        return;
      }
      final msg = formatHubError(e, fallbackPrefix: '删除待办失败');
      if (state.openTicketId == event.ticketId) {
        emit(state.copyWith(todosMutating: false, todosError: msg));
      }
      _connection.reportError(msg);
    }
  }

  @override
  Future<void> close() async {
    _deliverableSearchDebounce?.cancel();
    _deliverableSearchDebounce = null;
    _board.setPinnedTicketId(null);
    _snapshotCache.clear();
    _todosRefreshSeq.clear();
    _todosMutationSeq.clear();
    _inputsCursors.clear();
    _traceCursors.clear();
    _traceLoadedTickets.clear();
    _traceStaleTickets.clear();
    await _sync.dispose();
    await _boardSub.cancel();
    return super.close();
  }
}

class _TicketDetailSnapshot {
  final List<TicketMessage> messages;
  final List<TicketInput> inputs;
  final List<TicketActivity> activity;
  final Map<String, dynamic>? assignee;
  final List<TraceEntryView> trace;
  final List<DeliverableView> deliverables;
  final WhyExplanation? why;
  final List<TicketCheckpointView> checkpoints;
  final bool checkpointsIsGitWorkspace;
  final bool checkpointsHasUncommittedChanges;
  final List<TicketTodoItem> todos;
  final bool todosLoaded;

  const _TicketDetailSnapshot({
    required this.messages,
    required this.inputs,
    required this.activity,
    required this.assignee,
    required this.trace,
    required this.deliverables,
    required this.why,
    this.checkpoints = const [],
    this.checkpointsIsGitWorkspace = true,
    this.checkpointsHasUncommittedChanges = false,
    this.todos = const [],
    this.todosLoaded = false,
  });
}
