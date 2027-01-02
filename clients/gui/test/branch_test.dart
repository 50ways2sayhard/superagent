import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/checkpoint_rewind_dialog.dart';
import 'package:superagent_gui/features/tickets/ui/detail/right_panel_task_detail.dart';

import 'support/fake_transport.dart';

void main() {
  group('Ticket branching DTOs and /branch slash command', () {
    test('parses TicketSummary lineage fields and TicketBranchResult', () {
      final result = TicketBranchResult.fromJson({
        'ok': true,
        'parentTicketId': 'T-parent1',
        'branchedFromCheckpointId': 'cp_2',
        'ticket': {
          'id': 'T-child1',
          'shortName': 'alt-impl',
          'title': 'alt-impl',
          'phase': 'idle',
          'parentTicketId': 'T-parent1',
          'branchedFromCheckpointId': 'cp_2',
        },
      });
      expect(result.parentTicketId, 'T-parent1');
      expect(result.branchedFromCheckpointId, 'cp_2');
      expect(result.ticket.id, 'T-child1');
      expect(result.ticket.parentTicketId, 'T-parent1');
      expect(result.ticket.branchedFromCheckpointId, 'cp_2');
    });

    test('parses /branch slash command with and without name', () {
      final spec = builtinSlashCommandByName('branch');
      expect(spec, isNotNull);
      expect(spec!.id, BuiltinSlashCommandId.branch);

      final bare = parseLeadingSlashInvocation(
        '/branch',
        skills: const [],
        allowedBuiltinCommands: allBuiltinSlashCommands,
      );
      expect(bare, isNotNull);
      expect(bare!.builtinCommand, BuiltinSlashCommandId.branch);
      expect(bare.body, isEmpty);

      final named = parseLeadingSlashInvocation(
        '/branch explore-option-b',
        skills: const [],
        allowedBuiltinCommands: allBuiltinSlashCommands,
      );
      expect(named, isNotNull);
      expect(named!.builtinCommand, BuiltinSlashCommandId.branch);
      expect(named.body, 'explore-option-b');
    });
  });

  group('CheckpointRewindDialog & RightPanelTaskDetail branching', () {
    Future<
      ({
        FakeTransport fake,
        ConnectionBloc conn,
        TicketBoardCubit board,
        TicketDetailBloc detail,
        ShellLayoutCubit layout,
        RightDockCubit dock,
      })
    >
    setupEnv(
      WidgetTester tester, {
      required List<TicketSummary> tickets,
    }) async {
      final fake = FakeTransport();
      fake.currentTickets = List<TicketSummary>.from(tickets);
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
      final layout = ShellLayoutCubit();
      final dock = RightDockCubit(connection: conn);
      detail.add(TicketPanelOpened(tickets.first.id));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      addTearDown(() async {
        await detail.close();
        await board.close();
        await layout.close();
        await dock.close();
        await conn.close();
      });

      return (
        fake: fake,
        conn: conn,
        board: board,
        detail: detail,
        layout: layout,
        dock: dock,
      );
    }

    testWidgets(
      'CheckpointRewindDialog creates branch ticket from selected checkpoint and opens it',
      (tester) async {
        const ticket = TicketSummary(
          id: 'T-cp-branch',
          shortName: 'auth-refactor',
          phase: TicketPhase.personReview,
        );
        final env = await setupEnv(tester, tickets: const [ticket]);
        env.fake.checkpointsByTicket['T-cp-branch'] =
            const TicketCheckpointsSnapshot(
              ticketId: 'T-cp-branch',
              isGitWorkspace: true,
              hasUncommittedChanges: true,
              checkpoints: [
                TicketCheckpointView(
                  id: 'cp_turn_1',
                  ticketId: 'T-cp-branch',
                  assignmentId: 'A-1',
                  ref: 'refs/superagent/checkpoints/T-cp-branch/cp_turn_1',
                  kind: 'turn',
                  filesChanged: true,
                  createdAt: 1730000000000,
                ),
              ],
            );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider<TicketDetailBloc>.value(value: env.detail),
                  BlocProvider<ShellLayoutCubit>.value(value: env.layout),
                  BlocProvider<RightDockCubit>.value(value: env.dock),
                ],
                child: Builder(
                  builder: (ctx) => Center(
                    child: SaButton.custom(
                      key: const Key('test.openRewind'),
                      onPressed: () =>
                          showCheckpointRewindDialog(ctx, ticket: ticket),
                      child: const Text('回退'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('test.openRewind')));
        await tester.pumpAndSettle();

        expect(find.text('创建分支工单'), findsOneWidget);
        expect(find.text('恢复工作区文件'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rewindDialog.codeOnlyNotice')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.rewindDialog.branch.cp_turn_1')),
        );
        await tester.pumpAndSettle();

        expect(
          env.fake.calls,
          contains('tickets/branch:T-cp-branch:cp_turn_1:'),
        );
        expect(find.byKey(const Key('shell.rewindDialog')), findsNothing);
        expect(env.detail.state.openTicketId, 'T-branch-1');
      },
    );

    testWidgets(
      'RightPanelTaskDetail shows Branch button and clickable parent lineage badge',
      (tester) async {
        const parent = TicketSummary(
          id: 'T-parent-9',
          shortName: 'parent-task',
          phase: TicketPhase.personReview,
        );
        const child = TicketSummary(
          id: 'T-child-9',
          shortName: 'child-task',
          phase: TicketPhase.idle,
          parentTicketId: 'T-parent-9',
          branchedFromCheckpointId: 'cp_turn_2',
        );
        final env = await setupEnv(tester, tickets: const [child, parent]);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider<ConnectionBloc>.value(value: env.conn),
                  BlocProvider<TicketBoardCubit>.value(value: env.board),
                  BlocProvider<TicketDetailBloc>.value(value: env.detail),
                  BlocProvider<ShellLayoutCubit>.value(value: env.layout),
                  BlocProvider<RightDockCubit>.value(value: env.dock),
                ],
                child: Scaffold(
                  body: RightPanelTaskDetail(
                    ticket: child,
                    detail: env.detail.state,
                    session: const MainSessionState(),
                    gov: const GovernanceState(),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.rightPanel.branchTicket')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.parentLineage')),
          findsOneWidget,
        );
        expect(find.text('分支自 T-parent-9 @ cp_turn_2'), findsOneWidget);

        // Tapping parent lineage opens the parent ticket in the right panel.
        await tester.tap(
          find.byKey(const Key('shell.rightPanel.parentLineage')),
        );
        await tester.pumpAndSettle();
        expect(env.detail.state.openTicketId, 'T-parent-9');
      },
    );

    testWidgets(
      'RightPanelTaskDetail ellipsizes long parentLineage badge without overflow in narrow dock',
      (tester) async {
        const parent = TicketSummary(
          id: 'T-parent-very-long-identifier-12345',
          shortName: 'parent-task',
          phase: TicketPhase.personReview,
        );
        const child = TicketSummary(
          id: 'T-child-narrow-1',
          shortName: 'child-task',
          phase: TicketPhase.idle,
          parentTicketId: 'T-parent-very-long-identifier-12345',
          branchedFromCheckpointId: 'cp_turn_1234567890_abcdef',
        );
        final env = await setupEnv(tester, tickets: const [child, parent]);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider<ConnectionBloc>.value(value: env.conn),
                  BlocProvider<TicketBoardCubit>.value(value: env.board),
                  BlocProvider<TicketDetailBloc>.value(value: env.detail),
                  BlocProvider<ShellLayoutCubit>.value(value: env.layout),
                  BlocProvider<RightDockCubit>.value(value: env.dock),
                ],
                child: Scaffold(
                  body: Align(
                    alignment: Alignment.topLeft,
                    child: SizedBox(
                      width: 360,
                      height: 600,
                      child: RightPanelTaskDetail(
                        ticket: child,
                        detail: env.detail.state,
                        session: const MainSessionState(),
                        gov: const GovernanceState(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(const Key('shell.rightPanel.parentLineage')),
          findsOneWidget,
        );
        final badgeSize = tester.getSize(
          find.byKey(const Key('shell.rightPanel.parentLineage')),
        );
        expect(badgeSize.width, lessThan(360));
        final badgeText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('shell.rightPanel.parentLineage')),
            matching: find.byType(Text),
          ),
        );
        expect(badgeText.maxLines, 1);
        expect(badgeText.overflow, TextOverflow.ellipsis);
      },
    );

    testWidgets(
      'RightPanelTaskDetail composer executes /branch <name> and opens branched child ticket',
      (tester) async {
        const parent = TicketSummary(
          id: 'T-composer-branch-1',
          shortName: 'composer-parent',
          phase: TicketPhase.personReview,
        );
        final env = await setupEnv(tester, tickets: const [parent]);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider<ConnectionBloc>.value(value: env.conn),
                  BlocProvider<TicketBoardCubit>.value(value: env.board),
                  BlocProvider<TicketDetailBloc>.value(value: env.detail),
                  BlocProvider<ShellLayoutCubit>.value(value: env.layout),
                  BlocProvider<RightDockCubit>.value(value: env.dock),
                ],
                child: Scaffold(
                  body: SizedBox(
                    width: 480,
                    height: 700,
                    child: RightPanelTaskDetail(
                      ticket: parent,
                      detail: env.detail.state,
                      session: const MainSessionState(),
                      gov: const GovernanceState(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final textField = find.byType(EditableText).last;
        await tester.enterText(textField, '/branch alt-design');
        await tester.pump();
        await tester.tap(find.byIcon(LucideIcons.arrowUp));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        expect(
          env.fake.calls,
          contains('tickets/branch:T-composer-branch-1:latest:alt-design'),
        );
        expect(env.detail.state.openTicketId, 'T-branch-1');
      },
    );
  });
}
