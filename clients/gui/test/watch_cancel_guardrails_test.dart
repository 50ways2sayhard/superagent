import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/owner_watch_chips.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/cron/cron_watches_tab.dart';
import 'package:superagent_gui/features/governance/ui/integrations/watches_summary_card.dart';

import 'support/fake_transport.dart';

Widget _wrapApp(Widget child) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const [AppVisualTokens.light],
    ),
    home: FTheme(
      data: systemCjkLightDesktopTheme,
      child: FToaster(
        child: ActionToastHost(child: Scaffold(body: child)),
      ),
    ),
  );
}

class _ControlledCancelTransport extends FakeTransport {
  final Map<String, Completer<bool>> pendingCancels = {};
  final Set<String> failKeys = {};

  @override
  Future<bool> cancelWatch({required String id, String kind = 'watch'}) async {
    calls.add('watches/cancel:$kind:$id');
    final key = watchCancelKey(kind: kind, id: id);
    final completer = pendingCancels[key];
    if (completer != null) {
      await completer.future;
    }
    if (failKeys.contains(key)) {
      throw const SuperAgentApiException(403, 'forbidden');
    }
    if (kind == 'wakeup') {
      currentWakeups.removeWhere((w) => w.id == id);
    } else {
      currentWatches.removeWhere((w) => w.id == id);
    }
    return true;
  }
}

