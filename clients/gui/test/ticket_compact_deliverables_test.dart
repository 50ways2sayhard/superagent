import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/artifact_detail_dialog.dart';
import 'package:superagent_ui/superagent_ui.dart';

import 'support/fake_transport.dart';

class _GatedBodyTransport extends FakeTransport {
  Completer<List<DeliverableView>>? nextBodyFetchGate;

  _GatedBodyTransport({super.initialTickets});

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
    final result = await super.deliverables(
      ticketId: ticketId,
      planId: planId,
      project: project,
      query: query,
      limit: limit,
      includeBody: includeBody,
      reportId: reportId,
    );
    if (reportId != null && includeBody == true && nextBodyFetchGate != null) {
      final gate = nextBodyFetchGate!;
      nextBodyFetchGate = null;
      return gate.future;
    }
    return result;
  }
}

Future<({ConnectionBloc conn, TicketBoardCubit board, TicketDetailBloc detail})>
_setupConnected(FakeTransport transport) async {
  final conn = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => transport,
  );
  final board = TicketBoardCubit(connection: conn);
  final detail = TicketDetailBloc(connection: conn, board: board);
  addTearDown(() async {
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
  await conn.stream.firstWhere((s) => s.phase == HubConnectionPhase.connected);
  return (conn: conn, board: board, detail: detail);
}

TicketSummary _ticket(String id, {String title = 'Ticket'}) => TicketSummary(
  id: id,
  shortName: id,
  title: '$title $id',
  phase: TicketPhase.ended,
  createdAt: 1000,
  updatedAt: 2000,
);

void main() {
  group('TicketDetailBloc compact per-ticket deliverables', () {
    test('_loadTicket passes includeBody: false on ticket open and refresh, and caches compact deliverables in snapshotCache', () async {
      final transport = FakeTransport(
        initialTickets: [
          _ticket('T-101', title: 'Alpha'),
          _ticket('T-102', title: 'Beta'),
        ],
      );
      transport.currentDeliverables = const [
        DeliverableView(
          reportId: 101,
          ticketId: 'T-101',
          ticketTitle: 'Alpha T-101',
          assignmentId: 'A-101',
          role: 'coder',
          status: 'ready',
          kind: 'report',
          title: 'Large Audit Report',
          body: 'Full markdown body that must not be fetched on ticket open.',
          diffTargets: [
            GitDiffTarget(
              repoPath: '/repos/acme/app',
              scope: 'compare',
              sourceRef: 'main',
              targetRef: 'feat/compact',
            ),
          ],
          at: 1000,
        ),
        DeliverableView(
          reportId: 201,
          ticketId: 'T-102',
          ticketTitle: 'Beta T-102',
          assignmentId: 'A-201',
          role: 'coder',
          status: 'ready',
          kind: 'report',
          title: 'Second Ticket Report',
          body: 'Second ticket full body.',
          at: 1500,
        ),
      ];

      final (:conn, :board, :detail) = await _setupConnected(transport);

      // Open T-101 -> must request deliverables(ticketId: 'T-101', includeBody: false).
      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );

      final openCalls = transport.deliverablesCalls
          .where((c) => c.ticketId == 'T-101')
          .toList();
      expect(openCalls, hasLength(1));
      expect(openCalls.single.includeBody, isFalse);

      expect(detail.state.deliverables, hasLength(1));
      expect(detail.state.deliverables.single.reportId, 101);
      expect(detail.state.deliverables.single.body, isNull);
      expect(detail.state.deliverables.single.hasBody, isTrue);
      expect(detail.state.deliverables.single.diffTargets, hasLength(1));
      expect(detail.state.deliverableBodies, isEmpty);

      // Refresh T-101 -> must also request includeBody: false.
      transport.deliverablesCalls.clear();
      transport.ticketMessages['T-101'] = const [
        TicketMessage(id: 1, body: 'refreshed', at: 1500),
      ];
      final refreshDone = detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && s.messages.length == 1,
      );
      detail.add(const TicketRefreshRequested('T-101'));
      await refreshDone;

      final refreshCalls = transport.deliverablesCalls
          .where((c) => c.ticketId == 'T-101')
          .toList();
      expect(refreshCalls, hasLength(1));
      expect(refreshCalls.single.includeBody, isFalse);
      expect(detail.state.deliverables.single.body, isNull);
      expect(detail.state.deliverables.single.hasBody, isTrue);

      // Switch to T-102 and back to T-101 -> snapshotCache restores compact deliverables (body == null).
      detail.add(const TicketPanelOpened('T-102'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-102' && !s.isLoading,
      );
      expect(detail.state.deliverables.single.reportId, 201);
      expect(detail.state.deliverables.single.body, isNull);
      expect(detail.state.deliverables.single.hasBody, isTrue);

      // Re-opening T-101 hydrates synchronously from _snapshotCache before reload completes.
      final statesOnReopen = <TicketDetailState>[];
      final sub = detail.stream.listen(statesOnReopen.add);
      addTearDown(sub.cancel);
      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );
      expect(statesOnReopen, isNotEmpty);
      for (final s in statesOnReopen.where((s) => s.openTicketId == 'T-101')) {
        expect(s.deliverables.single.body, isNull);
        expect(s.deliverables.single.hasBody, isTrue);
      }
    });

    test('_reload preserves fresh _deliverableBodyCache entries, evicts stale entries when at increases, and keeps other tickets intact', () async {
      final transport = FakeTransport(
        initialTickets: [
          _ticket('T-101', title: 'Alpha'),
          _ticket('T-102', title: 'Beta'),
        ],
      );
      transport.currentDeliverables = const [
        DeliverableView(
          reportId: 101,
          ticketId: 'T-101',
          ticketTitle: 'Alpha T-101',
          assignmentId: 'A-101',
          role: 'coder',
          status: 'ready',
          kind: 'report',
          title: 'Ticket A Report',
          body: 'Version 1 of Ticket A body',
          at: 1000,
        ),
        DeliverableView(
          reportId: 201,
          ticketId: 'T-102',
          ticketTitle: 'Beta T-102',
          assignmentId: 'A-201',
          role: 'coder',
          status: 'ready',
          kind: 'report',
          title: 'Ticket B Report',
          body: 'Ticket B cached body',
          at: 1000,
        ),
      ];

      final (:conn, :board, :detail) = await _setupConnected(transport);

      // Open T-101 and fetch body for report 101.
      detail.add(const TicketPanelOpened('T-101'));
      await detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && !s.isLoading,
      );
      detail.add(const DeliverableBodyRequested(101, expectedAt: 1000));
      await detail.stream.firstWhere(
        (s) => s.deliverableBodies[101] == 'Version 1 of Ticket A body',
      );

      // Also cache body for T-102's report 201.
      detail.add(const DeliverableBodyRequested(201, expectedAt: 1000));
      await detail.stream.firstWhere(
        (s) => s.deliverableBodies[201] == 'Ticket B cached body',
      );

      // Reload T-101 with unchanged timestamp (at: 1000) -> both 101 and 201 preserved.
      transport.deliverablesCalls.clear();
      transport.ticketMessages['T-101'] = const [
        TicketMessage(id: 1, body: 'reloaded-unchanged', at: 1500),
      ];
      final reloadDone = detail.stream.firstWhere(
        (s) => s.openTicketId == 'T-101' && s.messages.length == 1,
      );
      detail.add(const TicketRefreshRequested('T-101'));
      await reloadDone;

      expect(
        transport.deliverablesCalls
            .where((c) => c.ticketId == 'T-101')
            .single
            .includeBody,
        isFalse,
      );
      expect(detail.state.deliverableBodies[101], 'Version 1 of Ticket A body');
      expect(detail.state.deliverableBodyAt[101], 1000);
      expect(detail.state.deliverableBodies[201], 'Ticket B cached body');
      expect(detail.state.deliverableBodyAt[201], 1000);

      // Requesting 101 again with expectedAt: 1000 hits cache -> zero extra RPC calls.
      transport.deliverablesCalls.clear();
      detail.add(const DeliverableBodyRequested(101, expectedAt: 1000));
      await pumpEventQueue();
      expect(transport.deliverablesCalls, isEmpty);

      // Advance report 101's timestamp to 2000 and reload T-101 -> evicts 101, preserves 201.
      transport.currentDeliverables = const [
        DeliverableView(
          reportId: 101,
          ticketId: 'T-101',
          ticketTitle: 'Alpha T-101',
          assignmentId: 'A-101',
          role: 'coder',
          status: 'ready',
          kind: 'report',
          title: 'Ticket A Report',
          body: 'Version 2 of Ticket A body',
          at: 2000,
        ),
        DeliverableView(
          reportId: 201,
          ticketId: 'T-102',
          ticketTitle: 'Beta T-102',
          assignmentId: 'A-201',
          role: 'coder',
          status: 'ready',
          kind: 'report',
          title: 'Ticket B Report',
          body: 'Ticket B cached body',
          at: 1000,
        ),
      ];

      transport.deliverablesCalls.clear();
      detail.add(const TicketRefreshRequested('T-101'));
      await detail.stream.firstWhere(
        (s) => !s.deliverableBodies.containsKey(101),
      );

      expect(detail.state.deliverableBodies.containsKey(101), isFalse);
      expect(detail.state.deliverableBodyAt.containsKey(101), isFalse);
      // Ticket B's cached body must NOT be evicted.
      expect(detail.state.deliverableBodies[201], 'Ticket B cached body');
      expect(detail.state.deliverableBodyAt[201], 1000);

      // Requesting 101 now fetches Version 2 with includeBody: true.
      transport.deliverablesCalls.clear();
      detail.add(const DeliverableBodyRequested(101, expectedAt: 2000));
      await detail.stream.firstWhere(
        (s) => s.deliverableBodies[101] == 'Version 2 of Ticket A body',
      );
      expect(transport.deliverablesCalls, hasLength(1));
      expect(transport.deliverablesCalls.single.reportId, 101);
      expect(transport.deliverablesCalls.single.includeBody, isTrue);
      expect(transport.deliverablesCalls.single.limit, 1);
    });

    testWidgets(
      'opening a compact ticket deliverable in ArtifactDetailDialog dispatches DeliverableBodyRequested, renders fetched body, and reuses cache on repeat open',
      (tester) async {
        final transport = _GatedBodyTransport(
          initialTickets: [_ticket('T-101', title: 'Alpha')],
        );
        const fullDeliverable = DeliverableView(
          reportId: 701,
          ticketId: 'T-101',
          ticketTitle: 'Alpha T-101',
          assignmentId: 'A-701',
          role: 'coder',
          status: 'ready',
          kind: 'report',
          title: 'Compact Ticket Report',
          body: 'Fetched on-demand markdown body for T-101.',
          at: 3000,
        );
        transport.currentDeliverables = const [fullDeliverable];

        final (:conn, :board, :detail) = await _setupConnected(transport);

        detail.add(const TicketPanelOpened('T-101'));
        await detail.stream.firstWhere(
          (s) => s.openTicketId == 'T-101' && !s.isLoading,
        );

        final compactDeliverable = detail.state.deliverables.single;
        expect(compactDeliverable.body, isNull);
        expect(compactDeliverable.hasBody, isTrue);

        final bodyGate = Completer<List<DeliverableView>>();
        transport.nextBodyFetchGate = bodyGate;
        transport.deliverablesCalls.clear();

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.light().copyWith(
              extensions: const [AppVisualTokens.light],
            ),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider<ConnectionBloc>.value(value: conn),
                  BlocProvider<TicketBoardCubit>.value(value: board),
                  BlocProvider<TicketDetailBloc>.value(value: detail),
                ],
                child: Builder(
                  builder: (context) => Center(
                    child: SaButton.custom(
                      key: const Key('open.compact.artifact'),
                      onPressed: () =>
                          showArtifactDetailDialog(context, compactDeliverable),
                      child: const Text('Open Deliverable'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        // Open dialog -> dispatches DeliverableBodyRequested with includeBody: true.
        await tester.tap(find.byKey(const Key('open.compact.artifact')));
        await tester.pump();
        await tester.pump();

        expect(find.byKey(const Key('shell.artifactDialog')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.artifactDialog.loadingBody')),
          findsOneWidget,
        );
        expect(transport.deliverablesCalls, hasLength(1));
        expect(transport.deliverablesCalls.single.reportId, 701);
        expect(transport.deliverablesCalls.single.includeBody, isTrue);
        expect(transport.deliverablesCalls.single.limit, 1);

        // Complete the body fetch -> renders the fetched body.
        bodyGate.complete(const [fullDeliverable]);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.artifactDialog.loadingBody')),
          findsNothing,
        );
        expect(
          find.textContaining('Fetched on-demand markdown body for T-101.'),
          findsOneWidget,
        );

        // Close and reopen -> reuses _deliverableBodyCache with zero extra RPC calls.
        await tester.tap(find.byKey(const Key('shell.artifactDialog.close')));
        await tester.pumpAndSettle();

        transport.deliverablesCalls.clear();
        await tester.tap(find.byKey(const Key('open.compact.artifact')));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Fetched on-demand markdown body for T-101.'),
          findsOneWidget,
        );
        expect(transport.deliverablesCalls, isEmpty);
      },
    );
  });
}
