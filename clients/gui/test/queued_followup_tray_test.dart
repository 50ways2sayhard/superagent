import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/right_panel_task_detail.dart';

import 'support/fake_transport.dart';

Future<
  ({
    ConnectionBloc conn,
    GovernanceBloc gov,
    TicketBoardCubit board,
    TicketDetailBloc detail,
    MainSessionBloc session,
  })
>
_bootBlocs(FakeTransport transport) async {
  final conn = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => transport,
  );
  conn.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:7700',
      token: 'tok-test',
    ),
  );
  await conn.stream.firstWhere((s) => s.isConnected);
  final gov = GovernanceBloc(connection: conn);
  final board = TicketBoardCubit(connection: conn);
  final detail = TicketDetailBloc(connection: conn, board: board);
  final session = MainSessionBloc(
    connection: conn,
    board: board,
    detail: detail,
  );
  await board.refresh(conn.currentSession.repositories!.tickets);
  return (conn: conn, gov: gov, board: board, detail: detail, session: session);
}

TicketSummary _workingTicket() => TicketSummary(
  id: 'T-142',
  shortName: 'auth-middleware',
  title: 'ENG-142: Fix Auth Race Condition',
  scope: 'repo',
  source: 'gui',
  role: 'coder',
  phase: TicketPhase.working,
  follows: const [],
  createdAt: 1700000000000,
  updatedAt: 1700000005000,
);

List<TicketInput> _initialInputs() => const [
  TicketInput(
    id: 'trigger:ask-1',
    author: 'alice',
    source: 'gui',
    text: 'Refactor the token validation middleware to eliminate the concurrent refresh race condition, and update unit tests in auth.spec.ts.',
    assignmentId: 'A-1',
    at: 1700000000000,
  ),
  TicketInput(
    id: 'input:101',
    author: 'alice',
    source: 'gui',
    text: 'Keep the legacy /v1/token route intact for mobile clients.',
    assignmentId: null,
    at: 1700000002000,
  ),
  TicketInput(
    id: 'input:102',
    author: 'alice',
    source: 'gui',
    text: 'Also add a regression test for expired refresh tokens.',
    assignmentId: null,
    at: 1700000003000,
  ),
];

