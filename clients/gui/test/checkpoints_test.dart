import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_bubble.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/checkpoint_rewind_dialog.dart';
import 'package:superagent_gui/features/tickets/ui/detail/right_panel_task_detail.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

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

      final diff = TicketCheckpointDiff.fromJson({
        'ticketId': 'T-1234abcd',
        'checkpointId': 'cp_1',
        'totalAdditions': 14,
        'totalDeletions': 3,
        'truncated': true,
        'files': [
          {
            'path': 'src/auth/client.ts',
            'status': 'modified',
            'additions': 14,
            'deletions': 3,
            'binary': false,
            'diff': '@@ -1,2 +1,2 @@\n-old\n+new\n',
            'truncated': false,
          },
          {
            'path': 'assets/logo.png',
            'status': 'added',
            'additions': 0,
            'deletions': 0,
            'binary': true,
            'diff': '',
            'truncated': false,
          },
        ],
      });
      expect(diff.ticketId, 'T-1234abcd');
      expect(diff.checkpointId, 'cp_1');
      expect(diff.totalAdditions, 14);
      expect(diff.totalDeletions, 3);
      expect(diff.truncated, true);
      expect(diff.files, hasLength(2));
      expect(diff.files[0].statusCode, 'M');
      expect(diff.files[1].statusCode, 'A');
      expect(diff.files[1].binary, true);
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
        home: AppTheme(
          data: systemCjkLightDesktopTheme,
          child: BlocProvider<TicketDetailBloc>.value(
            value: detail,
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

    testWidgets(
      'pre-selects initialCheckpointId, renders two-pane diff preview, switches files, and shows binary & truncation notices',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const ticket = TicketSummary(
          id: 'T-diff1',
          shortName: 'diff-demo',
          phase: TicketPhase.personReview,
        );
        final env = await setupBlocs(tester, ticket: ticket);
        env.fake.checkpointsByTicket['T-diff1'] =
            const TicketCheckpointsSnapshot(
              ticketId: 'T-diff1',
              isGitWorkspace: true,
              hasUncommittedChanges: true,
              checkpoints: [
                TicketCheckpointView(
                  id: 'cp_latest',
                  ticketId: 'T-diff1',
                  assignmentId: 'A-2',
                  ref: 'refs/superagent/checkpoints/T-diff1/cp_latest',
                  kind: 'turn',
                  filesChanged: true,
                  changedFileCount: 1,
                  promptSnippet: 'Fix OAuth token refresh loop',
                  createdAt: 1730000100000,
                ),
                TicketCheckpointView(
                  id: 'cp_earlier',
                  ticketId: 'T-diff1',
                  assignmentId: 'A-1',
                  ref: 'refs/superagent/checkpoints/T-diff1/cp_earlier',
                  kind: 'turn',
                  filesChanged: true,
                  changedFileCount: 2,
                  promptSnippet: 'Add retry backoff to API client',
                  createdAt: 1730000000000,
                ),
              ],
            );
        env.fake.checkpointDiffsByKey['T-diff1:cp_earlier'] =
            const TicketCheckpointDiff(
              ticketId: 'T-diff1',
              checkpointId: 'cp_earlier',
              totalAdditions: 2,
              totalDeletions: 1,
              truncated: true,
              files: [
                CheckpointDiffFile(
                  path: 'src/auth/client.ts',
                  status: 'modified',
                  additions: 2,
                  deletions: 1,
                  diff:
                      '@@ -42,2 +42,3 @@\n'
                      ' async request() {\n'
                      '-  return fetch();\n'
                      '+  return withBackoff(fetch);\n'
                      '+  // retried\n',
                ),
                CheckpointDiffFile(
                  path: 'assets/icon.png',
                  status: 'added',
                  additions: 0,
                  deletions: 0,
                  binary: true,
                ),
              ],
            );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: BlocProvider<TicketDetailBloc>.value(
                value: env.detail,
                child: Builder(
                  builder: (ctx) => Center(
                    child: SaButton.custom(
                      key: const Key('test.openRewindPreselected'),
                      onPressed: () => showCheckpointRewindDialog(
                        ctx,
                        ticket: ticket,
                        initialCheckpointId: 'cp_earlier',
                      ),
                      child: const Text('回退到此'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('test.openRewindPreselected')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.rewindDialog')), findsOneWidget);
        expect(find.text('Fix OAuth token refresh loop'), findsOneWidget);
        expect(find.text('Add retry backoff to API client'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rewindDialog.restore.cp_earlier')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rewindDialog.diffTruncated')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rewindDialog.codeOnlyNotice')),
          findsOneWidget,
        );
        expect(find.textContaining('withBackoff(fetch)'), findsOneWidget);

        // Clicking binary file switches right-pane preview to binary notice.
        await tester.tap(
          find.byKey(const Key('shell.rewindDialog.diffFile.assets/icon.png')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rewindDialog.binaryNotice')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'ConversationBubble exposes optional inline rewind action button',
      (tester) async {
        var rewindTapped = false;
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: Center(
                  child: ConversationBubble(
                    item: const ConversationItemView(
                      id: 1,
                      author: 'alice',
                      speaker: 'person',
                      text: 'Add retry backoff to API client',
                      at: 1730000000000,
                    ),
                    rewindButtonKey: const Key('test.inlineRewind'),
                    onRewindToHere: () => rewindTapped = true,
                  ),
                ),
              ),
            ),
          ),
        );

        final btn = find.byKey(const Key('test.inlineRewind'));
        expect(btn, findsOneWidget);
        await tester.tap(btn);
        await tester.pumpAndSettle();
        expect(rewindTapped, isTrue);
      },
    );

    testWidgets(
      'CheckpointRewindDialog handles long Git hunk headers and compact 320px width without RenderFlex overflow',
      (tester) async {
        tester.view.physicalSize = const Size(320, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final ticket = TicketSummary(
          id: 'T-longhunk',
          shortName: 'Long hunk',
          title: 'Long hunk',
          phase: TicketPhase.idle,
          createdAt: 1730000000000,
          updatedAt: 1730000005000,
        );
        final env = await setupBlocs(tester, ticket: ticket);
        env.fake.checkpointsByTicket['T-longhunk'] =
            const TicketCheckpointsSnapshot(
              ticketId: 'T-longhunk',
              isGitWorkspace: true,
              hasUncommittedChanges: true,
              checkpoints: [
                TicketCheckpointView(
                  id: 'cp_long',
                  ticketId: 'T-longhunk',
                  assignmentId: 'A-1',
                  ref: 'refs/superagent/checkpoints/T-longhunk/cp_long',
                  kind: 'turn',
                  filesChanged: true,
                  changedFileCount: 1,
                  promptSnippet: 'Refactor authentication retry pipeline',
                  createdAt: 1730000000000,
                ),
              ],
            );
        const longHeader =
            '@@ -100,4 +100,5 @@ class VeryLongAuthenticationRetryClientControllerWithExponentialBackoffAndCircuitBreaker implements DisposableInterface';
        env.fake.checkpointDiffsByKey['T-longhunk:cp_long'] =
            const TicketCheckpointDiff(
              ticketId: 'T-longhunk',
              checkpointId: 'cp_long',
              totalAdditions: 2,
              totalDeletions: 1,
              truncated: true,
              files: [
                CheckpointDiffFile(
                  path: 'src/features/authentication/very_long_retry_client_controller.ts',
                  status: 'modified',
                  additions: 2,
                  deletions: 1,
                  truncated: true,
                  diff:
                      '$longHeader\n'
                      ' async send() {\n'
                      '-  return oldSend();\n'
                      '+  return newSend();\n',
                ),
              ],
            );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: BlocProvider<TicketDetailBloc>.value(
                value: env.detail,
                child: Builder(
                  builder: (ctx) => Center(
                    child: SaButton.custom(
                      key: const Key('test.openCompactRewind'),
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

        await tester.tap(find.byKey(const Key('test.openCompactRewind')));
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('shell.rewindDialog')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rewindDialog.diffTruncated')),
          findsOneWidget,
        );
        expect(find.textContaining('@@ -100,4 +100,5 @@'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.textContaining('newSend()'),
          24,
          scrollable: find.descendant(
            of: find.byKey(const Key('shell.rewindDialog.diffViewer')),
            matching: find.byType(Scrollable),
          ),
        );
        expect(find.textContaining('newSend()'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'rapid diff switch preserves B error when slow A completes and ignores stale pre-refresh diffs',
      (tester) async {
        final ticket = TicketSummary(
          id: 'T-race',
          shortName: 'Race',
          title: 'Race',
          phase: TicketPhase.idle,
          createdAt: 1730000000000,
          updatedAt: 1730000005000,
        );
        final env = await setupBlocs(tester, ticket: ticket);
        env.fake.checkpointsByTicket['T-race'] =
            const TicketCheckpointsSnapshot(
              ticketId: 'T-race',
              isGitWorkspace: true,
              hasUncommittedChanges: false,
              checkpoints: [
                TicketCheckpointView(
                  id: 'cp_A',
                  ticketId: 'T-race',
                  ref: 'refs/superagent/checkpoints/T-race/cp_A',
                  kind: 'turn',
                  createdAt: 1730000100000,
                ),
                TicketCheckpointView(
                  id: 'cp_B',
                  ticketId: 'T-race',
                  ref: 'refs/superagent/checkpoints/T-race/cp_B',
                  kind: 'turn',
                  createdAt: 1730000000000,
                ),
              ],
            );

        final completerA = Completer<TicketCheckpointDiff>();
        env.fake.onCheckpointDiff = (ticketId, checkpointId) {
          if (checkpointId == 'cp_A') return completerA.future;
          return Future<TicketCheckpointDiff>.error(Exception('boom B'));
        };

        // Start slow A, then immediately request failing B.
        env.detail.add(
          const TicketCheckpointDiffRequested(
            ticketId: 'T-race',
            checkpointId: 'cp_A',
          ),
        );
        env.detail.add(
          const TicketCheckpointDiffRequested(
            ticketId: 'T-race',
            checkpointId: 'cp_B',
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(env.detail.state.checkpointDiffErrors['cp_B'], isNotNull);
        expect(env.detail.state.loadingCheckpointDiffIds, contains('cp_A'));

        // Slow A completes now: must NOT clear B's error!
        completerA.complete(
          const TicketCheckpointDiff(
            ticketId: 'T-race',
            checkpointId: 'cp_A',
            files: [],
            totalAdditions: 0,
            totalDeletions: 0,
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(env.detail.state.checkpointDiffs['cp_A'], isNotNull);
        expect(env.detail.state.checkpointDiffErrors['cp_B'], isNotNull);
        expect(env.detail.state.loadingCheckpointDiffIds, isEmpty);

        // Epoch guard: an in-flight diff started before TicketCheckpointsRequested
        // must be dropped when it resolves after the refresh.
        final staleCompleter = Completer<TicketCheckpointDiff>();
        env.fake.onCheckpointDiff = (_, _) => staleCompleter.future;
        env.detail.add(
          const TicketCheckpointDiffRequested(
            ticketId: 'T-race',
            checkpointId: 'cp_A',
            forceRefresh: true,
          ),
        );
        await tester.pump();
        env.detail.add(const TicketCheckpointsRequested(ticketId: 'T-race'));
        await tester.pumpAndSettle();

        staleCompleter.complete(
          const TicketCheckpointDiff(
            ticketId: 'T-race',
            checkpointId: 'cp_A',
            files: [],
            totalAdditions: 0,
            totalDeletions: 0,
          ),
        );
        await tester.pump();

        expect(env.detail.state.checkpointDiffs, isEmpty);
      },
    );

    testWidgets(
      'RightPanelTaskDetail inline rewind binds explicit assignmentId strictly without fallthrough or -1000ms mis-binding',
      (tester) async {
        final ticket = TicketSummary(
          id: 'T-inline',
          shortName: 'Inline',
          title: 'Inline',
          phase: TicketPhase.idle,
          createdAt: 1730000000000,
          updatedAt: 1730000050000,
        );
        final env = await setupBlocs(tester, ticket: ticket);
        final mainSession = MainSessionBloc(
          connection: env.conn,
          board: env.board,
          detail: env.detail,
        );
        addTearDown(mainSession.close);

        final detailState = TicketDetailState(
          openTicketId: ticket.id,
          ticket: ticket,
          checkpointsIsGitWorkspace: true,
          inputs: const [
            // Turn 1: explicit assignmentId A-1 -> has checkpoint cp_1.
            TicketInput(
              id: 'trigger:tr1',
              author: 'alice',
              source: 'gui',
              text: 'First turn prompt',
              url: '',
              assignmentId: 'A-1',
              at: 1730000001000,
            ),
            // Turn 2: explicit assignmentId A-no-cp -> assignment had NO checkpoint; must stay unbound.
            TicketInput(
              id: 'input:2',
              author: 'alice',
              source: 'gui',
              text: 'Second turn without checkpoint',
              url: '',
              assignmentId: 'A-no-cp',
              at: 1730000002000,
            ),
            // Turn 3: rapid follow-up without assignmentId 500ms after cp_1; must NOT bind cp_1 via -1000ms slack.
            TicketInput(
              id: 'input:3',
              author: 'alice',
              source: 'gui',
              text: 'Rapid follow-up',
              url: '',
              at: 1730000001500,
            ),
          ],
          checkpoints: const [
            TicketCheckpointView(
              id: 'cp_1',
              ticketId: 'T-inline',
              assignmentId: 'A-1',
              ref: 'refs/superagent/checkpoints/T-inline/cp_1',
              kind: 'turn',
              filesChanged: true,
              changedFileCount: 1,
              createdAt: 1730000001100,
            ),
          ],
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: env.conn),
              BlocProvider.value(value: env.board),
              BlocProvider.value(value: env.detail),
              BlocProvider.value(value: mainSession),
            ],
            child: MaterialApp(
              theme: ThemeData(extensions: const [AppVisualTokens.light]),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: RightPanelTaskDetail(
                    ticket: ticket,
                    detail: detailState,
                    session: mainSession.state,
                    gov: const GovernanceState(),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Exactly 1 inline rewind button exists (for Turn 1 only — neither Turn 2 nor Turn 3 stole cp_1).
        final rewindButtons = find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith(
                'shell.rightPanel.rewind.',
              ),
        );
        expect(rewindButtons, findsOneWidget);
      },
    );
  });
}
