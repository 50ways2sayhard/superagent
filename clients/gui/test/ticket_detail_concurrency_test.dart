import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

/// Deterministic rendezvous barrier: every caller blocks until [expected]
/// distinct operations have entered concurrently.
class _ConcurrencyBarrier {
  final int expected;
  final Set<String> arrived = <String>{};
  final Completer<void> _release = Completer<void>();

  _ConcurrencyBarrier(this.expected);

  Future<void> get done => _release.future.timeout(
    const Duration(seconds: 3),
    onTimeout: () => throw TimeoutException(
      'Expected $expected concurrent operations, only saw: $arrived',
    ),
  );

  Future<void> arrive(String label) {
    arrived.add(label);
    if (arrived.length >= expected && !_release.isCompleted) {
      _release.complete();
    }
    return done;
  }
}

class _TicketDetailTestTransport extends FakeTransport {
  _ConcurrencyBarrier? syncBarrier;
  _ConcurrencyBarrier? mutationRefreshBarrier;
  bool omitInputsOnUpdates = false;
  bool lastUpdatesIncludeInputs = false;
  bool lastUpdatesIncludeMessages = true;
  int? lastUpdatesInputsAfter;
  int updatesCallCount = 0;
  final List<({String ref, int after, int? inputsAfter, bool includeInputs})>
  updatesCalls = [];

  Completer<TraceEntryView>? runArchiveGate;
  Future<TraceEntryView> Function(String assignmentId)? onRunArchive;
  Completer<void>? traceStarted;
  Completer<void>? traceGate;
  int traceCallCount = 0;
  Completer<void>? ticketsByIdsStarted;
  Completer<void>? ticketsByIdsGate;
  final List<String> runArchiveCalls = [];
  int messagesCallCount = 0;
  bool failNextMessages = false;

  @override
  Future<List<TicketSummary>> tickets({
    bool includeArchived = false,
    List<String>? ticketIds,
  }) async {
    if (mutationRefreshBarrier != null) {
      await mutationRefreshBarrier!.arrive('tickets');
    }
    if (ticketIds != null && ticketsByIdsGate != null) {
      if (ticketsByIdsStarted != null && !ticketsByIdsStarted!.isCompleted) {
        ticketsByIdsStarted!.complete();
      }
      await ticketsByIdsGate!.future;
    }
    return super.tickets(
      includeArchived: includeArchived,
      ticketIds: ticketIds,
    );
  }

  @override
  Future<List<DeliverableView>> deliverables({
    String? ticketId,
    int? planId,
    String? project,
    String? query,
    int? limit,
    bool? includeBody,
    int? reportId,
  }) async {
    if (ticketId == null && reportId == null && syncBarrier != null) {
      await syncBarrier!.arrive('global_deliverables');
    }
    return super.deliverables(
      ticketId: ticketId,
      planId: planId,
      project: project,
      query: query,
      limit: limit,
      includeBody: includeBody,
      reportId: reportId,
    );
  }

  @override
  Future<TicketConversation> messages(String ticketId) async {
    messagesCallCount++;
    if (failNextMessages) {
      failNextMessages = false;
      throw Exception('transient messages failure');
    }
    if (syncBarrier != null) {
      await syncBarrier!.arrive('reload_messages');
    }
    if (mutationRefreshBarrier != null) {
      await mutationRefreshBarrier!.arrive('reload_messages');
    }
    return super.messages(ticketId);
  }

  @override
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  }) async {
    updatesCallCount++;
    lastUpdatesIncludeInputs = includeInputs;
    lastUpdatesIncludeMessages = includeMessages;
    lastUpdatesInputsAfter = inputsAfter;
    updatesCalls.add((
      ref: ref,
      after: after,
      inputsAfter: inputsAfter,
      includeInputs: includeInputs,
    ));
    final snap = await super.updates(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      waitMs: waitMs,
      includeInputs: omitInputsOnUpdates ? false : includeInputs,
      includeMessages: includeMessages,
      inputsAfter: omitInputsOnUpdates ? null : inputsAfter,
    );
    return snap;
  }

  @override
  Future<List<TraceEntryView>> trace(String ticketId, {int? sinceSeq}) async {
    traceCallCount++;
    final gate = traceGate;
    if (gate != null) {
      if (traceStarted != null && !traceStarted!.isCompleted) {
        traceStarted!.complete();
      }
      await gate.future;
    }
    return super.trace(ticketId, sinceSeq: sinceSeq);
  }

  @override
  Future<TraceEntryView> runArchive(String assignmentId) async {
    runArchiveCalls.add(assignmentId);
    final handler = onRunArchive;
    if (handler != null) {
      return handler(assignmentId);
    }
    final gate = runArchiveGate;
    if (gate != null) {
      return gate.future;
    }
    return super.runArchive(assignmentId);
  }
}