void main() {
  testWidgets(
    'QueuedFollowupTray renders above composer while working, supports inline edit, remove, and interrupt-and-redirect',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(960, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final ticket = _workingTicket();
      final transport = FakeTransport(
        initialTickets: [ticket],
        initialInputs: {ticket.id: _initialInputs()},
        initialActivity: {
          ticket.id: const [
            TicketActivity(
              id: 1,
              assignmentId: 'A-1',
              kind: 'text',
              text: 'Running command: npm test -- auth.spec.ts',
              at: 1700000001000,
            ),
          ],
        },
      );
      final blocs = await _bootBlocs(transport);
      addTearDown(() async {
        await blocs.session.close();
        await blocs.detail.close();
        await blocs.board.close();
        await blocs.gov.close();
        await blocs.conn.close();
      });
      blocs.detail.add(TicketPanelOpened(ticket.id));
      await blocs.detail.stream.firstWhere(
        (s) => s.openTicketId == ticket.id && s.inputs.length == 3,
      );

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<ConnectionBloc>.value(value: blocs.conn),
            BlocProvider<GovernanceBloc>.value(value: blocs.gov),
            BlocProvider<TicketBoardCubit>.value(value: blocs.board),
            BlocProvider<TicketDetailBloc>.value(value: blocs.detail),
            BlocProvider<MainSessionBloc>.value(value: blocs.session),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: ThemeData.dark().copyWith(
              extensions: const [AppVisualTokens.dark],
            ),
            home: AppTheme(
              data: systemCjkDarkDesktopTheme,
              child: Scaffold(
                body: BlocBuilder<TicketDetailBloc, TicketDetailState>(
                  builder: (context, detailState) {
                    return RightPanelTaskDetail(
                      ticket: detailState.ticket ?? ticket,
                      detail: detailState,
                      session: blocs.session.state,
                      gov: blocs.gov.state,
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Tray renders with count (2) and both queued items, plus working-state composer hint.
      expect(
        find.byKey(const Key('shell.rightPanel.queuedTray')),
        findsOneWidget,
      );
      expect(find.text('已排队等待下一轮 (2)'), findsOneWidget);
      expect(
        find.text('Keep the legacy /v1/token route intact for mobile clients.'),
        findsOneWidget,
      );
      expect(
        find.text('Also add a regression test for expired refresh tokens.'),
        findsOneWidget,
      );
      expect(
        find.text('消息将排队等待下一轮执行（Enter 排队 · Shift+Enter 换行）…'),
        findsOneWidget,
      );

      // Inline edit first queued item.
      await tester.tap(
        find.byKey(const Key('shell.rightPanel.queuedTray.edit.input:101')),
      );
      await tester.pump();
      final editField = find.byKey(
        const Key('shell.rightPanel.queuedTray.editInput.input:101'),
      );
      expect(editField, findsOneWidget);
      await tester.enterText(
        editField,
        'Keep /v1/token route intact and preserve rate limits.',
      );
      await tester.tap(
        find.byKey(const Key('shell.rightPanel.queuedTray.save.input:101')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(transport.updateQueuedInputRequests.length, 1);
      expect(
        transport.updateQueuedInputRequests.single.text,
        'Keep /v1/token route intact and preserve rate limits.',
      );
      expect(
        find.text('Keep /v1/token route intact and preserve rate limits.'),
        findsOneWidget,
      );

      // Remove second queued item.
      await tester.tap(
        find.byKey(const Key('shell.rightPanel.queuedTray.remove.input:102')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(transport.cancelQueuedInputRequests.length, 1);
      expect(transport.cancelQueuedInputRequests.single.inputId, 'input:102');
      expect(find.text('已排队等待下一轮 (1)'), findsOneWidget);

      // Click Interrupt & send now -> redirects and binds remaining queued item, hiding tray.
      await tester.tap(
        find.byKey(const Key('shell.rightPanel.queuedTray.redirect')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(transport.redirectTicketRequests.length, 1);
      expect(transport.redirectTicketRequests.single.ticketId, ticket.id);
      expect(
        find.byKey(const Key('shell.rightPanel.queuedTray')),
        findsNothing,
      );

      // Clean unmount before teardown.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 300));
    },
  );

  test('TicketDetailBloc refreshes tray cleanly on 409 conflict and on poll binding', () async {
    final ticket = _workingTicket();
    final transport = FakeTransport(
      initialTickets: [ticket],
      initialInputs: {ticket.id: _initialInputs()},
    );
    final blocs = await _bootBlocs(transport);
    blocs.detail.add(TicketPanelOpened(ticket.id));
    await blocs.detail.stream.firstWhere(
      (s) => s.openTicketId == ticket.id && s.inputs.length == 3,
    );

    // Simulate backend binding input:101 before the user's edit arrives -> 409 conflict.
    transport.ticketInputs[ticket.id] = [
      _initialInputs()[0],
      const TicketInput(
        id: 'input:101',
        author: 'alice',
        source: 'gui',
        text: 'Keep the legacy /v1/token route intact for mobile clients.',
        assignmentId: 'A-2',
        at: 1700000002000,
      ),
      _initialInputs()[2],
    ];

    blocs.detail.add(
      TicketQueuedInputUpdateRequested(
        ticketId: ticket.id,
        inputId: 'input:101',
        text: 'Late edit',
      ),
    );
    await blocs.detail.stream.firstWhere(
      (s) =>
          s.mutatingQueuedInputIds.isEmpty &&
          s.inputs.firstWhere((i) => i.id == 'input:101').assignmentId == 'A-2',
    );
    final conflictError =
        blocs.conn.state.errorMessage ??
        (await blocs.conn.stream.firstWhere((s) => s.errorMessage != null))
            .errorMessage;
    expect(conflictError, contains('已刷新排队列表'));

    // Now simulate normal turn finish binding input:102 -> next poll clears it from pending.
    transport.ticketInputs[ticket.id] = [
      ...transport.ticketInputs[ticket.id]!.take(2),
      const TicketInput(
        id: 'input:102',
        author: 'alice',
        source: 'gui',
        text: 'Also add a regression test for expired refresh tokens.',
        assignmentId: 'A-3',
        at: 1700000003000,
      ),
    ];
    blocs.detail.add(const TicketDetailPolled());
    await blocs.detail.stream.firstWhere(
      (s) =>
          s.inputs.firstWhere((i) => i.id == 'input:102').assignmentId == 'A-3',
    );
    expect(
      blocs.detail.state.inputs.where((i) => i.assignmentId == null),
      isEmpty,
    );

    await blocs.session.close();
    await blocs.detail.close();
    await blocs.board.close();
    await blocs.gov.close();
    await blocs.conn.close();
  });

  test('TicketDetailBloc differentiates 409 conflict codes for queued input actions', () async {
    final ticket = _workingTicket();
    final transport = FakeTransport(
      initialTickets: [ticket],
      initialInputs: {ticket.id: _initialInputs()},
    );
    final blocs = await _bootBlocs(transport);
    blocs.detail.add(TicketPanelOpened(ticket.id));
    await blocs.detail.stream.firstWhere(
      (s) => s.openTicketId == ticket.id && s.inputs.length == 3,
    );

    // 1. NO_PENDING_INPUTS on redirect (all inputs already bound).
    transport.ticketInputs[ticket.id] = _initialInputs()
        .map(
          (i) => TicketInput(
            id: i.id,
            author: i.author,
            source: i.source,
            text: i.text,
            assignmentId: i.assignmentId ?? 'A-2',
            at: i.at,
          ),
        )
        .toList();
    final noPendingFuture = blocs.conn.stream.firstWhere(
      (s) => s.errorMessage != null,
    );
    blocs.detail.add(TicketInterruptAndRedirectRequested(ticketId: ticket.id));
    final noPendingState = await noPendingFuture;
    expect(noPendingState.errorMessage, contains('当前没有待发送的排队消息'));

    // 2. TICKET_ALREADY_ENDED on update.
    blocs.conn.clearError();
    transport.nextQueuedInputError = const SuperAgentApiException(
      409,
      'that ticket has already ended',
      {'code': 'TICKET_ALREADY_ENDED'},
    );
    final endedFuture = blocs.conn.stream.firstWhere(
      (s) => s.errorMessage != null,
    );
    blocs.detail.add(
      TicketQueuedInputUpdateRequested(
        ticketId: ticket.id,
        inputId: 'input:101',
        text: 'Edit after end',
      ),
    );
    final endedState = await endedFuture;
    expect(endedState.errorMessage, contains('该工单已结束'));

    await blocs.session.close();
    await blocs.detail.close();
    await blocs.board.close();
    await blocs.gov.close();
    await blocs.conn.close();
  });
}
