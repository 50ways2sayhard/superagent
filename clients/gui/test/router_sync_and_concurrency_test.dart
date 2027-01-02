import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/data/repositories/ticket_repository.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/state/router_sync.dart';
import 'package:superagent_gui/features/main_session/ui/router_timeline_builder.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

Future<S> _until<S>(BlocBase<S> bloc, bool Function(S) test) {
  if (test(bloc.state)) return Future.value(bloc.state);
  return bloc.stream.firstWhere(test).timeout(const Duration(seconds: 5));
}

/// Barrier that only releases once [expected] distinct participants have
/// arrived concurrently. If callers await serially instead of overlapping,
/// awaiting [arrive] times out and fails the test.
class _ConcurrencyBarrier {
  final int expected;
  final Set<String> _arrived = <String>{};
  final Completer<void> _release = Completer<void>();

  _ConcurrencyBarrier(this.expected);

  bool get satisfied => _release.isCompleted;

  Future<void> arrive(String key) {
    _arrived.add(key);
    if (_arrived.length >= expected && !_release.isCompleted) {
      _release.complete();
    }
    return _release.future.timeout(
      const Duration(seconds: 2),
      onTimeout: () => throw TimeoutException(
        'Expected $expected concurrent arrivals, only saw $_arrived',
      ),
    );
  }
}

class _BarrierTransport extends FakeTransport {
  _ConcurrencyBarrier? syncBarrier;
  _ConcurrencyBarrier? postSendBarrier;
  bool postSendActive = false;

  @override
  Future<List<TicketSummary>> tickets({
    bool includeArchived = false,
    List<String>? ticketIds,
  }) async {
    final barrier = postSendActive ? postSendBarrier : syncBarrier;
    if (barrier != null) {
      await barrier.arrive('tickets');
    }
    return super.tickets(
      includeArchived: includeArchived,
      ticketIds: ticketIds,
    );
  }

  @override
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    int? limit,
    String? to,
    int waitMs = 0,
  }) async {
    final barrier = postSendActive ? postSendBarrier : syncBarrier;
    if (barrier != null) {
      await barrier.arrive('conversation');
    }
    return super.conversation(
      after: after,
      before: before,
      limit: limit,
      to: to,
      waitMs: waitMs,
    );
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
    if (postSendActive && postSendBarrier != null) {
      await postSendBarrier!.arrive('updates');
    }
    return super.updates(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      waitMs: waitMs,
      includeInputs: includeInputs,
      includeMessages: includeMessages,
      inputsAfter: inputsAfter,
    );
  }
}

class _TrackedUpdatesTransport extends FakeTransport {
  int inFlightUpdates = 0;
  int maxInFlightUpdates = 0;
  int ticketsCallCount = 0;

  Future<TicketUpdatesSnapshot> Function(
    String ref,
    int after,
    int? activityAfter,
    int waitMs,
  )?
  onUpdates;

  Future<List<TicketSummary>> Function()? onTickets;

  @override
  Future<List<TicketSummary>> tickets({
    bool includeArchived = false,
    List<String>? ticketIds,
  }) async {
    ticketsCallCount++;
    if (onTickets != null) {
      ticketQueryLog.add((
        includeArchived: includeArchived,
        ticketIds: ticketIds == null
            ? null
            : List<String>.unmodifiable(ticketIds),
      ));
      return onTickets!();
    }
    return super.tickets(
      includeArchived: includeArchived,
      ticketIds: ticketIds,
    );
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
    inFlightUpdates++;
    if (inFlightUpdates > maxInFlightUpdates) {
      maxInFlightUpdates = inFlightUpdates;
    }
    try {
      if (onUpdates != null) {
        return await onUpdates!(ref, after, activityAfter, waitMs);
      }
      return await super.updates(
        ref: ref,
        after: after,
        activityAfter: activityAfter,
        waitMs: waitMs,
        includeInputs: includeInputs,
        includeMessages: includeMessages,
        inputsAfter: inputsAfter,
      );
    } finally {
      inFlightUpdates--;
    }
  }
}

TicketSummary _workingTicket(String id) => TicketSummary(
  id: id,
  shortName: id.toLowerCase(),
  title: 'Ticket $id',
  scope: 'acme/app',
  role: 'coder',
  phase: TicketPhase.working,
);

RouterChatEntry _routerEntry(int index, {String? ticketId}) => RouterChatEntry(
  requestId: 'req-$index',
  triggerId: 'gui:instruct:req-$index',
  text: 'ask $index',
  disposition: 'queued',
  ticketId: ticketId,
  at: 1000 + index,
);

ConversationItemView _convItem(int id, String ticketId) => ConversationItemView(
  id: id,
  speaker: 'router',
  author: 'router',
  ticketId: ticketId,
  text: 'dispatched $ticketId',
  at: 2000 + id,
);

class _GatedTransport extends FakeTransport {
  Future<AskResult> Function(String text, String requestId)? onInstruct;
  Future<TicketUpdatesSnapshot> Function(
    String ref,
    int after,
    int? activityAfter,
    int waitMs,
  )?
  onUpdates;
  Future<List<TicketSummary>> Function()? onTickets;

  @override
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
  }) async {
    if (onInstruct != null) {
      return onInstruct!(text, requestId);
    }
    return super.instruct(
      text: text,
      requestId: requestId,
      scope: scope,
      role: role,
      dependsOn: dependsOn,
      startMode: startMode,
      replyToId: replyToId,
      fork: fork,
      to: to,
      images: images,
    );
  }

  @override
  Future<List<TicketSummary>> tickets({
    bool includeArchived = false,
    List<String>? ticketIds,
  }) async {
    if (onTickets != null) {
      return onTickets!();
    }
    return super.tickets(
      includeArchived: includeArchived,
      ticketIds: ticketIds,
    );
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
    if (onUpdates != null) {
      return onUpdates!(ref, after, activityAfter, waitMs);
    }
    return super.updates(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      waitMs: waitMs,
      includeInputs: includeInputs,
      includeMessages: includeMessages,
      inputsAfter: inputsAfter,
    );
  }
}

