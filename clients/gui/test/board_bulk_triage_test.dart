import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/board/board_stage.dart';

import 'support/fake_transport.dart';

void main() {
  Future<({FakeTransport fake, ConnectionBloc conn, TicketBoardCubit board})>
  createConnectedBoard(List<TicketSummary> tickets) async {
    final fake = FakeTransport();
    fake.currentTickets = List<TicketSummary>.from(tickets);
    final conn = ConnectionBloc(
      clientFactory: ({required baseUrl, required token}) => fake,
    );
    conn.add(
      const ConnectionRequested(hubUrl: 'http://localhost:7788', token: 'tok'),
    );
    await conn.stream.firstWhere((s) => s.isConnected);
    final board = TicketBoardCubit(connection: conn);
    await board.refresh();
    return (fake: fake, conn: conn, board: board);
  }

  group('TicketBoardCubit multi-select & bulk triage', () {
    const sampleTickets = [
      TicketSummary(
        id: 'T-1',
        shortName: 'task-1',
        title: 'Task 1',
        phase: TicketPhase.ended,
        endedReason: 'ready',
      ),
      TicketSummary(
        id: 'T-2',
        shortName: 'task-2',
        title: 'Task 2',
        phase: TicketPhase.working,
      ),
      TicketSummary(
        id: 'T-3',
        shortName: 'task-3',
        title: 'Task 3',
        phase: TicketPhase.personReview,
      ),
      TicketSummary(
        id: 'T-4',
        shortName: 'task-4',
        title: 'Task 4',
        phase: TicketPhase.ended,
        endedReason: 'ready',
      ),
    ];

    test(
      'supports toggle, range select, select all, clear, and refresh prune',
      () async {
        final env = await createConnectedBoard(sampleTickets);
        addTearDown(() async {
          await env.board.close();
          await env.conn.close();
        });

        final visibleOrder = ['T-1', 'T-2', 'T-3', 'T-4'];
        env.board.toggleTicketSelection('T-1');
        expect(env.board.state.selectedTicketIds, {'T-1'});
        expect(env.board.state.lastToggledTicketId, 'T-1');

        env.board.selectTicketRange('T-3', visibleOrder);
        expect(env.board.state.selectedTicketIds, {'T-1', 'T-2', 'T-3'});
        expect(env.board.state.lastToggledTicketId, 'T-3');

        // Backward range selection
        env.board.clearTicketSelection();
        expect(env.board.state.selectedTicketIds, isEmpty);
        expect(env.board.state.lastToggledTicketId, isNull);

        env.board.toggleTicketSelection('T-4');
        env.board.selectTicketRange('T-2', visibleOrder);
        expect(env.board.state.selectedTicketIds, {'T-2', 'T-3', 'T-4'});

        // Prune removed ticket IDs on refresh
        env.fake.currentTickets = [sampleTickets[0], sampleTickets[2]];
        await env.board.refresh();
        expect(env.board.state.selectedTicketIds, {'T-3'});
        expect(env.board.state.lastToggledTicketId, isNull);

        env.board.selectAllVisibleTickets(['T-1', 'T-3']);
        expect(env.board.state.selectedTicketIds, {'T-1', 'T-3'});
      },
    );

    test('bulkArchiveTickets reports partial failures and keeps failed IDs selected', () async {
      final env = await createConnectedBoard(sampleTickets);
      addTearDown(() async {
        await env.board.close();
        await env.conn.close();
      });

      // T-1 is ended (succeeds), T-2 is working (FakeTransport throws 409 in_progress)
      env.board.selectAllVisibleTickets(['T-1', 'T-2']);
      final result = await env.board.bulkArchiveTickets(['T-1', 'T-2']);

      expect(result.succeededIds, ['T-1']);
      expect(result.failedErrors.keys, ['T-2']);
      expect(result.isPartialFailure, isTrue);
      expect(env.board.state.selectedTicketIds, {'T-2'});
      expect(env.fake.calls, containsAll(['archive:T-1', 'archive:T-2']));
    });

    test('bulkCloseTickets and bulkSnoozeTickets call repository APIs and clear succeeded selection', () async {
      final env = await createConnectedBoard(sampleTickets);
      addTearDown(() async {
        await env.board.close();
        await env.conn.close();
      });

      env.board.selectAllVisibleTickets(['T-2', 'T-3']);
      final snoozeResult = await env.board.bulkSnoozeTickets([
        'T-2',
        'T-3',
      ], snoozedUntil: 1999999999000);
      expect(snoozeResult.succeededIds, ['T-2', 'T-3']);
      expect(snoozeResult.hasFailures, isFalse);
      expect(env.board.state.selectedTicketIds, isEmpty);

      env.board.selectAllVisibleTickets(['T-2', 'T-3']);
      final closeResult = await env.board.bulkCloseTickets(['T-2', 'T-3']);
      expect(closeResult.succeededIds, ['T-2', 'T-3']);
      expect(closeResult.hasFailures, isFalse);
      expect(env.board.state.selectedTicketIds, isEmpty);
      expect(env.fake.calls, containsAll(['close:T-2', 'close:T-3']));
    });
  });

  group('BoardStage multi-select UI & keyboard shortcuts', () {
    const uiTickets = [
      TicketSummary(
        id: 'T-10',
        shortName: 'alpha',
        title: 'Alpha task',
        phase: TicketPhase.personReview,
      ),
      TicketSummary(
        id: 'T-11',
        shortName: 'beta',
        title: 'Beta task',
        phase: TicketPhase.ended,
        endedReason: 'ready',
      ),
    ];

    testWidgets(
      'checkboxes reveal bulk bar, execute bulk close, and board shortcuts respect text input focus',
      (tester) async {
        tester.view.physicalSize = const Size(1400, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final env = await createConnectedBoard(uiTickets);
        final layout = ShellLayoutCubit();
        final gov = GovernanceBloc(connection: env.conn);
        final detail = TicketDetailBloc(connection: env.conn, board: env.board);
        final plans = PlansBloc(connection: env.conn);
        final session = MainSessionBloc(
          connection: env.conn,
          board: env.board,
          detail: detail,
        );
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await session.close();
          await plans.close();
          await detail.close();
          await gov.close();
          await layout.close();
          await env.board.close();
          await env.conn.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider<ConnectionBloc>.value(value: env.conn),
                  BlocProvider<ShellLayoutCubit>.value(value: layout),
                  BlocProvider<TicketBoardCubit>.value(value: env.board),
                  BlocProvider<GovernanceBloc>.value(value: gov),
                  BlocProvider<TicketDetailBloc>.value(value: detail),
                  BlocProvider<PlansBloc>.value(value: plans),
                  BlocProvider<MainSessionBloc>.value(value: session),
                ],
                child: ActionToastHost(
                  child: Scaffold(
                    body: BlocBuilder<TicketBoardCubit, TicketBoardState>(
                      builder: (context, boardState) => BoardStage(
                        board: boardState,
                        gov: const GovernanceState(),
                        scrollController: scrollController,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.board.bulkActionBar')),
          findsNothing,
        );

        // Tap checkbox on T-10
        await tester.tap(
          find.byKey(const Key('shell.board.card.checkbox.T-10')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.board.bulkActionBar')),
          findsOneWidget,
        );
        expect(find.text('已选 1 项'), findsOneWidget);

        // Esc clears selection
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.bulkActionBar')),
          findsNothing,
        );

        // Ctrl+A selects all visible tickets
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(find.text('已选 2 项'), findsOneWidget);

        // Focus search field: X must not toggle selection while typing
        await tester.tap(find.byKey(const Key('shell.board.searchField')));
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, {'T-10', 'T-11'});

        // Unfocus search field (closing suggestions popover) before tapping bulk close
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();

        // Click bulk close button
        await tester.tap(find.byKey(const Key('shell.board.bulk.close')));
        await tester.pumpAndSettle();
        expect(env.fake.calls, containsAll(['close:T-10', 'close:T-11']));
        expect(
          find.byKey(const Key('shell.board.bulkActionBar')),
          findsNothing,
        );
      },
    );
  });
}
