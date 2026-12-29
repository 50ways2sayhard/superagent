import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/checkpoint_rewind_dialog.dart';

import 'support/fake_transport.dart';

void main() {
  group('Ticket checkpoint DTOs', () {
    test('parses TicketCheckpointsSnapshot and TicketRewindResult', () {
      final snapshot = TicketCheckpointsSnapshot.fromJson({
        'ticketId': 'T-1234abcd',
        'isGitWorkspace': true,
        'hasUncommittedChanges': true,
        'checkpoints': [
          {
            'id': 'cp_1',
            'ticketId': 'T-1234abcd',
            'assignmentId': 'A-1',
            'ref': 'refs/superagent/checkpoints/T-1234abcd/cp_1',
            'kind': 'turn',
            'filesChanged': true,
            'createdAt': 1730000000000,
          },
          {
            'id': 'cp_2',
            'ticketId': 'T-1234abcd',
            'ref': 'refs/superagent/checkpoints/T-1234abcd/cp_2',
            'kind': 'pre_rewind',
            'createdAt': 1730000005000,
          },
        ],
      });

      expect(snapshot.ticketId, 'T-1234abcd');
      expect(snapshot.isGitWorkspace, true);
      expect(snapshot.hasUncommittedChanges, true);
      expect(snapshot.checkpoints, hasLength(2));
      expect(snapshot.checkpoints[0].isPreRewind, false);
      expect(snapshot.checkpoints[0].filesChanged, true);
      expect(snapshot.checkpoints[1].isPreRewind, true);

      final rewind = TicketRewindResult.fromJson({
        'ticketId': 'T-1234abcd',
        'restoredCheckpoint': {
          'id': 'cp_1',
          'ticketId': 'T-1234abcd',
          'ref': 'refs/superagent/checkpoints/T-1234abcd/cp_1',
          'kind': 'turn',
          'createdAt': 1730000000000,
        },
        'safetyCheckpoint': {
          'id': 'cp_safety',
          'ticketId': 'T-1234abcd',
          'ref': 'refs/superagent/checkpoints/T-1234abcd/cp_safety',
          'kind': 'pre_rewind',
          'createdAt': 1730000010000,
        },
      });
      expect(rewind.restoredCheckpoint.id, 'cp_1');
      expect(rewind.safetyCheckpoint.isPreRewind, true);
    });
  });

  group('CheckpointRewindDialog & TicketDetailBloc', () {
    Future<
      ({
        FakeTransport fake,
        ConnectionBloc conn,
        TicketBoardCubit board,
        TicketDetailBloc detail,
      })
    >
    setupBlocs(WidgetTester tester, {required TicketSummary ticket}) async {
      final fake = FakeTransport();
      fake.currentTickets = [ticket];
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:8787',
          token: 'test-token',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      detail.add(TicketPanelOpened(ticket.id));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      addTearDown(() async {
        await detail.close();
        await board.close();
        await conn.close();
      });

      return (fake: fake, conn: conn, board: board, detail: detail);
    }

    Widget buildHost({
      required TicketDetailBloc detail,
      required TicketSummary ticket,
    }) {
      return MaterialApp(
        theme: ThemeData(extensions: const [AppVisualTokens.light]),
        home: FTheme(
          data: systemCjkLightDesktopTheme,
          child: BlocProvider<TicketDetailBloc>.value(
            value: detail,
            child: Builder(
              builder: (ctx) => Center(
                child: FButton(
                  key: const Key('test.openRewind'),
                  onPress: () =>
                      showCheckpointRewindDialog(ctx, ticket: ticket),
                  child: const Text('回退'),
                ),
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('lists checkpoints and restores selected checkpoint', (
      tester,
    ) async {
      const ticket = TicketSummary(
        id: 'T-cp1',
        shortName: 'cp-demo',
        phase: TicketPhase.personReview,
      );
      final env = await setupBlocs(tester, ticket: ticket);
      env.fake.checkpointsByTicket['T-cp1'] = const TicketCheckpointsSnapshot(
        ticketId: 'T-cp1',
        isGitWorkspace: true,
        hasUncommittedChanges: true,
        checkpoints: [
          TicketCheckpointView(
            id: 'cp_turn_1',
            ticketId: 'T-cp1',
            assignmentId: 'A-1',
            ref: 'refs/superagent/checkpoints/T-cp1/cp_turn_1',
            kind: 'turn',
            filesChanged: true,
            createdAt: 1730000000000,
          ),
        ],
      );

      await tester.pumpWidget(buildHost(detail: env.detail, ticket: ticket));
      await tester.tap(find.byKey(const Key('test.openRewind')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell.rewindDialog')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.rewindDialog.item.cp_turn_1')),
        findsOneWidget,
      );

      await tester.tap(
        find.byKey(const Key('shell.rewindDialog.restore.cp_turn_1')),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('暂存区'), findsOneWidget);
      expect(find.textContaining('git status'), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('shell.rewindDialog.confirmRestore')),
      );
      await tester.pumpAndSettle();

      expect(env.fake.calls, contains('tickets/rewind:T-cp1:cp_turn_1'));
      expect(env.detail.state.lastActionOutcome?.kind, TicketActionKind.rewind);
      expect(env.detail.state.lastActionOutcome?.succeeded, true);
      expect(env.detail.state.checkpoints.length, 2);
      expect(env.detail.state.checkpoints.first.isPreRewind, true);
    });

    testWidgets('explains clearly when workspace is not a Git repository', (
      tester,
    ) async {
      const ticket = TicketSummary(
        id: 'T-nogit',
        shortName: 'scratch',
        phase: TicketPhase.personReview,
      );
      final env = await setupBlocs(tester, ticket: ticket);
      env.fake.checkpointsByTicket['T-nogit'] = const TicketCheckpointsSnapshot(
        ticketId: 'T-nogit',
        isGitWorkspace: false,
        hasUncommittedChanges: false,
        checkpoints: [],
      );

      await tester.pumpWidget(buildHost(detail: env.detail, ticket: ticket));
      await tester.tap(find.byKey(const Key('test.openRewind')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.rewindDialog.nonGitNotice')),
        findsOneWidget,
      );
    });

    testWidgets('warns and disables restore when ticket is actively working', (
      tester,
    ) async {
      const ticket = TicketSummary(
        id: 'T-busy',
        shortName: 'busy',
        phase: TicketPhase.working,
      );
      final env = await setupBlocs(tester, ticket: ticket);
      env.fake.checkpointsByTicket['T-busy'] = const TicketCheckpointsSnapshot(
        ticketId: 'T-busy',
        isGitWorkspace: true,
        hasUncommittedChanges: false,
        checkpoints: [
          TicketCheckpointView(
            id: 'cp_busy_1',
            ticketId: 'T-busy',
            ref: 'refs/superagent/checkpoints/T-busy/cp_busy_1',
            kind: 'turn',
            createdAt: 1730000000000,
          ),
        ],
      );

      await tester.pumpWidget(buildHost(detail: env.detail, ticket: ticket));
      await tester.tap(find.byKey(const Key('test.openRewind')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.rewindDialog.workingWarning')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const Key('shell.rewindDialog.restore.cp_busy_1')),
      );
      await tester.pumpAndSettle();
      // Confirm dialog must not open because restore button is disabled while working.
      expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
    });
  });
}
