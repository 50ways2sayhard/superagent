import 'dart:ui' show CheckedState;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/board_shortcut_isolation_scope.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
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
        project: 'alpha',
        phase: TicketPhase.ended,
        endedReason: 'ready',
      ),
      TicketSummary(
        id: 'T-2',
        shortName: 'task-2',
        title: 'Task 2',
        project: 'alpha',
        phase: TicketPhase.working,
      ),
      TicketSummary(
        id: 'T-3',
        shortName: 'task-3',
        title: 'Task 3',
        project: 'beta',
        phase: TicketPhase.personReview,
      ),
      TicketSummary(
        id: 'T-4',
        shortName: 'task-4',
        title: 'Task 4',
        project: 'beta',
        phase: TicketPhase.ended,
        endedReason: 'ready',
      ),
    ];

    test('supports toggle, range select, select all, clear, and prunes on filter/scope/refresh', () async {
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

      // Filtering by search query prunes hidden selected IDs and stale anchor
      env.board.searchChanged('Task 1');
      expect(env.board.state.selectedTicketIds, {'T-1'});
      expect(env.board.state.lastToggledTicketId, isNull);
      env.board.searchChanged('');

      // Filtering by project scope prunes tickets outside the scope
      env.board.selectAllVisibleTickets(['T-1', 'T-3']);
      env.board.projectScopeChanged('alpha');
      expect(env.board.state.selectedTicketIds, {'T-1'});
      expect(env.board.state.lastToggledTicketId, isNull);
      env.board.projectScopeChanged(null);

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
    });

    test('bulkArchiveTickets reports partial failures, keeps failed IDs selected, and bulkUnarchiveTickets restores archived IDs', () async {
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

      final undoResult = await env.board.bulkUnarchiveTickets(['T-1']);
      expect(undoResult.succeededIds, ['T-1']);
      expect(undoResult.hasFailures, isFalse);
      expect(env.fake.calls, contains('unarchive:T-1'));
    });

    test('bulkSnoozeTickets rejects non-needsPerson tickets and bulkCloseTickets reports 409 on already-ended tickets', () async {
      final env = await createConnectedBoard(sampleTickets);
      addTearDown(() async {
        await env.board.close();
        await env.conn.close();
      });

      // T-3 is personReview (snoozeable), T-2 is working (rejected before API call)
      final snoozeUntil = DateTime.now()
          .add(const Duration(hours: 4))
          .millisecondsSinceEpoch;
      env.board.selectAllVisibleTickets(['T-2', 'T-3']);
      final snoozeResult = await env.board.bulkSnoozeTickets([
        'T-2',
        'T-3',
      ], snoozedUntil: snoozeUntil);
      expect(snoozeResult.succeededIds, ['T-3']);
      expect(snoozeResult.failedErrors.keys, ['T-2']);
      final formattedSnoozeErr = formatHubError(
        snoozeResult.failedErrors['T-2']!,
        fallbackPrefix: '暂缓失败',
      );
      expect(formattedSnoozeErr, '仅「待你决定」中的工单支持暂缓提醒');
      expect(formattedSnoozeErr, isNot(contains('Bad state:')));
      expect(env.board.state.selectedTicketIds, {'T-2'});
      expect(
        env.fake.calls.any((c) => c.startsWith('snooze:ticket:T-3:')),
        isTrue,
      );
      expect(
        env.fake.calls.any((c) => c.startsWith('snooze:ticket:T-2:')),
        isFalse,
      );

      // Single-ticket setSnooze enforces the same snooze eligibility policy
      await expectLater(
        () => env.board.setSnooze(
          targetKind: 'ticket',
          targetId: 'T-2',
          snoozedUntil: snoozeUntil,
        ),
        throwsA(
          isA<SuperAgentApiException>().having(
            (e) => e.message,
            'message',
            '仅「待你决定」中的工单支持暂缓提醒',
          ),
        ),
      );

      // T-2 is working (closes cleanly), T-1 is already ended (Hub 409)
      env.board.selectAllVisibleTickets(['T-1', 'T-2']);
      final closeResult = await env.board.bulkCloseTickets(['T-1', 'T-2']);
      expect(closeResult.succeededIds, ['T-2']);
      expect(closeResult.failedErrors.keys, ['T-1']);
      expect(closeResult.isPartialFailure, isTrue);
      expect(env.board.state.selectedTicketIds, {'T-1'});
      expect(env.fake.calls, containsAll(['close:T-1', 'close:T-2']));
    });
  });

  group('BoardStage multi-select UI & keyboard shortcuts', () {
    Future<
      ({
        FakeTransport fake,
        ConnectionBloc conn,
        TicketBoardCubit board,
        ShellLayoutCubit layout,
      })
    >
    pumpBoardStage(WidgetTester tester, List<TicketSummary> tickets) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final env = await createConnectedBoard(tickets);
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
          home: AppTheme(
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

      return (fake: env.fake, conn: env.conn, board: env.board, layout: layout);
    }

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
      TicketSummary(
        id: 'T-12',
        shortName: 'gamma',
        title: 'Gamma task',
        phase: TicketPhase.ended,
        endedReason: 'ready',
      ),
    ];

    testWidgets(
      'checkbox reveals on hover with 0px title shift, >=24px target & checked semantics, clean card semantics, Shift+Click/X/Ctrl+A/Esc, and deduplicated 403/409 failure reasons',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final env = await pumpBoardStage(tester, uiTickets);
          final cbFinder = find.byKey(
            const Key('shell.board.card.checkbox.T-10'),
          );
          final titleFinder = find.text('Alpha task');
          final titleOffsetBefore = tester.getTopLeft(titleFinder);

          // Checkbox slot is reserved (0px shift on hover) but visually hidden,
          // pointer-ignored, focus-excluded, and semantics-excluded while idle.
          final idleOpacity = tester.widget<AnimatedOpacity>(
            find.ancestor(of: cbFinder, matching: find.byType(AnimatedOpacity)),
          );
          expect(idleOpacity.opacity, 0.0);
          final idleIgnore = tester.widget<IgnorePointer>(
            find
                .ancestor(of: cbFinder, matching: find.byType(IgnorePointer))
                .first,
          );
          expect(idleIgnore.ignoring, isTrue);
          expect(
            find.byKey(const Key('shell.board.bulkActionBar')),
            findsNothing,
          );

          // Outer card button exposes the title as its single accessible name,
          // while descendant nodes carry metadata without repeating the title.
          final cardSem = tester.getSemantics(
            find.byKey(const Key('shell.board.card.T-10')),
          );
          expect(cardSem.label, 'Alpha task');
          final descendantLabels = <String>[];
          void collectDescendantLabels(SemanticsNode node) {
            node.visitChildren((child) {
              if (child.label.isNotEmpty) {
                descendantLabels.add(child.label);
              }
              collectDescendantLabels(child);
              return true;
            });
          }

          collectDescendantLabels(cardSem);
          expect(descendantLabels, isNotEmpty);
          for (final label in descendantLabels) {
            expect(label, isNot(contains('Alpha task')));
          }
          expect(
            descendantLabels.any((label) => label.contains('alpha')),
            isTrue,
          );

          // Hover card T-10 to reveal checkbox without shifting title layout
          final mouse = await tester.createGesture(
            kind: PointerDeviceKind.mouse,
          );
          await mouse.addPointer(location: Offset.zero);
          addTearDown(mouse.removePointer);
          await mouse.moveTo(
            tester.getCenter(find.byKey(const Key('shell.board.card.T-10'))),
          );
          await tester.pumpAndSettle();

          final titleOffsetAfter = tester.getTopLeft(titleFinder);
          expect(titleOffsetAfter, titleOffsetBefore);

          final hoverOpacity = tester.widget<AnimatedOpacity>(
            find.ancestor(of: cbFinder, matching: find.byType(AnimatedOpacity)),
          );
          expect(hoverOpacity.opacity, 1.0);
          expect(cbFinder, findsOneWidget);

          // Target size >= 24x24
          final cbSize = tester.getSize(cbFinder);
          expect(cbSize.width, greaterThanOrEqualTo(24.0));
          expect(cbSize.height, greaterThanOrEqualTo(24.0));

          // Semantics checked flag before tap
          final semBefore = tester.getSemantics(cbFinder);
          expect(semBefore.flagsCollection.isChecked, CheckedState.isFalse);

          // Tap checkbox on T-10
          await tester.tap(cbFinder);
          await tester.pumpAndSettle();

          final semAfter = tester.getSemantics(cbFinder);
          expect(semAfter.flagsCollection.isChecked, CheckedState.isTrue);
          expect(
            find.byKey(const Key('shell.board.bulkActionBar')),
            findsOneWidget,
          );
          expect(find.text('已选 1 项'), findsOneWidget);

          // Shift+Click on T-12 selects range T-10..T-12
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.tap(
            find.byKey(const Key('shell.board.card.checkbox.T-12')),
          );
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pumpAndSettle();
          expect(env.board.state.selectedTicketIds, {'T-10', 'T-11', 'T-12'});
          expect(find.text('已选 3 项'), findsOneWidget);

          // Esc clears selection
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.board.bulkActionBar')),
            findsNothing,
          );

          // X does nothing when no Kanban ticket card has focus
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
          await tester.pumpAndSettle();
          expect(env.board.state.selectedTicketIds, isEmpty);

          // Focus T-10 card: X toggles that focused ticket
          final t10Card = tester.widget<FocusableInteractiveControl>(
            find.byKey(const Key('shell.board.card.T-10')),
          );
          t10Card.focusNode!.requestFocus();
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
          await tester.pumpAndSettle();
          expect(env.board.state.selectedTicketIds, {'T-10'});

          // Ctrl+A selects all visible tickets
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
          expect(find.text('已选 3 项'), findsOneWidget);

          // Focus search field: X must not toggle selection while typing
          await tester.tap(find.byKey(const Key('shell.board.searchField')));
          await tester.pumpAndSettle();
          await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
          await tester.pumpAndSettle();
          expect(env.board.state.selectedTicketIds, {'T-10', 'T-11', 'T-12'});

          // Unfocus search field before tapping bulk close
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pumpAndSettle();

          // Bulk close: T-10 (personReview) succeeds, T-11 returns 403, T-12 (ended) returns 409
          env.fake.closeForbiddenTicketIds = {'T-11'};
          await tester.tap(find.byKey(const Key('shell.board.bulk.close')));
          await tester.pumpAndSettle();
          expect(
            env.fake.calls,
            containsAll(['close:T-10', 'close:T-11', 'close:T-12']),
          );
          // Failed tickets stay selected and partial-failure toast surfaces both distinct reasons
          expect(env.board.state.selectedTicketIds, {'T-11', 'T-12'});
          expect(find.textContaining('已关闭 1 项，2 项失败'), findsOneWidget);
          expect(
            find.textContaining('only the person who asked or an admin'),
            findsOneWidget,
          );
          expect(find.textContaining('该工单已结束'), findsOneWidget);
        } finally {
          semantics.dispose();
        }
      },
    );

    testWidgets(
      'bulk close prompts confirmation when working tickets are selected',
      (tester) async {
        final env = await pumpBoardStage(tester, const [
          TicketSummary(
            id: 'T-20',
            shortName: 'worker-run',
            title: 'Active worker task',
            phase: TicketPhase.working,
          ),
        ]);

        env.board.toggleTicketSelection('T-20');
        await tester.pumpAndSettle();

        // Tap bulk close -> confirm dialog appears, no close API call yet
        await tester.tap(find.byKey(const Key('shell.board.bulk.close')));
        await tester.pumpAndSettle();
        expect(find.text('确定直接结束运行中的工单？'), findsOneWidget);
        expect(env.fake.calls, isNot(contains('close:T-20')));

        // Confirm destructive close
        await tester.tap(find.text('直接结束'));
        await tester.pumpAndSettle();
        expect(env.fake.calls, contains('close:T-20'));
        expect(env.board.state.selectedTicketIds, isEmpty);
      },
    );

    testWidgets(
      'bulk close prompts confirmation when idle (in-progress) tickets are selected',
      (tester) async {
        final env = await pumpBoardStage(tester, const [
          TicketSummary(
            id: 'T-21',
            shortName: 'idle-listener',
            title: 'Listening workspace ticket',
            phase: TicketPhase.idle,
          ),
        ]);

        env.board.toggleTicketSelection('T-21');
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.board.bulk.close')));
        await tester.pumpAndSettle();
        expect(find.text('确定直接结束运行中的工单？'), findsOneWidget);
        expect(env.fake.calls, isNot(contains('close:T-21')));

        await tester.tap(find.text('直接结束'));
        await tester.pumpAndSettle();
        expect(env.fake.calls, contains('close:T-21'));
      },
    );

    testWidgets(
      'BoardShortcutIsolationScope blocks X, Ctrl+A, and Esc even with a release-shaped FocusNode (null debugLabel)',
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
        // Release builds strip FocusNode.debugLabel to null; verify isolation
        // does not depend on debugLabel.
        final releaseShapedTerminalNode = FocusNode();
        expect(releaseShapedTerminalNode.debugLabel, isNull);
        addTearDown(() async {
          releaseShapedTerminalNode.dispose();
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
            home: AppTheme(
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
                    body: Row(
                      children: [
                        Expanded(
                          child:
                              BlocBuilder<TicketBoardCubit, TicketBoardState>(
                                builder: (context, boardState) => BoardStage(
                                  board: boardState,
                                  gov: const GovernanceState(),
                                  scrollController: scrollController,
                                ),
                              ),
                        ),
                        BoardShortcutIsolationScope(
                          child: Focus(
                            focusNode: releaseShapedTerminalNode,
                            onKeyEvent: (_, _) =>
                                KeyEventResult.skipRemainingHandlers,
                            child: const SizedBox(width: 200, height: 200),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        releaseShapedTerminalNode.requestFocus();
        await tester.pump();
        expect(releaseShapedTerminalNode.hasPrimaryFocus, isTrue);

        // X and Ctrl+A must not mutate board selection while isolated focus is active
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);

        // Pre-select a ticket and verify Esc also does not leak into board
        env.board.toggleTicketSelection('T-10');
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, {'T-10'});
      },
    );

    testWidgets('bulk archive shows 5s Undo toast and Undo calls unarchive', (
      tester,
    ) async {
      final env = await pumpBoardStage(tester, const [
        TicketSummary(
          id: 'T-30',
          shortName: 'done-1',
          title: 'Done 1',
          phase: TicketPhase.ended,
          endedReason: 'ready',
        ),
        TicketSummary(
          id: 'T-31',
          shortName: 'done-2',
          title: 'Done 2',
          phase: TicketPhase.ended,
          endedReason: 'ready',
        ),
      ]);

      env.board.selectAllVisibleTickets(['T-30', 'T-31']);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('shell.board.bulk.archive')));
      await tester.pumpAndSettle();
      expect(env.fake.calls, containsAll(['archive:T-30', 'archive:T-31']));
      expect(find.text('已归档 2 项工单'), findsOneWidget);
      expect(find.text('撤销'), findsOneWidget);

      await tester.tap(find.text('撤销'));
      await tester.pumpAndSettle();
      expect(env.fake.calls, containsAll(['unarchive:T-30', 'unarchive:T-31']));
    });

    testWidgets(
      'bulk snooze disables when no needsPerson tickets are selected and snoozes via EditorialSnoozeMenu when eligible',
      (tester) async {
        final env = await pumpBoardStage(tester, uiTickets);

        // Select only ended ticket T-11 -> snooze trigger is disabled
        env.board.toggleTicketSelection('T-11');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.bulk.snooze')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.bulk.snooze.4h')),
          findsNothing,
        );

        // Add personReview ticket T-10 -> snooze menu opens and snoozes only T-10
        env.board.toggleTicketSelection('T-10');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.bulk.snooze')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.bulk.snooze.4h')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.board.bulk.snooze.4h')));
        await tester.pumpAndSettle();
        expect(
          env.fake.calls.any((c) => c.startsWith('snooze:ticket:T-10:')),
          isTrue,
        );
        expect(
          env.fake.calls.any((c) => c.startsWith('snooze:ticket:T-11:')),
          isFalse,
        );
      },
    );

    testWidgets(
      'switching away from kanban clears selection, hides bulk bar, and ignores board shortcuts',
      (tester) async {
        final env = await pumpBoardStage(tester, uiTickets);

        env.board.toggleTicketSelection('T-10');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.bulkActionBar')),
          findsOneWidget,
        );

        // Switch to list view -> clears selection and hides bulk bar
        await tester.tap(find.byKey(const Key('shell.board.view.list')));
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);
        expect(
          find.byKey(const Key('shell.board.bulkActionBar')),
          findsNothing,
        );

        // Ctrl+A and X do nothing in list view
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);
      },
    );

    testWidgets(
      'X shortcut is scoped to focused Kanban ticket cards (WCAG 2.1.4)',
      (tester) async {
        final env = await pumpBoardStage(tester, uiTickets);

        // 1. No focus: bare X must not change selection
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);

        // 2. Focus on a non-card control (view toggle button): bare X must not change selection
        final listViewBtn = find.byKey(const Key('shell.board.view.list'));
        expect(listViewBtn, findsOneWidget);
        final listViewNode = Focus.of(
          tester.element(
            find.descendant(of: listViewBtn, matching: find.byType(Text)).first,
          ),
        );
        listViewNode.requestFocus();
        await tester.pumpAndSettle();
        expect(listViewNode.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);

        // 3. Focus a specific card (T-11, not the first visible card T-10): X toggles T-11 only
        final t11Card = tester.widget<FocusableInteractiveControl>(
          find.byKey(const Key('shell.board.card.T-11')),
        );
        t11Card.focusNode!.requestFocus();
        await tester.pumpAndSettle();
        expect(t11Card.focusNode!.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, {'T-11'});

        // Pressing X again on the focused card deselects it
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);

        // 4. Modifier-gated Ctrl+X / Alt+X / Shift+X on a focused card must not toggle selection or range-select
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);

        // Even with a prior anchor selected, Shift+X must not trigger range-select
        env.board.toggleTicketSelection('T-10');
        await tester.pumpAndSettle();
        t11Card.focusNode!.requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, {'T-10'});
        env.board.clearTicketSelection();
        await tester.pumpAndSettle();

        // 5. Focus on EditableText (search field) after focusing a card: X must not toggle selection
        t11Card.focusNode!.requestFocus();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.searchField')));
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.context?.widget is EditableText ||
              FocusManager.instance.primaryFocus?.context
                      ?.findAncestorWidgetOfExactType<EditableText>() !=
                  null,
          isTrue,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);

        // 6. Focus on a card's selection checkbox also allows X to toggle that card
        final t12Card = tester.widget<FocusableInteractiveControl>(
          find.byKey(const Key('shell.board.card.T-12')),
        );
        t12Card.focusNode!.requestFocus();
        await tester.pumpAndSettle();
        final t12Checkbox = find.byKey(
          const Key('shell.board.card.checkbox.T-12'),
        );
        expect(t12Checkbox, findsOneWidget);
        final checkboxNode = Focus.of(
          tester.element(
            find
                .descendant(of: t12Checkbox, matching: find.byType(Container))
                .first,
          ),
        );
        checkboxNode.requestFocus();
        await tester.pumpAndSettle();
        expect(checkboxNode.hasPrimaryFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, {'T-12'});
      },
    );

    testWidgets(
      'EditorialSnoozeMenu isolates X and Ctrl+A only when overlay is open, not on collapsed trigger',
      (tester) async {
        final env = await pumpBoardStage(tester, uiTickets);

        // Focus the collapsed EditorialSnoozeMenu trigger on T-10 without opening it.
        final snoozeTrigger = find.byKey(
          const Key('shell.ticketTile.snoozeTrigger.T-10'),
        );
        expect(snoozeTrigger, findsOneWidget);
        final triggerFocusNode = Focus.of(
          tester.element(
            find
                .descendant(of: snoozeTrigger, matching: find.byType(Row))
                .first,
          ),
        );
        triggerFocusNode.requestFocus();
        await tester.pumpAndSettle();
        expect(triggerFocusNode.hasPrimaryFocus, isTrue);

        // Collapsed trigger must not block board-level Ctrl+A or Esc.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, {'T-10', 'T-11', 'T-12'});

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);

        // Open EditorialSnoozeMenu on T-10 (personReview)
        await tester.tap(snoozeTrigger);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.ticketTile.snooze.4h.T-10')),
          findsOneWidget,
        );

        // Pressing X or Ctrl+A while the snooze popover is open must be isolated
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, isEmpty);

        // Dismiss popover with Escape
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.ticketTile.snooze.4h.T-10')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'inserting a ticket at column head keeps card focus and X bound to the original ticket',
      (tester) async {
        final env = await pumpBoardStage(tester, uiTickets);

        // Focus T-10 (first item in needsPerson column)
        final t10Card = tester.widget<FocusableInteractiveControl>(
          find.byKey(const Key('shell.board.card.T-10')),
        );
        t10Card.focusNode!.requestFocus();
        await tester.pumpAndSettle();
        expect(t10Card.focusNode!.hasPrimaryFocus, isTrue);

        // Prepend a new ticket T-00 to the head of the same needsPerson column
        env.fake.currentTickets = [
          const TicketSummary(
            id: 'T-00',
            shortName: 'review-0',
            title: 'Newly arrived review',
            phase: TicketPhase.personReview,
          ),
          ...uiTickets,
        ];
        await env.board.refresh();
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.board.card.T-00')), findsOneWidget);
        expect(find.byKey(const Key('shell.board.card.T-10')), findsOneWidget);

        // Pressing X must still toggle T-10 (never the newly inserted T-00 at index 0)
        await tester.sendKeyEvent(LogicalKeyboardKey.keyX);
        await tester.pumpAndSettle();
        expect(env.board.state.selectedTicketIds, {'T-10'});
      },
    );
  });
}