void main() {
  group('MainSessionBloc request parallelization', () {
    test(
      '_onSynced overlaps _board.refresh(tickets) and _loadConversation',
      () async {
        final transport = _BarrierTransport()
          ..syncBarrier = _ConcurrencyBarrier(2);
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final session = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        addTearDown(() async {
          await session.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        final loaded = await _until(session, (s) => s.initialLoaded);
        expect(loaded.initialLoaded, isTrue);
        expect(transport.syncBarrier!.satisfied, isTrue);
        expect(board.state.tickets, isNotEmpty);
      },
    );

    test('_onAskSubmitted overlaps updates, tickets, and conversation after instruct', () async {
      final transport = _BarrierTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(session, (s) => s.initialLoaded);

      final barrier = _ConcurrencyBarrier(3);
      transport
        ..postSendBarrier = barrier
        ..postSendActive = true;

      session.add(const MainSessionAskSubmitted(text: 'ship feature'));
      await _until(session, (s) => s.sending);
      final settled = await _until(session, (s) => !s.sending);

      expect(barrier.satisfied, isTrue);
      expect(settled.failedDraftText, isNull);
    });

    test('_onReplySubmitted overlaps updates, tickets, and conversation after reply and reopen', () async {
      final transport = _BarrierTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(session, (s) => s.initialLoaded);

      final replyBarrier = _ConcurrencyBarrier(3);
      transport
        ..postSendBarrier = replyBarrier
        ..postSendActive = true;
      session.add(
        const MainSessionReplySubmitted(ticketId: 'T-101', text: 'looks good'),
      );
      await _until(session, (s) => s.sending);
      await _until(session, (s) => !s.sending);
      expect(replyBarrier.satisfied, isTrue);

      final reopenBarrier = _ConcurrencyBarrier(3);
      transport.postSendBarrier = reopenBarrier;
      session.add(
        const MainSessionReplySubmitted(
          ticketId: 'T-100',
          text: 'reopen this',
          reopen: true,
        ),
      );
      await _until(session, (s) => s.sending);
      await _until(session, (s) => !s.sending);
      expect(reopenBarrier.satisfied, isTrue);
    });

    test('_onSynced preserves mid-sync sending -> queued/ticketId transition from _onAskSubmitted', () async {
      final instructGate = Completer<void>();
      final reconcileStarted = Completer<void>();
      final reconcileGate = Completer<void>();

      final transport = _GatedTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(session, (s) => s.initialLoaded);

      // Seed an existing router card so non-fresh _onSynced runs reconcile
      // and calls updates(...) on it, giving us a deterministic pause point
      // AFTER `stored` snapshots `req-race` as `sending`.
      session.add(
        const MainSessionAskSubmitted(
          text: 'existing task',
          requestId: 'req-existing',
        ),
      );
      await _until(session, (s) => !s.sending && s.routerHistory.isNotEmpty);

      // Gate the next ask's instruct(...) so req-race sits in routerHistory
      // as disposition: 'sending', triggerId: 'pending:req-race'.
      transport.onInstruct = (text, requestId) async {
        await instructGate.future;
        return AskResult(
          triggerId: 'gui:instruct:$requestId',
          disposition: 'queued',
          ticketId: 'T-101',
        );
      };
      transport.onUpdates = (ref, after, activityAfter, waitMs) async {
        if (ref == 'gui:instruct:req-existing' || ref == 'T-100') {
          if (!reconcileStarted.isCompleted) {
            reconcileStarted.complete();
          }
          await reconcileGate.future;
        }
        if (ref == 'gui:instruct:req-race') {
          return const TicketUpdatesSnapshot(
            ticketId: 'T-101',
            phase: TicketPhase.working,
          );
        }
        return const TicketUpdatesSnapshot(
          ticketId: 'T-100',
          phase: TicketPhase.working,
        );
      };

      session.add(
        const MainSessionAskSubmitted(text: 'race ask', requestId: 'req-race'),
      );
      await _until(
        session,
        (s) => s.routerHistory.any(
          (e) => e.requestId == 'req-race' && e.disposition == 'sending',
        ),
      );

      // Trigger a non-fresh sync; wait until reconcile has snapshotted
      // `stored` (containing `req-race` as 'sending') and paused in updates.
      conn.add(const ConnectionRefreshed());
      await reconcileStarted.future.timeout(const Duration(seconds: 2));

      // Now let _onAskSubmitted finish while _onSynced is still in flight,
      // transitioning req-race from sending -> queued / T-101.
      instructGate.complete();
      await _until(
        session,
        (s) => s.routerHistory.any(
          (e) =>
              e.requestId == 'req-race' &&
              e.disposition == 'queued' &&
              e.triggerId == 'gui:instruct:req-race' &&
              e.ticketId == 'T-101',
        ),
      );

      // Release _onSynced and let it emit.
      reconcileGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final raceEntry = session.state.routerHistory.firstWhere(
        (e) => e.requestId == 'req-race',
      );
      expect(raceEntry.disposition, 'queued');
      expect(raceEntry.triggerId, 'gui:instruct:req-race');
      expect(raceEntry.ticketId, 'T-101');
    });

    test('_onSynced does not resurrect cards cleared by MainSessionHistoryCleared mid-sync (non-fresh)', () async {
      final reconcileStarted = Completer<void>();
      final reconcileGate = Completer<void>();

      final transport = _GatedTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await _until(session, (s) => s.initialLoaded);

      session.add(
        const MainSessionAskSubmitted(
          text: 'task to clear',
          requestId: 'req-clear-1',
        ),
      );
      await _until(session, (s) => !s.sending && s.routerHistory.isNotEmpty);

      transport.onUpdates = (ref, after, activityAfter, waitMs) async {
        if (!reconcileStarted.isCompleted) {
          reconcileStarted.complete();
        }
        await reconcileGate.future;
        return const TicketUpdatesSnapshot(
          ticketId: 'T-101',
          phase: TicketPhase.working,
        );
      };

      // Trigger non-fresh sync and wait until reconcile is in flight.
      conn.add(const ConnectionRefreshed());
      await reconcileStarted.future.timeout(const Duration(seconds: 2));

      // Clear history while _onSynced is in flight.
      session.add(const MainSessionHistoryCleared());
      await _until(session, (s) => s.routerHistory.isEmpty);

      // Release _onSynced; cleared cards must stay cleared.
      reconcileGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(session.state.routerHistory, isEmpty);
    });

    test('_onSynced does not resurrect disk cards cleared by MainSessionHistoryCleared mid-sync (fresh)', () async {
      const hubUrl = 'http://127.0.0.1:7788';
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      await storage.saveRouterHistory(hubUrl, [
        _routerEntry(1, ticketId: 'T-101'),
      ]);

      final reconcileStarted = Completer<void>();
      final reconcileGate = Completer<void>();
      final transport = _GatedTransport()
        ..onUpdates = (ref, after, activityAfter, waitMs) async {
          if (ref == 'T-101' || ref == 'gui:instruct:req-1') {
            if (!reconcileStarted.isCompleted) {
              reconcileStarted.complete();
            }
            await reconcileGate.future;
          }
          return const TicketUpdatesSnapshot(
            ticketId: 'T-101',
            phase: TicketPhase.working,
          );
        };

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
        storage: storage,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() async {
        await session.close();
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(const ConnectionRequested(hubUrl: hubUrl, token: 'tok-alice'));
      await reconcileStarted.future.timeout(const Duration(seconds: 2));

      // User clears history while initial fresh sync is still reconciling.
      session.add(const MainSessionHistoryCleared());
      await Future<void>.delayed(const Duration(milliseconds: 20));

      reconcileGate.complete();
      await _until(session, (s) => s.initialLoaded);

      expect(session.state.routerHistory, isEmpty);
    });

    test(
      '_onAskSubmitted ignores stale completion and catch after disconnect',
      () async {
        final updatesStarted = Completer<void>();
        final updatesGate = Completer<TicketUpdatesSnapshot>();

        final transport = _GatedTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final session = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        addTearDown(() async {
          await session.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await _until(session, (s) => s.initialLoaded);

        transport.onUpdates = (ref, after, activityAfter, waitMs) {
          if (!updatesStarted.isCompleted) {
            updatesStarted.complete();
          }
          return updatesGate.future;
        };

        session.add(
          const MainSessionAskSubmitted(
            text: 'stale ask draft',
            requestId: 'req-stale-ask',
          ),
        );
        await updatesStarted.future.timeout(const Duration(seconds: 2));

        // Disconnect while Future.wait is in flight.
        conn.add(const ConnectionDisconnected());
        await _until(
          session,
          (s) => !s.initialLoaded && !s.sending && s.routerHistory.isEmpty,
        );

        // Fail the in-flight Future.wait; catch must not emit failedDraftText
        // into the reset session.
        updatesGate.completeError(
          const SuperAgentApiException(500, 'late failure'),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(session.state.failedDraftText, isNull);
        expect(session.state.sending, isFalse);
        expect(session.state.routerHistory, isEmpty);
      },
    );

    test(
      '_onReplySubmitted ignores stale completion and catch after disconnect',
      () async {
        final updatesStarted = Completer<void>();
        final updatesGate = Completer<TicketUpdatesSnapshot>();

        final transport = _GatedTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final session = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        addTearDown(() async {
          await session.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await _until(session, (s) => s.initialLoaded);

        transport.onUpdates = (ref, after, activityAfter, waitMs) {
          if (!updatesStarted.isCompleted) {
            updatesStarted.complete();
          }
          return updatesGate.future;
        };

        session.add(
          const MainSessionReplySubmitted(
            ticketId: 'T-101',
            text: 'stale reply draft',
          ),
        );
        await updatesStarted.future.timeout(const Duration(seconds: 2));

        // Disconnect while Future.wait is in flight.
        conn.add(const ConnectionDisconnected());
        await _until(session, (s) => !s.initialLoaded && !s.sending);

        // Fail the in-flight Future.wait; catch must not emit failedDraftText
        // into the reset session.
        updatesGate.completeError(
          const SuperAgentApiException(500, 'late reply failure'),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));

        expect(session.state.failedDraftText, isNull);
        expect(session.state.sending, isFalse);
        expect(session.state.conversationItems, isEmpty);
      },
    );
  });

  group('RouterSync bounded concurrency and coalescing', () {
    test('reconcile overlaps independent updates and never exceeds maxConcurrency (default 6)', () async {
      const total = 12;
      final tickets = [for (var i = 0; i < total; i++) _workingTicket('T-$i')];
      final stored = [
        for (var i = 0; i < total; i++) _routerEntry(i, ticketId: 'T-$i'),
      ];

      final barrier = _ConcurrencyBarrier(RouterSync.defaultMaxConcurrency);
      final transport = _TrackedUpdatesTransport()
        ..onUpdates = (ref, after, activityAfter, waitMs) async {
          if (!barrier.satisfied) {
            await barrier.arrive(ref);
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          final idx = int.parse(ref.split('-').last);
          return TicketUpdatesSnapshot(
            ticketId: 'T-$idx',
            phase: TicketPhase.working,
            activity: [
              TicketActivity(
                id: idx + 1,
                assignmentId: 'a-$idx',
                kind: 'text',
                text: 'step $idx',
                at: 3000 + idx,
              ),
            ],
          );
        };

      final sync = RouterSync();
      final repo = TransportTicketRepository(transport);
      final result = await sync.reconcile(repo, stored, tickets, const {});

      expect(barrier.satisfied, isTrue);
      expect(transport.maxInFlightUpdates, RouterSync.defaultMaxConcurrency);
      expect(result.history.map((e) => e.requestId).toList(), [
        for (var i = 0; i < total; i++) 'req-$i',
      ]);
      expect(result.polledTicketIds.length, total);
      expect(result.activities.length, total);
    });

    test('pollConversationWorkingTickets overlaps updates, respects maxConcurrency, and isolates per-ticket errors', () async {
      const total = 10;
      final tickets = [for (var i = 0; i < total; i++) _workingTicket('T-$i')];
      final items = [for (var i = 0; i < total; i++) _convItem(i + 1, 'T-$i')];

      final barrier = _ConcurrencyBarrier(RouterSync.defaultMaxConcurrency);
      final transport = _TrackedUpdatesTransport()
        ..onUpdates = (ref, after, activityAfter, waitMs) async {
          if (!barrier.satisfied) {
            await barrier.arrive(ref);
          } else {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          if (ref == 'T-3') {
            throw const SuperAgentApiException(500, 'boom for T-3');
          }
          final idx = int.parse(ref.split('-').last);
          return TicketUpdatesSnapshot(
            ticketId: ref,
            phase: idx == 0 ? TicketPhase.ended : TicketPhase.working,
            endedReason: idx == 0 ? 'done' : null,
            activity: [
              TicketActivity(
                id: 100 + idx,
                assignmentId: 'a-$idx',
                kind: 'text',
                text: 'activity $idx',
                at: 4000 + idx,
              ),
            ],
          );
        };

      final sync = RouterSync();
      final repo = TransportTicketRepository(transport);
      final res = await sync.pollConversationWorkingTickets(
        repo,
        tickets,
        items,
        const {},
      );

      expect(barrier.satisfied, isTrue);
      expect(transport.maxInFlightUpdates, RouterSync.defaultMaxConcurrency);
      // T-3 failed, all other 9 tickets succeeded.
      expect(res.activities.containsKey('T-3'), isFalse);
      expect(res.activities.length, total - 1);
      expect(res.tickets.first.phase, TicketPhase.ended);
      expect(res.tickets.first.endedReason, 'done');
    });

    test('pollHistory overlaps updates, caps concurrency at 6, and coalesces missing-ticket active.tickets() into one call', () async {
      const total = 8;
      final history = [for (var i = 0; i < total; i++) _routerEntry(i)];
      final newlyCreatedTickets = [
        for (var i = 0; i < total; i++) _workingTicket('T-NEW-$i'),
      ];

      final barrier = _ConcurrencyBarrier(RouterSync.defaultMaxConcurrency);
      final transport = _TrackedUpdatesTransport();
      transport.onTickets = () async => newlyCreatedTickets;
      transport.onUpdates = (ref, after, activityAfter, waitMs) async {
        if (!barrier.satisfied) {
          await barrier.arrive(ref);
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        final idx = int.parse(ref.split('-').last);
        return TicketUpdatesSnapshot(
          ticketId: 'T-NEW-$idx',
          phase: idx.isEven ? TicketPhase.ended : TicketPhase.working,
          endedReason: idx.isEven ? 'merged' : null,
          activity: [
            TicketActivity(
              id: 200 + idx,
              assignmentId: 'a-$idx',
              kind: 'text',
              text: 'new ticket $idx',
              at: 5000 + idx,
            ),
          ],
        );
      };

      final sync = RouterSync();
      final repo = TransportTicketRepository(transport);
      final res = await sync.pollHistory(
        repo,
        history: history,
        tickets: const [],
        activities: const {},
        previousTicketsById: const {},
        openTicketId: null,
      );

      expect(barrier.satisfied, isTrue);
      expect(transport.maxInFlightUpdates, RouterSync.defaultMaxConcurrency);
      // All 8 entries resolved to tickets absent from initial ticketsById,
      // yet active.tickets() must only be called once after the batch.
      expect(transport.ticketsCallCount, 1);
      expect(res.history.map((e) => e.ticketId).toList(), [
        for (var i = 0; i < total; i++) 'T-NEW-$i',
      ]);
      expect(res.tickets.length, total);
      expect(res.tickets[0].phase, TicketPhase.ended);
      expect(res.tickets[1].phase, TicketPhase.working);
      expect(res.activities.length, total);
    });

    test('pollHistory merges out-of-order completions deterministically in original input order', () async {
      final history = [_routerEntry(0), _routerEntry(1), _routerEntry(2)];

      final c0 = Completer<TicketUpdatesSnapshot>();
      final c1 = Completer<TicketUpdatesSnapshot>();
      final c2 = Completer<TicketUpdatesSnapshot>();
      final started = <String>[];

      final transport = _TrackedUpdatesTransport()
        ..onUpdates = (ref, after, activityAfter, waitMs) {
          started.add(ref);
          if (ref.endsWith('req-0')) return c0.future;
          if (ref.endsWith('req-1')) return c1.future;
          return c2.future;
        };

      final sync = RouterSync();
      final repo = TransportTicketRepository(transport);
      final pollFuture = sync.pollHistory(
        repo,
        history: history,
        tickets: const [],
        activities: const {},
        previousTicketsById: const {},
        openTicketId: null,
      );

      // Wait a microtask so all 3 requests are dispatched concurrently.
      await Future<void>.delayed(Duration.zero);
      expect(started.length, 3);

      // Complete in reverse order: req-2 first, then req-1 (error), then req-0 (error).
      c2.complete(
        const TicketUpdatesSnapshot(
          outcome: 'dropped',
          reason: 'error_from_index_2',
          settled: true,
        ),
      );
      c1.complete(
        const TicketUpdatesSnapshot(
          outcome: 'dropped',
          reason: 'error_from_index_1',
          settled: true,
        ),
      );
      c0.complete(
        const TicketUpdatesSnapshot(
          outcome: 'dropped',
          reason: 'error_from_index_0',
          settled: true,
        ),
      );

      final res = await pollFuture;
      // History order must match input order.
      expect(res.history.map((e) => e.requestId).toList(), [
        'req-0',
        'req-1',
        'req-2',
      ]);
      // In the serial flow, newError is overwritten in input order, so
      // index 2's error wins even though index 0 completed last.
      expect(res.newError, contains('error_from_index_2'));
      expect(res.changed, isTrue);
    });

    test('constructor throws ArgumentError when maxConcurrency <= 0', () {
      expect(() => RouterSync(maxConcurrency: 0), throwsArgumentError);
      expect(() => RouterSync(maxConcurrency: -3), throwsArgumentError);
    });

    test(
      'pollConversationWorkingTickets sends includeMessages: false',
      () async {
        final recordedIncludeMessages = <bool>[];
        final transport = _RecordingUpdatesTransport(
          onCall:
              ({
                required ref,
                required after,
                required activityAfter,
                required includeMessages,
                required inputsAfter,
              }) {
                recordedIncludeMessages.add(includeMessages);
              },
        );
        transport.currentTickets = [_workingTicket('T-1')];
        final sync = RouterSync();
        final repo = TransportTicketRepository(transport);

        await sync.pollConversationWorkingTickets(
          repo,
          transport.currentTickets,
          [_convItem(1, 'T-1')],
          const {},
        );

        expect(recordedIncludeMessages, [false]);
      },
    );

    test('pollHistory advances per-entry after cursor, preserves service-notice filtering, and reset() clears cursors', () async {
      final recordedAfter = <int>[];
      final transport = _RecordingUpdatesTransport(
        onCall:
            ({
              required ref,
              required after,
              required activityAfter,
              required includeMessages,
              required inputsAfter,
            }) {
              recordedAfter.add(after);
            },
      );
      transport.currentTickets = [_workingTicket('T-1')];
      transport.ticketInputs['T-1'] = const [
        TicketInput(
          id: 'trigger:gui:instruct:req-1',
          source: 'gui',
          author: 'alice',
          text: 'build feature',
          at: 1000,
        ),
      ];
      transport.ticketMessages['T-1'] = const [
        TicketMessage(id: 1, body: 'On it — opened T-1', at: 1001),
        TicketMessage(id: 2, body: 'Implemented step 1', at: 1002),
      ];

      final sync = RouterSync();
      final repo = TransportTicketRepository(transport);
      var history = [_routerEntry(1, ticketId: 'T-1')];

      // Poll 1: starts at after: 0, picks non-notice reply, advances cursor to 2.
      var res = await sync.pollHistory(
        repo,
        history: history,
        tickets: transport.currentTickets,
        activities: const {},
        previousTicketsById: const {},
        openTicketId: null,
      );
      history = res.history;
      expect(recordedAfter, [0]);
      expect(history.single.replyPreview, 'Implemented step 1');

      // Poll 2 (idle): must pass after: 2 and keep existing replyPreview.
      res = await sync.pollHistory(
        repo,
        history: history,
        tickets: transport.currentTickets,
        activities: const {},
        previousTicketsById: const {},
        openTicketId: null,
      );
      history = res.history;
      expect(recordedAfter, [0, 2]);
      expect(history.single.replyPreview, 'Implemented step 1');

      // Poll 3: a trailing service notice arrives (id: 3); preview must stay
      // "Implemented step 1" while cursor advances to 3.
      transport.ticketMessages['T-1'] = [
        ...transport.ticketMessages['T-1']!,
        const TicketMessage(id: 3, body: 'T-1 was closed by alice.', at: 1003),
      ];
      res = await sync.pollHistory(
        repo,
        history: history,
        tickets: transport.currentTickets,
        activities: const {},
        previousTicketsById: const {},
        openTicketId: null,
      );
      history = res.history;
      expect(recordedAfter, [0, 2, 2]);
      expect(history.single.replyPreview, 'Implemented step 1');

      // Poll 4: a newer real reply arrives (id: 4); must pass after: 3 and update preview.
      transport.ticketMessages['T-1'] = [
        ...transport.ticketMessages['T-1']!,
        const TicketMessage(id: 4, body: 'Final summary ready', at: 1004),
      ];
      res = await sync.pollHistory(
        repo,
        history: history,
        tickets: transport.currentTickets,
        activities: const {},
        previousTicketsById: const {},
        openTicketId: null,
      );
      history = res.history;
      expect(recordedAfter, [0, 2, 2, 3]);
      expect(history.single.replyPreview, 'Final summary ready');

      // Reset must clear stored cursors so the next poll starts from 0 again.
      sync.reset();
      await sync.pollHistory(
        repo,
        history: history,
        tickets: transport.currentTickets,
        activities: const {},
        previousTicketsById: const {},
        openTicketId: null,
      );
      expect(recordedAfter, [0, 2, 2, 3, 0]);
    });

    test('pollHistory and reconcile prune _entryMessageCursors for evicted entries', () async {
      final recordedAfter = <int>[];
      final transport = _RecordingUpdatesTransport(
        onCall:
            ({
              required ref,
              required after,
              required activityAfter,
              required includeMessages,
              required inputsAfter,
            }) {
              recordedAfter.add(after);
            },
      );
      transport.currentTickets = [_workingTicket('T-1')];
      transport.ticketMessages['T-1'] = const [
        TicketMessage(id: 5, body: 'Progress update', at: 1005),
      ];

      final sync = RouterSync();
      final repo = TransportTicketRepository(transport);
      final entry = _routerEntry(1, ticketId: 'T-1');

      // Seed cursor to 5.
      await sync.pollHistory(
        repo,
        history: [entry],
        tickets: transport.currentTickets,
        activities: const {},
        previousTicketsById: const {},
        openTicketId: null,
      );
      expect(recordedAfter, [0]);

      // Polling with an empty history prunes the evicted entry's cursor.
      await sync.pollHistory(
        repo,
        history: const [],
        tickets: transport.currentTickets,
        activities: const {},
        previousTicketsById: const {},
        openTicketId: null,
      );

      // Re-polling the same requestId starts from after: 0, proving eviction.
      await sync.pollHistory(
        repo,
        history: [entry],
        tickets: transport.currentTickets,
        activities: const {},
        previousTicketsById: const {},
        openTicketId: null,
      );
      expect(recordedAfter, [0, 0]);
    });

    test('pollHistory fetches only missing ticketIds and merges them into existing polledTickets without dropping loaded tickets', () async {
      final existingTicket = _workingTicket('T-EXISTING-1');
      const archivedMissing = TicketSummary(
        id: 'T-ARC-MISSING',
        shortName: 't-arc-missing',
        title: 'Archived referenced ticket',
        phase: TicketPhase.archived,
      );
      final history = [_routerEntry(0), _routerEntry(1)];

      final transport = _TrackedUpdatesTransport()
        ..currentTickets = [existingTicket, archivedMissing]
        ..onUpdates = (ref, after, activityAfter, waitMs) async {
          if (ref.endsWith('req-0')) {
            return const TicketUpdatesSnapshot(
              ticketId: 'T-EXISTING-1',
              phase: TicketPhase.working,
            );
          }
          return const TicketUpdatesSnapshot(
            ticketId: 'T-ARC-MISSING',
            phase: TicketPhase.archived,
          );
        };

      final sync = RouterSync();
      final repo = TransportTicketRepository(transport);
      final res = await sync.pollHistory(
        repo,
        history: history,
        tickets: [existingTicket],
        activities: const {},
        previousTicketsById: {'T-EXISTING-1': existingTicket},
        openTicketId: null,
      );

      expect(transport.ticketsCallCount, 1);
      expect(transport.ticketQueryLog.single.ticketIds, ['T-ARC-MISSING']);
      expect(transport.ticketQueryLog.single.includeArchived, isFalse);
      expect(res.tickets.map((t) => t.id).toList(), [
        'T-EXISTING-1',
        'T-ARC-MISSING',
      ]);
      expect(
        res.tickets.firstWhere((t) => t.id == 'T-ARC-MISSING').phase,
        TicketPhase.archived,
      );
    });

    test('reconcile hydrates missing archived tickets via ticketIds instead of pruning persisted routerHistory on reconnect', () async {
      final activeTicket = _workingTicket('T-ACTIVE-1');
      const archivedTicket = TicketSummary(
        id: 'T-ARCHIVED-1',
        shortName: 't-archived-1',
        title: 'Archived router history ticket',
        phase: TicketPhase.archived,
      );
      final stored = [
        const RouterChatEntry(
          requestId: 'req-0',
          triggerId: 'gui:instruct:req-0',
          text: 'ask 0',
          disposition: 'queued',
          ticketId: 'T-ACTIVE-1',
          replyPreview: 'working on it',
          at: 1000,
        ),
        const RouterChatEntry(
          requestId: 'req-1',
          triggerId: 'gui:instruct:req-1',
          text: 'ask 1',
          disposition: 'queued',
          ticketId: 'T-ARCHIVED-1',
          replyPreview: 'final archived reply',
          at: 1001,
        ),
        const RouterChatEntry(
          requestId: 'req-2',
          triggerId: 'gui:instruct:req-2',
          text: 'ask 2',
          disposition: 'queued',
          ticketId: 'T-DELETED-404',
          replyPreview: 'gone after db reset',
          at: 1002,
        ),
      ];

      final transport = _TrackedUpdatesTransport()
        ..currentTickets = [activeTicket, archivedTicket];

      final sync = RouterSync();
      final repo = TransportTicketRepository(transport);
      // Simulate _MainSessionSynced with includeArchived: false (only activeTicket in tickets).
      final reconciled = await sync.reconcile(repo, stored, [
        activeTicket,
      ], const {});

      expect(transport.ticketsCallCount, 1);
      expect(
        transport.ticketQueryLog.single.ticketIds,
        containsAll(['T-ARCHIVED-1', 'T-DELETED-404']),
      );
      expect(transport.ticketQueryLog.single.includeArchived, isFalse);
      // Active and archived cards are preserved; truly deleted ticket is pruned.
      expect(reconciled.history.map((e) => e.ticketId).toList(), [
        'T-ACTIVE-1',
        'T-ARCHIVED-1',
      ]);
      // Reconcile must also return the hydrated archived summary so callers can
      // propagate it to the board.
      expect(
        reconciled.tickets.any(
          (t) => t.id == 'T-ARCHIVED-1' && t.phase == TicketPhase.archived,
        ),
        isTrue,
      );
    });

    test('reconcile propagates hydrated archived tickets across includeArchived:false pushes, keeps timeline hiding them, and skips re-polling', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      const hubUrl = 'http://127.0.0.1:7788';
      await storage.saveRouterHistory(hubUrl, const [
        RouterChatEntry(
          requestId: 'req-arc-1',
          triggerId: 'gui:instruct:req-arc-1',
          text: 'archive me',
          disposition: 'queued',
          ticketId: 'T-ARC-1',
          replyPreview: 'final archived reply',
          at: 1000,
        ),
      ]);

      final activeTicket = _workingTicket('T-ACT-1');
      const archivedTicket = TicketSummary(
        id: 'T-ARC-1',
        shortName: 't-arc-1',
        title: 'Archived router history ticket',
        phase: TicketPhase.archived,
      );
      final updatesRefs = <String>[];
      final transport = _TrackedUpdatesTransport()
        ..currentTickets = [activeTicket, archivedTicket]
        ..currentConversation = const [
          ConversationItemView(
            id: 1,
            speaker: 'person',
            author: 'alice',
            triggerId: 'gui:instruct:req-arc-1',
            text: 'archive me',
            at: 1000,
          ),
        ]
        ..onUpdates = (ref, after, activityAfter, waitMs) async {
          updatesRefs.add(ref);
          return const TicketUpdatesSnapshot(
            ticketId: 'T-ARC-1',
            phase: TicketPhase.archived,
          );
        };

      final conn = ConnectionBloc(
        storage: storage,
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() {
        session.close();
        detail.close();
        board.close();
        conn.close();
      });

      conn.add(const ConnectionRequested(hubUrl: hubUrl, token: 'tok-alice'));
      await _until(session, (s) => s.initialLoaded);

      // Hydrated archived summary must be on the board while archivedLoaded stays false.
      expect(board.archivedLoaded, isFalse);
      expect(board.state.summaryById('T-ARC-1')?.phase, TicketPhase.archived);
      expect(session.state.routerHistory.map((e) => e.ticketId), ['T-ARC-1']);

      // Timeline builder must treat T-ARC-1 as inactive (hiding its router card).
      final planAfterSync = buildRouterTimelinePlan(
        tickets: board.state.tickets,
        routerHistory: session.state.routerHistory,
        conversationItems: session.state.conversationItems,
        activitiesByTicket: board.state.activities,
      );
      expect(planAfterSync.activeHistory, isEmpty);

      // A hub.changed push refresh (includeArchived: false) must preserve T-ARC-1.
      transport.currentTickets = [
        const TicketSummary(
          id: 'T-ACT-1',
          shortName: 't-act-1',
          title: 'Updated active ticket',
          scope: 'acme/app',
          role: 'coder',
          phase: TicketPhase.working,
        ),
        archivedTicket,
      ];
      transport.emitHubChange('ticket', ticketId: 'T-ACT-1');
      await _until(
        board,
        (s) => s.summaryById('T-ACT-1')?.title == 'Updated active ticket',
      );
      expect(board.archivedLoaded, isFalse);
      expect(board.state.summaryById('T-ARC-1')?.phase, TicketPhase.archived);
      final planAfterPush = buildRouterTimelinePlan(
        tickets: board.state.tickets,
        routerHistory: session.state.routerHistory,
        conversationItems: session.state.conversationItems,
        activitiesByTicket: board.state.activities,
      );
      expect(planAfterPush.activeHistory, isEmpty);

      // Subsequent MainSessionPolled (even with conversationAdvanced = true)
      // must NOT re-poll updates or tickets(ticketIds:) for T-ARC-1.
      updatesRefs.clear();
      final queriesBeforePoll = transport.ticketQueryLog.length;
      transport.currentConversation = [
        ...transport.currentConversation,
        const ConversationItemView(
          id: 2,
          speaker: 'person',
          author: 'alice',
          text: 'unrelated chat',
          at: 2000,
        ),
      ];
      final pollDone = Completer<void>();
      session.add(MainSessionPolled(pollDone));
      await pollDone.future.timeout(const Duration(seconds: 3));

      expect(updatesRefs, isEmpty);
      final newTicketQueries = transport.ticketQueryLog.sublist(
        queriesBeforePoll,
      );
      expect(newTicketQueries.where((q) => q.ticketIds != null), isEmpty);
      expect(board.state.summaryById('T-ARC-1')?.phase, TicketPhase.archived);
    });

    test('reconcile and pollHistory catch transient active.tickets(ticketIds:) failures without aborting sync or poll', () async {
      final activeTicket = _workingTicket('T-ACT-1');
      const storedEntry = RouterChatEntry(
        requestId: 'req-arc-err',
        triggerId: 'gui:instruct:req-arc-err',
        text: 'archived ask',
        disposition: 'queued',
        ticketId: 'T-ARC-ERR',
        replyPreview: 'final reply',
        at: 1000,
      );

      final transport = _TrackedUpdatesTransport()
        ..currentTickets = [activeTicket]
        ..onTickets = () async {
          throw const SuperAgentApiException(503, 'transient tickets error');
        }
        ..onUpdates = (ref, after, activityAfter, waitMs) async {
          throw const SuperAgentApiException(503, 'transient updates error');
        };

      final sync = RouterSync();
      final repo = TransportTicketRepository(transport);

      // 1. reconcile() catches active.tickets(ticketIds:) error and preserves unverified stored entry.
      final reconciled = await sync.reconcile(
        repo,
        const [storedEntry],
        [activeTicket],
        const {},
      );
      expect(reconciled.history, const [storedEntry]);
      expect(reconciled.tickets, [activeTicket]);

      // 1b. reconcile() also preserves unverified stored entry when updates returns outcome: 'unknown'.
      transport.onUpdates = (ref, after, activityAfter, waitMs) async =>
          const TicketUpdatesSnapshot(outcome: 'unknown', settled: false);
      final reconciledUnknown = await sync.reconcile(
        repo,
        const [storedEntry],
        [activeTicket],
        const {},
      );
      expect(reconciledUnknown.history, const [storedEntry]);
      expect(reconciledUnknown.tickets, [activeTicket]);

      // 2. pollHistory() catches active.tickets(ticketIds:) error and preserves existing polledTickets.
      transport.onUpdates = (ref, after, activityAfter, waitMs) async =>
          const TicketUpdatesSnapshot(
            ticketId: 'T-ARC-ERR',
            phase: TicketPhase.archived,
          );
      final polled = await sync.pollHistory(
        repo,
        history: const [storedEntry],
        tickets: [activeTicket],
        activities: const {},
        previousTicketsById: {'T-ACT-1': activeTicket},
        openTicketId: null,
      );
      expect(polled.tickets, [activeTicket]);
      expect(polled.history.single.ticketId, 'T-ARC-ERR');
    });

    test('archiving a routerHistory ticket directly from Main Session keeps it archived on board and hides its RouterHistoryCard immediately', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      const hubUrl = 'http://127.0.0.1:7788';
      await storage.saveRouterHistory(hubUrl, const [
        RouterChatEntry(
          requestId: 'req-end-1',
          triggerId: 'gui:instruct:req-end-1',
          text: 'finish task',
          disposition: 'queued',
          ticketId: 'T-END-1',
          replyPreview: 'all done',
          at: 1000,
        ),
        RouterChatEntry(
          requestId: 'req-need-1',
          triggerId: 'gui:instruct:req-need-1',
          text: 'need approval',
          disposition: 'queued',
          ticketId: 'T-NEED-1',
          replyPreview: 'waiting for you',
          at: 1001,
        ),
      ]);

      const endedTicket = TicketSummary(
        id: 'T-END-1',
        shortName: 't-end-1',
        title: 'Ended router history ticket',
        phase: TicketPhase.ended,
        endedReason: 'merged',
      );
      const needsPersonTicket = TicketSummary(
        id: 'T-NEED-1',
        shortName: 't-need-1',
        title: 'Needs person router history ticket',
        phase: TicketPhase.personReview,
      );
      final otherTicket = _workingTicket('T-OTHER-1');

      final transport = _TrackedUpdatesTransport()
        ..currentTickets = [endedTicket, needsPersonTicket, otherTicket]
        ..currentConversation = const [
          ConversationItemView(
            id: 1,
            speaker: 'person',
            author: 'alice',
            triggerId: 'gui:instruct:req-end-1',
            text: 'finish task',
            at: 1000,
          ),
        ];

      final conn = ConnectionBloc(
        storage: storage,
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      final session = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
      );
      addTearDown(() {
        session.close();
        detail.close();
        board.close();
        conn.close();
      });

      conn.add(const ConnectionRequested(hubUrl: hubUrl, token: 'tok-alice'));
      await _until(session, (s) => s.initialLoaded);

      expect(board.shouldIncludeArchived, isFalse);
      expect(board.isTicketPinned('T-END-1'), isTrue);
      expect(board.isTicketPinned('T-NEED-1'), isTrue);
      expect(detail.state.openTicketId, isNull);

      // 1. Archive ended ticket directly from Main Session while Inspector is closed.
      final nonce1 = detail.state.actionOutcomeNonce;
      detail.add(
        const TicketArchiveRequested(ticketId: 'T-END-1', reason: 'done'),
      );
      await _until(detail, (s) => s.actionOutcomeNonce > nonce1);

      expect(board.state.summaryById('T-END-1')?.phase, TicketPhase.archived);
      expect(detail.state.openTicketId, isNull);
      expect(detail.state.ticket, isNull);
      final planAfterEndArchive = buildRouterTimelinePlan(
        tickets: board.state.tickets,
        routerHistory: session.state.routerHistory,
        conversationItems: session.state.conversationItems,
        activitiesByTicket: board.state.activities,
      );
      expect(planAfterEndArchive.activeHistory.map((e) => e.ticketId), [
        'T-NEED-1',
      ]);

      // 2. Open a different ticket in Inspector, then archive the needsPerson RouterHistoryCard.
      detail.add(const TicketPanelOpened('T-OTHER-1'));
      await _until(
        detail,
        (s) => s.openTicketId == 'T-OTHER-1' && !s.isLoading,
      );

      final nonce2 = detail.state.actionOutcomeNonce;
      detail.add(
        const TicketArchiveRequested(ticketId: 'T-NEED-1', reason: 'dismissed'),
      );
      await _until(detail, (s) => s.actionOutcomeNonce > nonce2);

      // Immediately after archive (without MainSessionPolled), board keeps both
      // tickets as archived, Inspector stays on T-OTHER-1, and activeHistory is empty.
      expect(board.state.summaryById('T-NEED-1')?.phase, TicketPhase.archived);
      expect(detail.state.openTicketId, 'T-OTHER-1');
      expect(detail.state.ticket?.id, 'T-OTHER-1');
      final planAfterNeedArchive = buildRouterTimelinePlan(
        tickets: board.state.tickets,
        routerHistory: session.state.routerHistory,
        conversationItems: session.state.conversationItems,
        activitiesByTicket: board.state.activities,
      );
      expect(planAfterNeedArchive.activeHistory, isEmpty);

      // Subsequent hub.changed push (includeArchived: false) continues preserving both.
      transport.emitHubChange('ticket', ticketId: 'T-OTHER-1');
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(board.state.summaryById('T-END-1')?.phase, TicketPhase.archived);
      expect(board.state.summaryById('T-NEED-1')?.phase, TicketPhase.archived);
      final planAfterPush = buildRouterTimelinePlan(
        tickets: board.state.tickets,
        routerHistory: session.state.routerHistory,
        conversationItems: session.state.conversationItems,
        activitiesByTicket: board.state.activities,
      );
      expect(planAfterPush.activeHistory, isEmpty);
    });
  });
}

class _RecordingUpdatesTransport extends FakeTransport {
  final void Function({
    required String ref,
    required int after,
    required int? activityAfter,
    required bool includeMessages,
    required int? inputsAfter,
  })
  onCall;

  _RecordingUpdatesTransport({required this.onCall});

  @override
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  }) {
    onCall(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      includeMessages: includeMessages,
      inputsAfter: inputsAfter,
    );
    return super.updates(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      waitMs: waitMs,
      includeInputs: includeInputs,
      includeMessages: includeMessages,
      inputsAfter: inputsAfter,
    );
  }
}