void main() {
  group('Watch and wakeup model canCancel parsing', () {
    test('ExternalWatchView.fromJson parses canCancel and defaults false', () {
      final omitted = ExternalWatchView.fromJson(const {
        'id': 'w-1',
        'ownerKind': 'plan',
        'ownerId': '10',
        'integrationId': 'gh',
        'mode': 'mcp_poll',
        'label': 'PR #1',
      });
      expect(omitted.canCancel, isFalse);
      expect(omitted.cancelKey, 'watch:w-1');

      final allowed = ExternalWatchView.fromJson(const {
        'id': 'w-2',
        'ownerKind': 'plan',
        'ownerId': '10',
        'integrationId': 'gh',
        'mode': 'webhook',
        'label': 'PR #2',
        'canCancel': true,
      });
      expect(allowed.canCancel, isTrue);

      final denied = ExternalWatchView.fromJson(const {
        'id': 'w-3',
        'ownerKind': 'user',
        'ownerId': 'alice',
        'integrationId': 'gh',
        'mode': 'webhook',
        'label': 'Main watch',
        'canCancel': false,
      });
      expect(denied.canCancel, isFalse);
    });

    test(
      'ScheduledWakeupView.fromJson parses canCancel and defaults false',
      () {
        final omitted = ScheduledWakeupView.fromJson(const {
          'id': 'wu-1',
          'ownerKind': 'plan',
          'ownerId': '10',
          'wakeKey': 'ci-recheck',
          'about': 'recheck',
          'wakeAt': 1700000000000,
        });
        expect(omitted.canCancel, isFalse);
        expect(omitted.cancelKey, 'wakeup:wu-1');

        final allowed = ScheduledWakeupView.fromJson(const {
          'id': 'wu-2',
          'ownerKind': 'ticket',
          'ownerId': 'T-1',
          'wakeKey': 'ci-recheck',
          'about': 'recheck',
          'wakeAt': 1700000000000,
          'canCancel': true,
        });
        expect(allowed.canCancel, isTrue);
      },
    );
  });

  group('GovernanceBloc _onWatchCancelled busy tracking', () {
    test('adds key to cancellingWatchKeys, ignores duplicates in flight, and clears on success', () async {
      final transport = _ControlledCancelTransport()
        ..currentWatches = [
          const ExternalWatchView(
            id: 'w-1',
            ownerKind: 'plan',
            ownerId: '7',
            integrationId: 'gh',
            mode: 'mcp_poll',
            label: 'PR #1',
            canCancel: true,
          ),
        ];
      final completer = Completer<bool>();
      transport.pendingCancels['watch:w-1'] = completer;

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final gov = GovernanceBloc(connection: conn);
      addTearDown(() {
        gov.close();
        conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok',
        ),
      );
      await gov.stream.firstWhere((s) => s.hasLoaded);

      final inFlightFuture = gov.stream.firstWhere(
        (s) => s.cancellingWatchKeys.contains('watch:w-1'),
      );
      gov.add(const GovernanceWatchCancelled(id: 'w-1', kind: 'watch'));
      final inFlightState = await inFlightFuture;
      expect(inFlightState.cancellingWatchKeys, contains('watch:w-1'));

      // Dispatch a duplicate event while the first request is still in flight.
      gov.add(const GovernanceWatchCancelled(id: 'w-1', kind: 'watch'));
      await Future<void>.delayed(Duration.zero);
      expect(
        transport.calls.where((c) => c == 'watches/cancel:watch:w-1').length,
        1,
      );

      final doneFuture = gov.stream.firstWhere(
        (s) =>
            !s.cancellingWatchKeys.contains('watch:w-1') &&
            s.lastSaveAction == 'watch.cancel',
      );
      completer.complete(true);
      final doneState = await doneFuture;
      expect(doneState.cancellingWatchKeys, isEmpty);
      expect(doneState.watches, isEmpty);
      expect(doneState.saveError, isNull);
    });

    test('clears cancellingWatchKeys and records error on failure', () async {
      final transport = _ControlledCancelTransport()
        ..currentWakeups = [
          const ScheduledWakeupView(
            id: 'wu-err',
            ownerKind: 'plan',
            ownerId: '7',
            wakeKey: 'recheck',
            about: 'check',
            wakeAt: 1798547000000,
            canCancel: true,
          ),
        ]
        ..failKeys.add('wakeup:wu-err');
      final completer = Completer<bool>();
      transport.pendingCancels['wakeup:wu-err'] = completer;

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final gov = GovernanceBloc(connection: conn);
      addTearDown(() {
        gov.close();
        conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok',
        ),
      );
      await gov.stream.firstWhere((s) => s.hasLoaded);

      final inFlightFuture = gov.stream.firstWhere(
        (s) => s.cancellingWatchKeys.contains('wakeup:wu-err'),
      );
      gov.add(const GovernanceWatchCancelled(id: 'wu-err', kind: 'wakeup'));
      await inFlightFuture;

      final errFuture = gov.stream.firstWhere(
        (s) =>
            !s.cancellingWatchKeys.contains('wakeup:wu-err') &&
            s.saveError != null,
      );
      completer.complete(false);
      final errState = await errFuture;
      expect(errState.cancellingWatchKeys, isEmpty);
      expect(errState.lastSaveAction, 'wakeup.cancel');
      expect(errState.saveError, isNotNull);
    });
  });

  group('Unified watch cancellation UI guardrails', () {
    testWidgets(
      'CronWatchesTab confirms before cancelling, hides when canCancel=false, and shows spinner in flight',
      (tester) async {
        final refNow = DateTime(2026, 12, 29, 20, 0);
        final cancelledWatches = <String>[];
        final cancelledWakeups = <String>[];

        final watches = const [
          ExternalWatchView(
            id: 'w-ok',
            ownerKind: 'plan',
            ownerId: '7',
            integrationId: 'gh',
            mode: 'mcp_poll',
            label: 'PR #418 CI',
            canCancel: true,
          ),
          ExternalWatchView(
            id: 'w-busy',
            ownerKind: 'ticket',
            ownerId: 'T-209',
            integrationId: 'pagerduty',
            mode: 'webhook',
            label: 'Alert Subscription',
            canCancel: true,
          ),
          ExternalWatchView(
            id: 'w-ro',
            ownerKind: 'user',
            ownerId: 'alice',
            integrationId: 'gh',
            mode: 'webhook',
            label: 'Main Target Watch',
            canCancel: false,
          ),
        ];
        final wakeups = [
          ScheduledWakeupView(
            id: 'wu-ok',
            ownerKind: 'plan',
            ownerId: '7',
            wakeKey: 'ci-pr-418-recheck',
            about: 'Recheck CI',
            wakeAt: refNow
                .add(const Duration(minutes: 12))
                .millisecondsSinceEpoch,
            canCancel: true,
          ),
          ScheduledWakeupView(
            id: 'wu-ro',
            ownerKind: 'plan',
            ownerId: '8',
            wakeKey: 'nightly-drift-check',
            about: 'Drift check',
            wakeAt: refNow
                .add(const Duration(minutes: 30))
                .millisecondsSinceEpoch,
            canCancel: false,
          ),
        ];

        await tester.pumpWidget(
          _wrapApp(
            SingleChildScrollView(
              child: CronWatchesTab(
                now: refNow,
                watches: watches,
                wakeups: wakeups,
                cancellingWatchKeys: const {'watch:w-busy'},
                onRefresh: () {},
                onCancelWatch: cancelledWatches.add,
                onCancelWakeup: cancelledWakeups.add,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // Items with canCancel: false render no cancel button.
        expect(
          find.byKey(const Key('shell.cron.watch.cancel.w-ro')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.cron.wakeup.cancel.wu-ro')),
          findsNothing,
        );

        // In-flight item shows disabled spinner and does not open dialog on tap.
        final busyBtn = find.byKey(const Key('shell.cron.watch.cancel.w-busy'));
        expect(busyBtn, findsOneWidget);
        expect(
          find.descendant(
            of: busyBtn,
            matching: find.byType(FCircularProgress),
          ),
          findsOneWidget,
        );
        await tester.tap(busyBtn, warnIfMissed: false);
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(cancelledWatches, isEmpty);

        // Clicking cancel opens dialog; cancelling dialog dispatches nothing.
        await tester.tap(
          find.byKey(const Key('shell.cron.wakeup.cancel.wu-ok')),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.textContaining('ci-pr-418-recheck'), findsWidgets);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(cancelledWakeups, isEmpty);

        // Confirming dialog dispatches the callback.
        await tester.tap(
          find.byKey(const Key('shell.cron.wakeup.cancel.wu-ok')),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(cancelledWakeups, ['wu-ok']);

        // Watch cancel confirmation flow.
        await tester.tap(find.byKey(const Key('shell.cron.watch.cancel.w-ok')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(cancelledWatches, ['w-ok']);
      },
    );

    testWidgets(
      'WatchesSummaryCard gates on canCancel (even when isAdmin=false), confirms, and renders in-flight spinner',
      (tester) async {
        final transport = _ControlledCancelTransport()
          ..currentWatches = [
            const ExternalWatchView(
              id: 'w-owner',
              ownerKind: 'plan',
              ownerId: '42',
              integrationId: 'gitlab',
              mode: 'mcp_poll',
              label: 'Owner Watch',
              canCancel: true,
            ),
            const ExternalWatchView(
              id: 'w-busy',
              ownerKind: 'plan',
              ownerId: '42',
              integrationId: 'gitlab',
              mode: 'mcp_poll',
              label: 'Busy Watch',
              canCancel: true,
            ),
            const ExternalWatchView(
              id: 'w-denied',
              ownerKind: 'user',
              ownerId: 'alice',
              integrationId: 'gitlab',
              mode: 'webhook',
              label: 'Readonly Watch',
              canCancel: false,
            ),
          ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() {
          gov.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'owner-tok',
          ),
        );
        await gov.stream.firstWhere((s) => s.hasLoaded);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapApp(
              WatchesSummaryCard(
                isAdmin: false,
                watches: transport.currentWatches,
                cancellingWatchKeys: const {'watch:w-busy'},
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // Non-admin owner with canCancel=true sees cancel button.
        expect(
          find.byKey(const Key('shell.integrations.watch.cancel.w-owner')),
          findsOneWidget,
        );
        // canCancel=false renders no cancel button.
        expect(
          find.byKey(const Key('shell.integrations.watch.cancel.w-denied')),
          findsNothing,
        );
        // In-flight item shows spinner.
        final busyBtn = find.byKey(
          const Key('shell.integrations.watch.cancel.w-busy'),
        );
        expect(
          find.descendant(
            of: busyBtn,
            matching: find.byType(FCircularProgress),
          ),
          findsOneWidget,
        );

        // Dismissing confirmation dialog dispatches no RPC.
        await tester.tap(
          find.byKey(const Key('shell.integrations.watch.cancel.w-owner')),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          transport.calls.where((c) => c.startsWith('watches/cancel:')),
          isEmpty,
        );

        // Confirming dispatches GovernanceWatchCancelled.
        await tester.tap(
          find.byKey(const Key('shell.integrations.watch.cancel.w-owner')),
        );
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(transport.calls, contains('watches/cancel:watch:w-owner'));
      },
    );

    testWidgets(
      'OwnerWatchChips gates on canCancel, confirms before cancelling, and shows in-flight spinner',
      (tester) async {
        final refNow = DateTime(2026, 12, 29, 20, 0);
        final cancelledWatches = <String>[];
        final cancelledWakeups = <String>[];

        await tester.pumpWidget(
          _wrapApp(
            OwnerWatchChips(
              now: refNow,
              stripKey: const Key('test.chips'),
              cancellingWatchKeys: const {'watch:w-busy'},
              watches: const [
                ExternalWatchView(
                  id: 'w-ok',
                  ownerKind: 'plan',
                  ownerId: '7',
                  integrationId: 'gh',
                  mode: 'mcp_poll',
                  label: 'PR #42',
                  canCancel: true,
                ),
                ExternalWatchView(
                  id: 'w-busy',
                  ownerKind: 'plan',
                  ownerId: '7',
                  integrationId: 'gh',
                  mode: 'mcp_poll',
                  label: 'PR #43',
                  canCancel: true,
                ),
                ExternalWatchView(
                  id: 'w-ro',
                  ownerKind: 'plan',
                  ownerId: '7',
                  integrationId: 'gh',
                  mode: 'webhook',
                  label: 'PR #44',
                  canCancel: false,
                ),
              ],
              wakeups: [
                ScheduledWakeupView(
                  id: 'wu-ok',
                  ownerKind: 'plan',
                  ownerId: '7',
                  wakeKey: 'ci-check',
                  about: 'Check CI',
                  wakeAt: refNow
                      .add(const Duration(minutes: 15))
                      .millisecondsSinceEpoch,
                  canCancel: true,
                ),
                ScheduledWakeupView(
                  id: 'wu-ro',
                  ownerKind: 'plan',
                  ownerId: '7',
                  wakeKey: 'readonly-check',
                  about: 'Readonly',
                  wakeAt: refNow
                      .add(const Duration(minutes: 20))
                      .millisecondsSinceEpoch,
                  canCancel: false,
                ),
              ],
              cancelWatchKeyPrefix: 'test.chip.watch',
              cancelWakeupKeyPrefix: 'test.chip.wakeup',
              onCancelWatch: cancelledWatches.add,
              onCancelWakeup: cancelledWakeups.add,
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        // Items with canCancel: false render no cancel icon.
        expect(find.byKey(const Key('test.chip.watch.w-ro')), findsNothing);
        expect(find.byKey(const Key('test.chip.wakeup.wu-ro')), findsNothing);

        // In-flight chip renders FCircularProgress and ignores tap.
        final busyChipCancel = find.byKey(const Key('test.chip.watch.w-busy'));
        expect(busyChipCancel, findsOneWidget);
        expect(
          find.descendant(
            of: busyChipCancel,
            matching: find.byType(FCircularProgress),
          ),
          findsOneWidget,
        );
        await tester.tap(busyChipCancel, warnIfMissed: false);
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);

        // Cancelling dialog dispatches nothing.
        await tester.tap(find.byKey(const Key('test.chip.watch.w-ok')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(cancelledWatches, isEmpty);

        // Confirming dialog dispatches callback.
        await tester.tap(find.byKey(const Key('test.chip.watch.w-ok')));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(cancelledWatches, ['w-ok']);

        await tester.tap(find.byKey(const Key('test.chip.wakeup.wu-ok')));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(cancelledWakeups, ['wu-ok']);
      },
    );
  });
}