Future<({ConnectionBloc conn, TicketBoardCubit board, TicketDetailBloc detail})>
_setupConnected(_TicketDetailTestTransport transport) async {
  final conn = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => transport,
  );
  final board = TicketBoardCubit(connection: conn);
  final detail = TicketDetailBloc(connection: conn, board: board);
  addTearDown(() {
    detail.close();
    board.close();
    conn.close();
  });

  conn.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:7788',
      token: 'tok-alice',
    ),
  );
  await conn.stream.firstWhere((s) => s.phase == HubConnectionPhase.connected);
  return (conn: conn, board: board, detail: detail);
}

void main() {
  group('TicketDetailBloc initial load and cursored input polling', () {
    test('_loadTicket reads assignee from messages() without issuing a parallel updates() call', () async {
      final transport = _TicketDetailTestTransport();
      final (:conn, :board, :detail) = await _setupConnected(transport);

      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );

      expect(transport.messagesCallCount, 1);
      expect(transport.updatesCallCount, 0);
      expect(detail.state.assignee, const {
        'agent': 'claude_code',
        'profile': 'claude',
      });
    });

    test('_onPolled sends advancing inputsAfter instead of includeInputs and merges new inputs without re-fetching prior images', () async {
      final transport = _TicketDetailTestTransport();
      const originImage = ImageAttachmentView(
        data: 'AAAA_BASE64_IMAGE_PAYLOAD',
        mimeType: 'image/png',
        bytes: 1024,
      );
      transport.ticketInputs['T-101'] = const [
        TicketInput(
          id: 'trigger:gui:instruct:r-1',
          source: 'gui',
          author: 'alice',
          text: 'initial prompt with screenshot',
          images: [originImage],
          at: 1000,
        ),
        TicketInput(
          id: 'input:10',
          source: 'gui',
          author: 'alice',
          text: 'first follow-up with image',
          images: [originImage],
          at: 2000,
        ),
      ];
      final (:conn, :board, :detail) = await _setupConnected(transport);

      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );

      final baselineMessagesCalls = transport.messagesCallCount;
      expect(baselineMessagesCalls, 1);
      expect(transport.updatesCallCount, 0);

      // Idle poll: should send inputsAfter: 10, includeInputs: false, and receive 0 inputs.
      final idleDone = Completer<void>();
      detail.add(TicketDetailPolled(idleDone));
      await idleDone.future;

      expect(transport.lastUpdatesIncludeInputs, isFalse);
      expect(transport.lastUpdatesInputsAfter, 10);
      expect(transport.messagesCallCount, baselineMessagesCalls);
      expect(detail.state.inputs, hasLength(2));
      expect(detail.state.inputs.first.images, hasLength(1));

      // Append a new agent message and a new follow-up input (input:12), then poll.
      transport.ticketMessages['T-101'] = [
        ...(transport.ticketMessages['T-101'] ?? const []),
        const TicketMessage(id: 99, body: 'incremental reply', at: 5000),
      ];
      transport.ticketInputs['T-101'] = [
        ...(transport.ticketInputs['T-101'] ?? const []),
        const TicketInput(
          id: 'input:12',
          source: 'cli',
          author: 'alice',
          text: 'follow-up from cli',
          at: 4999,
        ),
      ];

      final done = Completer<void>();
      detail.add(TicketDetailPolled(done));
      await done.future;

      expect(transport.lastUpdatesIncludeInputs, isFalse);
      expect(transport.lastUpdatesInputsAfter, 10);
      expect(transport.messagesCallCount, baselineMessagesCalls);
      expect(
        detail.state.messages.any((m) => m.body == 'incremental reply'),
        isTrue,
      );
      expect(detail.state.inputs, hasLength(3));
      expect(
        detail.state.inputs.any((i) => i.text == 'follow-up from cli'),
        isTrue,
      );
      expect(detail.state.inputs.first.images, hasLength(1));

      // Next poll must advance inputsAfter to 12.
      final nextDone = Completer<void>();
      detail.add(TicketDetailPolled(nextDone));
      await nextDone.future;
      expect(transport.lastUpdatesInputsAfter, 12);
    });

    test('_onPolled falls back to messages() when older Hub omits inputs from updates()', () async {
      final transport = _TicketDetailTestTransport()
        ..omitInputsOnUpdates = true;
      final (:conn, :board, :detail) = await _setupConnected(transport);

      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );

      final baselineMessagesCalls = transport.messagesCallCount;

      transport.ticketMessages['T-101'] = [
        ...(transport.ticketMessages['T-101'] ?? const []),
        const TicketMessage(id: 100, body: 'fallback reply', at: 5100),
      ];
      transport.ticketInputs['T-101'] = [
        ...(transport.ticketInputs['T-101'] ?? const []),
        const TicketInput(
          id: 'input:25',
          source: 'cli',
          author: 'alice',
          text: 'fallback input',
          at: 5099,
        ),
      ];

      final done = Completer<void>();
      detail.add(TicketDetailPolled(done));
      await done.future;

      expect(transport.lastUpdatesIncludeInputs, isFalse);
      expect(transport.lastUpdatesInputsAfter, isNotNull);
      expect(transport.messagesCallCount, baselineMessagesCalls + 1);
      expect(
        detail.state.inputs.any((i) => i.text == 'fallback input'),
        isTrue,
      );
    });

    test('_onPolled sends includeInputs: true (not inputsAfter: 0) after initial _loadTicket() failure to recover origin prompt, then resumes incremental inputsAfter', () async {
      final transport = _TicketDetailTestTransport()..failNextMessages = true;
      transport.ticketInputs['T-101'] = const [
        TicketInput(
          id: 'trigger:gui:instruct:r-origin',
          source: 'gui',
          author: 'alice',
          text: 'original user prompt',
          at: 1000,
        ),
      ];
      final (:conn, :board, :detail) = await _setupConnected(transport);

      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );
      expect(detail.state.inputs, isEmpty);

      // First poll after failed load must request full inputs (includeInputs: true, inputsAfter: null)
      // so the origin trigger is not permanently hidden.
      final firstPoll = Completer<void>();
      detail.add(TicketDetailPolled(firstPoll));
      await firstPoll.future;

      expect(transport.lastUpdatesIncludeInputs, isTrue);
      expect(transport.lastUpdatesInputsAfter, isNull);
      expect(detail.state.inputs, hasLength(1));
      expect(detail.state.inputs.single.id, 'trigger:gui:instruct:r-origin');
      expect(detail.state.inputs.single.text, 'original user prompt');

      // Subsequent poll must resume incremental inputsAfter: 0 instead of includeInputs: true.
      final secondPoll = Completer<void>();
      detail.add(TicketDetailPolled(secondPoll));
      await secondPoll.future;

      expect(transport.lastUpdatesIncludeInputs, isFalse);
      expect(transport.lastUpdatesInputsAfter, 0);
    });

    test('evicting cached ticket snapshot also evicts its _inputsCursors entry', () async {
      final transport = _TicketDetailTestTransport();
      final (:conn, :board, :detail) = await _setupConnected(transport);

      // Open 31 distinct tickets so T-evict-0 is evicted from the 30-entry LRU cache.
      for (var i = 0; i <= 30; i++) {
        final id = 'T-evict-$i';
        transport.ticketInputs[id] = [
          TicketInput(
            id: 'input:${100 + i}',
            source: 'gui',
            author: 'alice',
            text: 'input $i',
            at: 1000 + i,
          ),
        ];
        detail.add(TicketPanelOpened(id));
        await detail.stream.firstWhere(
          (s) => s.openTicketId == id && !s.isLoading,
        );
      }

      // Reopen evicted T-evict-0 with a failing initial load; because both its
      // snapshot and its _inputsCursors entry were evicted, the recovery poll
      // must request includeInputs: true (inputsAfter: null).
      transport.failNextMessages = true;
      detail.add(const TicketPanelOpened('T-evict-0'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-evict-0' && !s.isLoading,
      );
      expect(detail.state.inputs, isEmpty);

      final pollDone = Completer<void>();
      detail.add(TicketDetailPolled(pollDone));
      await pollDone.future;

      expect(transport.lastUpdatesIncludeInputs, isTrue);
      expect(transport.lastUpdatesInputsAfter, isNull);
    });
  });

  group('TicketDetailBloc concurrency & parallelization', () {
    test('_onSynced does not call global deliverables() on Hub connect or reconnect', () async {
      final transport = _TicketDetailTestTransport();
      final (:conn, :board, :detail) = await _setupConnected(transport);

      // Initial connect with no open ticket sends zero deliverables calls.
      expect(transport.deliverablesCalls, isEmpty);

      // Reconnect / refresh with no open ticket also sends zero deliverables calls.
      conn.add(const ConnectionRefreshed());
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(transport.deliverablesCalls, isEmpty);

      // Opening a ticket loads only per-ticket deliverables.
      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );
      expect(
        transport.deliverablesCalls.where((c) => c.ticketId == null),
        isEmpty,
      );
      expect(
        transport.deliverablesCalls.where((c) => c.ticketId == 'T-101'),
        isNotEmpty,
      );

      // Reconnect / refresh while a ticket is open reloads the ticket without global deliverables().
      transport.deliverablesCalls.clear();
      final prevMessagesCount = transport.messagesCallCount;
      conn.add(const ConnectionRefreshed());
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(transport.messagesCallCount, greaterThan(prevMessagesCount));
      expect(
        transport.deliverablesCalls.where((c) => c.ticketId == null),
        isEmpty,
      );
      expect(
        transport.deliverablesCalls.where((c) => c.ticketId == 'T-101'),
        isNotEmpty,
      );
    });

    final mutationCases = <({String name, TicketDetailEvent event})>[
      (
        name: 'stop',
        event: const TicketStopRequested(ticketId: 'T-101', reason: 'test'),
      ),
      (name: 'retry', event: const TicketRetryRequested(ticketId: 'T-101')),
      (
        name: 'close',
        event: const TicketCloseRequested(ticketId: 'T-101', reason: 'done'),
      ),
      (
        name: 'archive',
        event: const TicketArchiveRequested(ticketId: 'T-101', reason: 'done'),
      ),
      (
        name: 'unarchive',
        event: const TicketUnarchiveRequested(ticketId: 'T-101'),
      ),
    ];

    for (final c in mutationCases) {
      test(
        '${c.name} runs _board.refresh() and _reload() concurrently',
        () async {
          final transport = _TicketDetailTestTransport();
          final (:conn, :board, :detail) = await _setupConnected(transport);

          detail.add(const TicketPanelOpened('T-101'));
          await detail.stream.firstWhere(
            (s) => s.openTicketId == 'T-101' && !s.isLoading,
          );

          if (c.name == 'unarchive') {
            await transport.archiveTicket(ticketId: 'T-101');
          }

          final barrier = _ConcurrencyBarrier(2);
          transport.mutationRefreshBarrier = barrier;

          detail.add(c.event);

          await barrier.done;
          expect(
            barrier.arrived,
            containsAll(<String>['tickets', 'reload_messages']),
          );
          transport.mutationRefreshBarrier = null;
        },
      );
    }
  });

  group('TicketDetailBloc non-blocking runArchive', () {
    test('_reload emits primary ticket state before runArchive resolves, then updates runDetails', () async {
      final gate = Completer<TraceEntryView>();
      final transport = _TicketDetailTestTransport()..runArchiveGate = gate;
      transport.ticketTraces['T-101'] = const [
        TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'assignment.ended',
          assignmentId: 'A-reload-1',
          data: {'status': 'ready'},
        ),
      ];
      final (:conn, :board, :detail) = await _setupConnected(transport);

      detail.add(const TicketExecutionVisibilityChanged(true));
      detail.add(const TicketDiagnosticsVisibilityChanged(true));
      detail.add(const TicketPanelOpened('T-101'));
      final loadedState = await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );

      // Primary state emitted while runArchive is still pending.
      expect(gate.isCompleted, isFalse);
      expect(loadedState.messages, isNotEmpty);
      expect(loadedState.runDetails.containsKey('A-reload-1'), isFalse);

      // Resolve runArchive and verify runDetails updates asynchronously.
      const detailEntry = TraceEntryView(
        seq: 1,
        at: 1000,
        kind: 'assignment.ended',
        assignmentId: 'A-reload-1',
        data: {'status': 'ready', 'summary': 'done'},
      );
      gate.complete(detailEntry);

      final updatedState = await detail.stream.firstWhere(
        (s) => s.runDetails.containsKey('A-reload-1'),
      );
      expect(updatedState.runDetails['A-reload-1'], detailEntry);
    });

    test('_onPolled emits updated ticket state before runArchive resolves, then updates runDetails', () async {
      final transport = _TicketDetailTestTransport();
      final (:conn, :board, :detail) = await _setupConnected(transport);

      detail.add(const TicketExecutionVisibilityChanged(true));
      detail.add(const TicketDiagnosticsVisibilityChanged(true));
      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );

      final gate = Completer<TraceEntryView>();
      transport.runArchiveGate = gate;
      transport.ticketMessages['T-101'] = [
        ...(transport.ticketMessages['T-101'] ?? const []),
        const TicketMessage(id: 201, body: 'polled msg', at: 6000),
      ];
      transport.ticketTraces['T-101'] = const [
        TraceEntryView(
          seq: 3,
          at: 6000,
          kind: 'assignment.started',
          assignmentId: 'A-poll-1',
          data: {},
        ),
      ];

      final pollDone = Completer<void>();
      detail.add(TicketDetailPolled(pollDone));
      await pollDone.future;

      // Poll completed and emitted new messages before runArchive resolved.
      expect(gate.isCompleted, isFalse);
      expect(detail.state.messages.any((m) => m.body == 'polled msg'), isTrue);
      expect(detail.state.runDetails.containsKey('A-poll-1'), isFalse);

      const detailEntry = TraceEntryView(
        seq: 3,
        at: 6000,
        kind: 'assignment.started',
        assignmentId: 'A-poll-1',
        running: true,
        data: {},
      );
      gate.complete(detailEntry);

      final updatedState = await detail.stream.firstWhere(
        (s) => s.runDetails.containsKey('A-poll-1'),
      );
      expect(updatedState.runDetails['A-poll-1'], detailEntry);
    });

    test('stale runArchive completion after switching tickets does not overwrite new ticket runDetails', () async {
      final gate = Completer<TraceEntryView>();
      final transport = _TicketDetailTestTransport()..runArchiveGate = gate;
      transport.ticketTraces['T-101'] = const [
        TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'assignment.ended',
          assignmentId: 'A-stale-1',
          data: {},
        ),
      ];
      final (:conn, :board, :detail) = await _setupConnected(transport);

      detail.add(const TicketExecutionVisibilityChanged(true));
      detail.add(const TicketDiagnosticsVisibilityChanged(true));
      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );

      // Switch to T-102 before T-101's runArchive resolves.
      transport.runArchiveGate = null;
      detail.add(const TicketPanelOpened('T-102'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-102' && !s.isLoading,
      );

      // Complete T-101's stale runArchive and let microtasks drain.
      gate.complete(
        const TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'assignment.ended',
          assignmentId: 'A-stale-1',
          data: {},
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(detail.state.openTicketId, 'T-102');
      expect(detail.state.runDetails.containsKey('A-stale-1'), isFalse);
    });

    test('out-of-order background runArchive preserves newer ended response over slower started response', () async {
      final startedGate = Completer<TraceEntryView>();
      final endedGate = Completer<TraceEntryView>();
      final gates = [startedGate, endedGate];
      var callIdx = 0;

      final transport = _TicketDetailTestTransport()
        ..onRunArchive = (_) => gates[callIdx++].future;
      transport.ticketTraces['T-101'] = const [
        TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'assignment.started',
          assignmentId: 'A-race-1',
          data: {},
        ),
      ];
      final (:conn, :board, :detail) = await _setupConnected(transport);

      detail.add(const TicketExecutionVisibilityChanged(true));
      detail.add(const TicketDiagnosticsVisibilityChanged(true));
      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );
      expect(transport.runArchiveCalls, ['A-race-1']);

      // Poll observes assignment.ended and kicks off a second runArchive fetch.
      transport.ticketTraces['T-101'] = const [
        TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'assignment.started',
          assignmentId: 'A-race-1',
          data: {},
        ),
        TraceEntryView(
          seq: 2,
          at: 2000,
          kind: 'assignment.ended',
          assignmentId: 'A-race-1',
          data: {'status': 'ready'},
        ),
      ];
      transport.ticketMessages['T-101'] = [
        ...(transport.ticketMessages['T-101'] ?? const []),
        const TicketMessage(id: 301, body: 'done', at: 2000),
      ];
      final pollDone = Completer<void>();
      detail.add(TicketDetailPolled(pollDone));
      await pollDone.future;
      expect(transport.runArchiveCalls, ['A-race-1', 'A-race-1']);

      // Faster ended response lands first.
      const endedEntry = TraceEntryView(
        seq: 2,
        at: 2000,
        kind: 'assignment.ended',
        assignmentId: 'A-race-1',
        running: false,
        data: {'status': 'ready', 'summary': 'final'},
      );
      endedGate.complete(endedEntry);
      await detail.stream.firstWhere(
        (s) => s.runDetails['A-race-1'] == endedEntry,
      );

      // Slower started response arrives afterwards and must be ignored.
      startedGate.complete(
        const TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'assignment.started',
          assignmentId: 'A-race-1',
          running: true,
          data: {'status': 'running'},
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(detail.state.runDetails['A-race-1'], endedEntry);
    });

    test('ticket re-entry (T-101 -> T-102 -> T-101) ignores pre-switch runArchive response', () async {
      final firstGate = Completer<TraceEntryView>();
      final secondGate = Completer<TraceEntryView>();
      final secondStarted = Completer<void>();
      final gates = [firstGate, secondGate];
      var callIdx = 0;

      final transport = _TicketDetailTestTransport()
        ..onRunArchive = (id) {
          final idx = callIdx++;
          if (idx == 1 && !secondStarted.isCompleted) {
            secondStarted.complete();
          }
          return gates[idx].future;
        };
      transport.ticketTraces['T-101'] = const [
        TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'assignment.ended',
          assignmentId: 'A-reenter-1',
          data: {},
        ),
      ];
      transport.ticketTraces['T-102'] = const [];
      final (:conn, :board, :detail) = await _setupConnected(transport);

      detail.add(const TicketExecutionVisibilityChanged(true));
      detail.add(const TicketDiagnosticsVisibilityChanged(true));
      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );

      detail.add(const TicketPanelOpened('T-102'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-102' && !s.isLoading,
      );

      detail.add(const TicketPanelOpened('T-101'));
      await secondStarted.future.timeout(const Duration(seconds: 3));
      expect(transport.runArchiveCalls, ['A-reenter-1', 'A-reenter-1']);

      const freshEntry = TraceEntryView(
        seq: 1,
        at: 2000,
        kind: 'assignment.ended',
        assignmentId: 'A-reenter-1',
        data: {'gen': 'fresh'},
      );
      secondGate.complete(freshEntry);
      await detail.stream.firstWhere(
        (s) => s.runDetails['A-reenter-1'] == freshEntry,
      );

      // Stale pre-switch fetch resolves last and must not overwrite freshEntry.
      firstGate.complete(
        const TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'assignment.ended',
          assignmentId: 'A-reenter-1',
          data: {'gen': 'stale'},
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(detail.state.openTicketId, 'T-101');
      expect(detail.state.runDetails['A-reenter-1'], freshEntry);
    });

    test('manual TicketRunDetailRequested supersedes earlier in-flight background runArchive', () async {
      final bgGate = Completer<TraceEntryView>();
      final manualGate = Completer<TraceEntryView>();
      final gates = [bgGate, manualGate];
      var callIdx = 0;

      final transport = _TicketDetailTestTransport()
        ..onRunArchive = (_) => gates[callIdx++].future;
      transport.ticketTraces['T-101'] = const [
        TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'assignment.ended',
          assignmentId: 'A-manual-1',
          data: {},
        ),
      ];
      final (:conn, :board, :detail) = await _setupConnected(transport);

      detail.add(const TicketExecutionVisibilityChanged(true));
      detail.add(const TicketDiagnosticsVisibilityChanged(true));
      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );
      expect(transport.runArchiveCalls, ['A-manual-1']);

      detail.add(const TicketRunDetailRequested('A-manual-1'));
      await detail.stream.firstWhere(
        (s) => s.loadingRunIds.contains('A-manual-1'),
      );
      expect(transport.runArchiveCalls, ['A-manual-1', 'A-manual-1']);

      const manualEntry = TraceEntryView(
        seq: 1,
        at: 3000,
        kind: 'assignment.ended',
        assignmentId: 'A-manual-1',
        data: {'source': 'manual'},
      );
      manualGate.complete(manualEntry);
      await detail.stream.firstWhere(
        (s) =>
            !s.loadingRunIds.contains('A-manual-1') &&
            s.runDetails['A-manual-1'] == manualEntry,
      );

      // Earlier slow background fetch completes and must not clobber manual result.
      bgGate.complete(
        const TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'assignment.ended',
          assignmentId: 'A-manual-1',
          data: {'source': 'background'},
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(detail.state.runDetails['A-manual-1'], manualEntry);
    });

    test('hidden Conversation tab issues zero trace and zero runArchive requests on open and active polls, then fetches immediately on tab switch with sinceSeq cursor', () async {
      final transport = _TicketDetailTestTransport();
      transport.ticketTraces['T-101'] = const [
        TraceEntryView(
          seq: 1,
          at: 1000,
          kind: 'ticket.created',
          ticketId: 'T-101',
          data: {},
        ),
        TraceEntryView(
          seq: 2,
          at: 1500,
          kind: 'assignment.started',
          ticketId: 'T-101',
          assignmentId: 'A-gated-1',
          data: {},
        ),
      ];
      transport.runArchives['A-gated-1'] = const TraceEntryView(
        seq: 2,
        at: 1500,
        kind: 'assignment.started',
        assignmentId: 'A-gated-1',
        running: true,
        data: {'status': 'running'},
      );
      final (:conn, :board, :detail) = await _setupConnected(transport);

      // 1. Open ticket while on Conversation tab (default visibility = false).
      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );
      expect(transport.calls.where((c) => c.startsWith('trace:')), isEmpty);
      expect(transport.runArchiveCalls, isEmpty);

      // 2. Active poll while still on Conversation tab -> still zero trace, zero runArchive, and runStream is gated.
      detail.add(const TicketRunStreamRequested('A-gated-1'));
      transport.ticketMessages['T-101'] = [
        ...(transport.ticketMessages['T-101'] ?? const []),
        const TicketMessage(id: 501, body: 'update 1', at: 2000),
      ];
      final poll1 = Completer<void>();
      detail.add(TicketDetailPolled(poll1));
      await poll1.future;
      expect(transport.calls.where((c) => c.startsWith('trace:')), isEmpty);
      expect(
        transport.calls.where((c) => c.startsWith('run/stream:')),
        isEmpty,
      );
      expect(transport.runArchiveCalls, isEmpty);

      // 3. Switch to Execution tab -> immediately fetches trace (full), runStream is allowed, still zero runArchive.
      detail.add(const TicketExecutionVisibilityChanged(true));
      await detail.stream.firstWhere((s) => s.trace.length == 2);
      expect(transport.calls.where((c) => c.startsWith('trace:')).toList(), [
        'trace:T-101',
      ]);
      expect(transport.runArchiveCalls, isEmpty);

      detail.add(const TicketRunStreamRequested('A-gated-1'));
      await detail.stream.firstWhere(
        (s) =>
            s.runStreams.containsKey('A-gated-1') &&
            !s.runStreams['A-gated-1']!.loading,
      );
      expect(
        transport.calls.where((c) => c.startsWith('run/stream:')).length,
        1,
      );

      // 4. Active poll on Execution tab (live mode) -> fetches trace with sinceSeq=2 and appends new entry; still zero runArchive.
      transport.ticketTraces['T-101'] = [
        ...transport.ticketTraces['T-101']!,
        const TraceEntryView(
          seq: 5,
          at: 3000,
          kind: 'assignment.progress',
          ticketId: 'T-101',
          assignmentId: 'A-gated-1',
          data: {},
        ),
      ];
      transport.ticketMessages['T-101'] = [
        ...(transport.ticketMessages['T-101'] ?? const []),
        const TicketMessage(id: 502, body: 'update 2', at: 3000),
      ];
      final poll2 = Completer<void>();
      detail.add(TicketDetailPolled(poll2));
      await poll2.future;
      expect(transport.calls.where((c) => c.startsWith('trace:')).toList(), [
        'trace:T-101',
        'trace:T-101:sinceSeq=2',
      ]);
      expect(detail.state.trace.map((e) => e.seq).toList(), [1, 2, 5]);
      expect(transport.runArchiveCalls, isEmpty);

      // 5. Switch to Diagnostics mode -> immediately fetches runArchive.
      detail.add(const TicketDiagnosticsVisibilityChanged(true));
      await detail.stream.firstWhere(
        (s) => s.runDetails.containsKey('A-gated-1'),
      );
      expect(transport.runArchiveCalls, ['A-gated-1']);

      // 6. Switch back to Conversation tab -> active poll skips trace/runArchive and runStream is gated again.
      detail.add(const TicketDiagnosticsVisibilityChanged(false));
      detail.add(const TicketExecutionVisibilityChanged(false));
      detail.add(const TicketRunStreamRequested('A-gated-1'));
      transport.ticketTraces['T-101'] = [
        ...transport.ticketTraces['T-101']!,
        const TraceEntryView(
          seq: 8,
          at: 4000,
          kind: 'assignment.ended',
          ticketId: 'T-101',
          assignmentId: 'A-gated-1',
          data: {'status': 'ready'},
        ),
      ];
      transport.ticketMessages['T-101'] = [
        ...(transport.ticketMessages['T-101'] ?? const []),
        const TicketMessage(id: 503, body: 'update 3', at: 4000),
      ];
      final poll3 = Completer<void>();
      detail.add(TicketDetailPolled(poll3));
      await poll3.future;
      expect(transport.calls.where((c) => c.startsWith('trace:')).toList(), [
        'trace:T-101',
        'trace:T-101:sinceSeq=2',
      ]);
      expect(
        transport.calls.where((c) => c.startsWith('run/stream:')).length,
        1,
      );
      expect(transport.runArchiveCalls, ['A-gated-1']);

      // 7. Re-enter Execution tab -> immediately catches up via sinceSeq=5.
      detail.add(const TicketExecutionVisibilityChanged(true));
      await detail.stream.firstWhere((s) => s.trace.length == 4);
      expect(transport.calls.where((c) => c.startsWith('trace:')).toList(), [
        'trace:T-101',
        'trace:T-101:sinceSeq=2',
        'trace:T-101:sinceSeq=5',
      ]);
      expect(detail.state.trace.map((e) => e.seq).toList(), [1, 2, 5, 8]);
    });

    test('_onArchiveRequested does not overwrite state.ticket when user switches tickets or closes inspector while tickets(ticketIds:) is in flight', () async {
      final transport = _TicketDetailTestTransport()
        ..currentTickets = const [
          TicketSummary(
            id: 'T-101',
            shortName: 't-101',
            title: 'Ended ticket A',
            phase: TicketPhase.ended,
            endedReason: 'done',
          ),
          TicketSummary(
            id: 'T-102',
            shortName: 't-102',
            title: 'Ended ticket B',
            phase: TicketPhase.ended,
            endedReason: 'done',
          ),
        ];
      final (:conn, :board, :detail) = await _setupConnected(transport);
      await board.refresh();

      // Case 1: Switch from T-101 to T-102 while T-101's post-archive tickets(ticketIds:) is in flight.
      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );

      final switchStarted = Completer<void>();
      final switchGate = Completer<void>();
      transport.ticketsByIdsStarted = switchStarted;
      transport.ticketsByIdsGate = switchGate;

      final nonceBeforeSwitchArchive = detail.state.actionOutcomeNonce;
      detail.add(
        const TicketArchiveRequested(ticketId: 'T-101', reason: 'done'),
      );
      await switchStarted.future.timeout(const Duration(seconds: 3));

      // User switches inspector to T-102 while T-101 hydration is still pending.
      detail.add(const TicketPanelOpened('T-102'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-102' && !s.isLoading,
      );
      expect(detail.state.ticket?.id, 'T-102');

      // Release T-101 hydration; state.ticket must remain T-102 (not T-101).
      transport.ticketsByIdsGate = null;
      switchGate.complete();
      await detail.stream.firstWhere(
        (s) => s.actionOutcomeNonce > nonceBeforeSwitchArchive,
      );
      expect(detail.state.openTicketId, 'T-102');
      expect(detail.state.ticket?.id, 'T-102');

      // Case 2: Close inspector while T-102's post-archive tickets(ticketIds:) is in flight.
      final closeStarted = Completer<void>();
      final closeGate = Completer<void>();
      transport.ticketsByIdsStarted = closeStarted;
      transport.ticketsByIdsGate = closeGate;

      final nonceBeforeCloseArchive = detail.state.actionOutcomeNonce;
      detail.add(
        const TicketArchiveRequested(ticketId: 'T-102', reason: 'done'),
      );
      await closeStarted.future.timeout(const Duration(seconds: 3));

      detail.add(const TicketPanelClosed());
      await detail.stream.firstWhere(
        (s) => s.openTicketId == null && s.ticket == null,
      );

      transport.ticketsByIdsGate = null;
      closeGate.complete();
      await detail.stream.firstWhere(
        (s) => s.actionOutcomeNonce > nonceBeforeCloseArchive,
      );
      expect(detail.state.openTicketId, isNull);
      expect(detail.state.ticket, isNull);
    });

    test('concurrent TicketExecutionVisibilityChanged(true) and TicketDiagnosticsVisibilityChanged(true) deduplicate trace and runArchive fetches', () async {
      final traceStarted = Completer<void>();
      final traceGate = Completer<void>();
      final runArchiveGate = Completer<TraceEntryView>();
      final transport = _TicketDetailTestTransport()
        ..ticketTraces['T-101'] = const [
          TraceEntryView(
            seq: 1,
            at: 1000,
            kind: 'assignment.started',
            ticketId: 'T-101',
            assignmentId: 'A-dedup-1',
            data: {
              'assignee': {'profile': 'coder'},
            },
          ),
          TraceEntryView(
            seq: 2,
            at: 2000,
            kind: 'assignment.ended',
            ticketId: 'T-101',
            assignmentId: 'A-dedup-1',
            data: {'durationMs': 1000},
          ),
        ];
      final (:conn, :board, :detail) = await _setupConnected(transport);
      await board.refresh();

      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );
      expect(transport.calls.where((c) => c.startsWith('trace:')), isEmpty);
      expect(transport.runArchiveCalls, isEmpty);

      // Hold both trace and runArchive RPCs in flight while dispatching both
      // visibility events in the same frame/turn.
      transport.traceStarted = traceStarted;
      transport.traceGate = traceGate;
      transport.runArchiveGate = runArchiveGate;

      detail.add(const TicketExecutionVisibilityChanged(true));
      detail.add(const TicketDiagnosticsVisibilityChanged(true));

      await traceStarted.future.timeout(const Duration(seconds: 3));
      // Let both bloc handlers run up to their awaited trace future.
      await pumpEventQueue();
      expect(
        transport.traceCallCount,
        1,
        reason: 'Concurrent execution and diagnostics visibility events must share one in-flight trace RPC',
      );

      transport.traceGate = null;
      traceGate.complete();
      await detail.stream.firstWhere((s) => s.trace.length == 2);
      await pumpEventQueue();
      expect(
        transport.calls.where((c) => c.startsWith('trace:T-101')).length,
        1,
        reason: 'Only one trace RPC must complete after releasing traceGate',
      );

      expect(
        transport.runArchiveCalls,
        ['A-dedup-1'],
        reason: 'Concurrent execution and diagnostics visibility events must issue only one runArchive RPC',
      );

      const archiveEntry = TraceEntryView(
        seq: 2,
        at: 2000,
        kind: 'assignment.ended',
        ticketId: 'T-101',
        assignmentId: 'A-dedup-1',
        data: {'durationMs': 1000, 'archive': true},
      );
      transport.runArchiveGate = null;
      runArchiveGate.complete(archiveEntry);
      await detail.stream.firstWhere(
        (s) => s.runDetails['A-dedup-1'] == archiveEntry,
      );
      expect(transport.runArchiveCalls, ['A-dedup-1']);
    });
  });
}
