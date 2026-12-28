import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/config/app_defaults.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/data/sync/hub_sync_coordinator.dart';

import 'support/fake_repositories.dart';

void main() {
  test(
    'HubSyncCoordinator tracks syncGeneration and resets on disconnect',
    () async {
      final port = FakeConnectionSessionPort();
      addTearDown(port.dispose);

      final syncs = <({int gen, bool fresh})>[];
      var resets = 0;

      final coordinator = HubSyncCoordinator(
        sessionPort: port,
        onSync: (session, {required fresh}) {
          syncs.add((gen: session.syncGeneration, fresh: fresh));
        },
        onReset: () => resets++,
      );
      addTearDown(coordinator.dispose);

      expect(syncs, isEmpty);
      expect(resets, 0);

      port.connect(syncGeneration: 1);
      await pumpEventQueue();
      expect(syncs, [(gen: 1, fresh: true)]);

      // Same generation does not re-trigger sync.
      port.connect(syncGeneration: 1);
      await pumpEventQueue();
      expect(syncs.length, 1);

      // Bumped generation triggers a non-fresh sync.
      port.connect(syncGeneration: 2);
      await pumpEventQueue();
      expect(syncs, [(gen: 1, fresh: true), (gen: 2, fresh: false)]);

      // Disconnect triggers onReset once; subsequent reconnect is fresh again.
      port.disconnect();
      await pumpEventQueue();
      expect(resets, 1);

      port.connect(syncGeneration: 3);
      await pumpEventQueue();
      expect(syncs.last, (gen: 3, fresh: true));
    },
  );

  test(
    'HubSyncCoordinator filters remote + local changes and coalesces refreshes',
    () async {
      final port = FakeConnectionSessionPort(
        connected: true,
        syncGeneration: 1,
      );
      addTearDown(port.dispose);

      final firstFetch = Completer<void>();
      var refreshCount = 0;
      final seenKinds = <String>[];

      final coordinator = HubSyncCoordinator(
        sessionPort: port,
        onSync: (_, {required fresh}) {},
        onReset: () {},
        changeFilter: (ev) => ev.kind == 'ticket' || ev.kind == 'snooze',
        onChange: (ev, _) => seenKinds.add(ev.kind),
        onRefresh: (_) async {
          refreshCount++;
          if (refreshCount == 1) {
            await firstFetch.future;
          }
        },
      );
      addTearDown(coordinator.dispose);

      // Ignored event does not trigger refresh.
      port.emitRemoteChange(const HubChangeEvent(kind: 'roles'));
      await pumpEventQueue();
      expect(seenKinds, isEmpty);
      expect(refreshCount, 0);

      // Burst of 3 matching remote + local events coalesces into 1 in-flight + 1 trailing rerun.
      port.emitRemoteChange(
        const HubChangeEvent(kind: 'ticket', ticketId: 'T-1'),
      );
      port.emitLocalChange(
        const HubChangeEvent(kind: 'snooze', ticketId: 'T-1'),
      );
      port.emitRemoteChange(
        const HubChangeEvent(kind: 'ticket', ticketId: 'T-2'),
      );
      await pumpEventQueue();
      expect(seenKinds, ['ticket', 'snooze', 'ticket']);
      expect(refreshCount, 1);

      firstFetch.complete();
      await pumpEventQueue();
      expect(refreshCount, 2);
    },
  );

  test(
    'HubSyncCoordinator cancels periodic poll timer cleanly on dispose',
    () async {
      final port = FakeConnectionSessionPort(
        connected: true,
        syncGeneration: 1,
      );
      addTearDown(port.dispose);

      var polls = 0;
      final coordinator = HubSyncCoordinator(
        sessionPort: port,
        onSync: (_, {required fresh}) {},
        onReset: () {},
        pollInterval: const Duration(milliseconds: 20),
        onPoll: (_) => polls++,
      );

      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(polls, greaterThanOrEqualTo(1));

      await coordinator.dispose();
      final afterDispose = polls;
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(polls, afterDispose);
    },
  );

  testWidgets(
    'HubSyncCoordinator never overlaps onPoll calls under a 4-second simulated Hub delay',
    (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final port = FakeConnectionSessionPort(
        connected: true,
        isWebSocketConnected: false,
        syncGeneration: 1,
      );

      var polls = 0;
      var inFlight = 0;
      var maxConcurrent = 0;
      final coordinator = HubSyncCoordinator(
        sessionPort: port,
        onSync: (_, {required fresh}) {},
        onReset: () {},
        pollInterval: AppDefaults.defaultPollInterval,
        onPoll: (_) async {
          polls++;
          inFlight++;
          if (inFlight > maxConcurrent) {
            maxConcurrent = inFlight;
          }
          try {
            await Future<void>.delayed(const Duration(seconds: 4));
          } finally {
            inFlight--;
          }
        },
      );

      // t=3s: poll #1 starts (will run for 4s until t=7s).
      await tester.pump(const Duration(seconds: 3));
      expect(polls, 1);
      expect(inFlight, 1);
      expect(maxConcurrent, 1);

      // t=6s: with Timer.periodic this would have started a 2nd concurrent
      // call; single-shot rescheduling waits until poll #1 completes.
      await tester.pump(const Duration(seconds: 3));
      expect(polls, 1);
      expect(inFlight, 1);
      expect(maxConcurrent, 1);

      // t=7s: poll #1 finishes; next single-shot timer is armed for t=10s.
      await tester.pump(const Duration(seconds: 1));
      expect(inFlight, 0);
      expect(polls, 1);

      // t=10s: poll #2 starts cleanly with zero overlap.
      await tester.pump(const Duration(seconds: 3));
      expect(polls, 2);
      expect(inFlight, 1);
      expect(maxConcurrent, 1);

      // Let poll #2 settle before disposing.
      await tester.pump(const Duration(seconds: 4));
      unawaited(coordinator.dispose());
      unawaited(port.dispose());
    },
  );

  testWidgets(
    'HubSyncCoordinator switches between relaxed connectedPollInterval and fast fallback interval on WebSocket changes',
    (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final port = FakeConnectionSessionPort(
        connected: true,
        isWebSocketConnected: true,
        syncGeneration: 1,
      );

      var polls = 0;
      final coordinator = HubSyncCoordinator(
        sessionPort: port,
        onSync: (_, {required fresh}) {},
        onReset: () {},
        pollInterval: AppDefaults.defaultPollInterval,
        connectedPollInterval: AppDefaults.defaultConnectedPollInterval,
        onPoll: (_) => polls++,
      );

      // WS healthy: relaxed 20s catch-up interval.
      await tester.pump(const Duration(seconds: 19));
      expect(polls, 0);
      await tester.pump(const Duration(seconds: 1));
      expect(polls, 1);

      // WS drops: immediately switches to 3s fallback interval.
      port.setWebSocketConnected(false);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(polls, 2);
      await tester.pump(const Duration(seconds: 3));
      expect(polls, 3);

      // WS reconnects: switches back to 20s relaxed interval.
      port.setWebSocketConnected(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 19));
      expect(polls, 3);
      await tester.pump(const Duration(seconds: 1));
      expect(polls, 4);

      unawaited(coordinator.dispose());
      unawaited(port.dispose());
    },
  );

  testWidgets(
    'HubSyncCoordinator pauses polling in background and runs one immediate catch-up poll on resume',
    (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final port = FakeConnectionSessionPort(
        connected: true,
        isWebSocketConnected: false,
        isForeground: true,
        syncGeneration: 1,
      );

      var polls = 0;
      final coordinator = HubSyncCoordinator(
        sessionPort: port,
        onSync: (_, {required fresh}) {},
        onReset: () {},
        pollInterval: AppDefaults.defaultPollInterval,
        onPoll: (_) => polls++,
      );

      await tester.pump(const Duration(seconds: 3));
      expect(polls, 1);

      // Enter background: zero polls fire while backgrounded.
      port.setForeground(false);
      await tester.pump();
      await tester.pump(const Duration(seconds: 30));
      expect(polls, 1);

      // Return to foreground: one immediate catch-up poll, then regular cadence.
      port.setForeground(true);
      await tester.pump();
      expect(polls, 2);

      await tester.pump(const Duration(seconds: 3));
      expect(polls, 3);

      unawaited(coordinator.dispose());
      unawaited(port.dispose());
    },
  );

  testWidgets(
    'HubSyncCoordinator with null pollInterval never polls on resume',
    (tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final port = FakeConnectionSessionPort(
        connected: true,
        isForeground: true,
        syncGeneration: 1,
      );

      var polls = 0;
      final coordinator = HubSyncCoordinator(
        sessionPort: port,
        onSync: (_, {required fresh}) {},
        onReset: () {},
        pollInterval: null,
        onPoll: (_) => polls++,
      );

      port.setForeground(false);
      await tester.pump();
      port.setForeground(true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 30));
      expect(polls, 0);

      unawaited(coordinator.dispose());
      unawaited(port.dispose());
    },
  );
}
