import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/ui_labels.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/right_panel_task_detail.dart';
import 'package:superagent_gui/features/tickets/ui/detail/task_diagnostics_tab.dart';
import 'package:superagent_gui/features/tickets/ui/detail/ticket_execution_view.dart';
import 'package:superagent_gui/features/tickets/ui/detail/ticket_session_progress.dart';
import 'package:superagent_gui/features/tickets/ui/detail/worker_stream_tab.dart';
import 'package:superagent_gui/features/tickets/ui/shared/ticket_list_tile.dart';
import 'package:superagent_gui/features/conversation/ui/activity_widgets.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_merge.dart';

import 'support/fake_transport.dart';

void main() {
  group('Worker Live Progress Models & Zero-Poll State', () {
    test('ticketSessionSummaryLine folds a settled run into one line', () {
      TicketActivity tool(int id, String name) => TicketActivity(
        id: id,
        assignmentId: 'A-1',
        kind: 'tool',
        text: name,
        meta: ActivityMeta(tool: name),
        at: 1000 + id,
      );

      expect(
        ticketSessionSummaryLine([
          for (var i = 1; i <= 12; i++) tool(i, 'bash'),
          tool(13, 'read'),
          tool(14, 'read_file'),
          tool(15, 'web_search'),
        ]),
        '运行了 12 个命令，读取了 2 个文件，并使用了 1 个其他工具',
      );
      expect(
        ticketSessionSummaryLine([tool(1, 'edit'), tool(2, 'write')]),
        '修改了 2 个文件',
      );
      // Non-tool steps never inflate the tool counts.
      expect(
        ticketSessionSummaryLine([
          const TicketActivity(
            id: 1,
            assignmentId: 'A-1',
            kind: 'text',
            text: 'narration',
            at: 1000,
          ),
          tool(2, 'shell'),
        ]),
        '运行了 1 个命令',
      );
      expect(
        ticketSessionSummaryLine([
          const TicketActivity(
            id: 1,
            assignmentId: 'A-1',
            kind: 'thinking',
            text: 'thinking',
            at: 1000,
          ),
        ]),
        '1 个过程步骤',
      );
    });

    test('splitActivitiesByReply assigns each step to one reply', () {
      ConversationItemView person(int id, int at) => ConversationItemView(
        id: id,
        speaker: 'person',
        author: 'alice',
        text: 'ask $id',
        at: at,
      );
      ConversationItemView reply(int id, int at) => ConversationItemView(
        id: id,
        speaker: 'role',
        author: 'coder',
        text: 'reply $id',
        at: at,
      );
      TicketActivity step(int id, int at) => TicketActivity(
        id: id,
        assignmentId: 'A-1',
        kind: 'tool',
        text: 'Bash',
        meta: const ActivityMeta(tool: 'Bash'),
        at: at,
      );

      final split = splitActivitiesByReply(
        [person(1, 100), reply(2, 300), person(3, 400), reply(4, 700)],
        [step(10, 200), step(11, 250), step(12, 500), step(13, 900)],
      );

      // Turn 1: the two steps between the ask and its reply.
      expect(split.byItem[2]?.map((a) => a.id), [10, 11]);
      // Turn 2: the step between the second ask and its reply.
      expect(split.byItem[4]?.map((a) => a.id), [12]);
      // An ask never owns steps.
      expect(split.byItem[1], isNull);
      expect(split.byItem[3], isNull);
      // Nothing is counted twice, and what ran after the last reply is the
      // still-open turn.
      expect(split.trailing.map((a) => a.id), [13]);
    });

    test('parses rich ActivityMeta, legacy activity without meta, TicketSummary.latestActivity, and HubChangeEvent.activity', () {
      final rich = TicketActivity.fromJson({
        'id': 7,
        'assignmentId': 'A-1',
        'kind': 'tool',
        'text': 'Bash',
        'meta': {
          'callId': 'c-1',
          'tool': 'Bash',
          'target': 'npm test',
          'status': 'ok',
          'durationMs': 1800,
        },
        'at': 5000,
      });
      expect(rich.isTool, isTrue);
      expect(rich.toolName, 'Bash');
      expect(rich.meta?.callId, 'c-1');
      expect(rich.meta?.target, 'npm test');
      expect(rich.meta?.isOk, isTrue);
      expect(rich.meta?.durationMs, 1800);

      final legacy = TicketActivity.fromJson({
        'id': 8,
        'assignmentId': 'A-1',
        'kind': 'tool',
        'text': 'Read',
        'at': 5100,
      });
      expect(legacy.isTool, isTrue);
      expect(legacy.meta, isNull);
      expect(legacy.toolName, 'Read');

      final summary = TicketSummary.fromJson({
        'id': 'T-1',
        'shortName': 't-1',
        'phase': 'working',
        'activityCount': 4,
        'latestActivity': {
          'id': 9,
          'assignmentId': 'A-1',
          'kind': 'thinking',
          'text': '正在思考…',
          'meta': {'status': 'running'},
          'at': 5200,
        },
      });
      expect(summary.activityCount, 4);
      expect(summary.latestActivity?.isThinking, isTrue);
      expect(summary.latestActivity?.isRunning, isTrue);

      final change = HubChangeEvent.fromJson({
        'kind': 'ticket.activity',
        'ticketId': 'T-1',
        'activity': {
          'id': 10,
          'assignmentId': 'A-1',
          'kind': 'tool',
          'text': 'Edit',
          'meta': {'callId': 'c-2', 'target': 'src/a.ts', 'status': 'running'},
          'at': 5300,
        },
      });
      expect(change.kind, 'ticket.activity');
      expect(change.ticketId, 'T-1');
      expect(change.activity?.id, 10);
      expect(change.activity?.meta?.target, 'src/a.ts');
    });

    test(
      'mergeTicketActivities upserts in-place by id even on a non-last item',
      () {
        const a1 = TicketActivity(
          id: 1,
          assignmentId: 'A-1',
          kind: 'tool',
          text: 'Read',
          meta: ActivityMeta(
            callId: 'c1',
            tool: 'Read',
            target: 'lib/a.dart',
            status: 'running',
          ),
          at: 1000,
        );
        const a2 = TicketActivity(
          id: 2,
          assignmentId: 'A-1',
          kind: 'tool',
          text: 'Bash',
          meta: ActivityMeta(
            callId: 'c2',
            tool: 'Bash',
            target: 'flutter test',
            status: 'running',
          ),
          at: 1100,
        );
        final initial = mergeTicketActivities(const {}, 'T-1', const [a1, a2]);
        expect(initial['T-1']?.length, 2);
        expect(initial['T-1']![0].isRunning, isTrue);

        const a1Done = TicketActivity(
          id: 1,
          assignmentId: 'A-1',
          kind: 'tool',
          text: 'Read',
          meta: ActivityMeta(
            callId: 'c1',
            tool: 'Read',
            target: 'lib/a.dart',
            status: 'ok',
            durationMs: 250,
          ),
          at: 1000,
        );
        final updated = mergeTicketActivities(initial, 'T-1', const [a1Done]);
        expect(identical(updated, initial), isFalse);
        expect(updated['T-1']?.length, 2);
        expect(updated['T-1']![0].meta?.isOk, isTrue);
        expect(updated['T-1']![0].meta?.durationMs, 250);
      },
    );

    test('TicketBoardCubit applies pushed WS ticket.activity in-place with zero tickets() refetch and without double-counting', () async {
      final fake = FakeTransport();
      fake.currentTickets = const [
        TicketSummary(
          id: 'T-501',
          shortName: 't-501',
          title: 'Optimize runner',
          phase: TicketPhase.working,
        ),
      ];
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final board = TicketBoardCubit(connection: conn);
      addTearDown(() async {
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);
      await board.refresh();
      fake.calls.clear();

      // Push initial running tool activity over WS.
      fake.emitHubChange(
        'ticket.activity',
        ticketId: 'T-501',
        activity: const TicketActivity(
          id: 11,
          assignmentId: 'A-1',
          kind: 'tool',
          text: 'Bash',
          meta: ActivityMeta(
            callId: 'call-11',
            tool: 'Bash',
            target: 'npm test',
            status: 'running',
          ),
          at: 2000,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(fake.calls.where((c) => c == 'tickets'), isEmpty);
      expect(board.state.activitiesFor('T-501').length, 1);
      expect(board.state.byId('T-501')?.activityCount, 1);
      expect(
        board.state.byId('T-501')?.latestActivity?.meta?.status,
        'running',
      );

      // Push completion for the SAME id: merges in-place without incrementing activityCount.
      fake.emitHubChange(
        'ticket.activity',
        ticketId: 'T-501',
        activity: const TicketActivity(
          id: 11,
          assignmentId: 'A-1',
          kind: 'tool',
          text: 'Bash',
          meta: ActivityMeta(
            callId: 'call-11',
            tool: 'Bash',
            target: 'npm test',
            status: 'ok',
            durationMs: 1800,
          ),
          at: 2000,
        ),
      );
      await Future<void>.delayed(Duration.zero);

      expect(fake.calls.where((c) => c == 'tickets'), isEmpty);
      expect(board.state.activitiesFor('T-501').length, 1);
      expect(board.state.activitiesFor('T-501').first.meta?.isOk, isTrue);
      expect(board.state.byId('T-501')?.activityCount, 1);
      expect(board.state.byId('T-501')?.latestActivity?.meta?.durationMs, 1800);
    });
  });

  group('Worker Live Progress Widgets', () {
    Widget wrap(Widget child) {
      return MaterialApp(
        theme: ThemeData(extensions: const [AppVisualTokens.light]),
        home: FTheme(
          data: systemCjkLightDesktopTheme,
          child: Scaffold(body: SizedBox(width: 420, child: child)),
        ),
      );
    }

    testWidgets(
      'ActivityGroup renders status-only thinking, rich tool duration and expandable error detail, and legacy tool fallback',
      (tester) async {
        const activities = <TicketActivity>[
          TicketActivity(
            id: 1,
            assignmentId: 'A-1',
            kind: 'thinking',
            text: '正在思考…',
            meta: ActivityMeta(status: 'ok', durationMs: 600),
            at: 1000,
          ),
          TicketActivity(
            id: 2,
            assignmentId: 'A-1',
            kind: 'tool',
            text: 'Bash',
            meta: ActivityMeta(
              callId: 'c-1',
              tool: 'Bash',
              target: 'npm test',
              status: 'ok',
              durationMs: 1800,
            ),
            at: 2000,
          ),
          TicketActivity(
            id: 3,
            assignmentId: 'A-1',
            kind: 'tool',
            text: 'Read',
            meta: ActivityMeta(
              callId: 'c-2',
              tool: 'Read',
              target: 'src/missing.ts',
              status: 'error',
              durationMs: 150,
              detail: 'ENOENT: src/missing.ts',
            ),
            at: 3000,
          ),
          TicketActivity(
            id: 4,
            assignmentId: 'A-1',
            kind: 'tool',
            text: 'Bash',
            at: 4000,
          ),
          TicketActivity(
            id: 5,
            assignmentId: 'A-1',
            kind: 'thinking',
            text: '正在思考…',
            meta: ActivityMeta(status: 'running'),
            at: 5000,
          ),
        ];

        await tester.pumpWidget(
          wrap(const ActivityGroup(activities: activities, live: true)),
        );
        // Bounded pump because the latest running thinking row shimmers.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // 5 items visible (liveTailCount bumped from 2 to 5).
        expect(find.byKey(const Key('shell.activity.1')), findsOneWidget);
        expect(find.byKey(const Key('shell.activity.5')), findsOneWidget);
        expect(find.text('思考'), findsOneWidget);
        expect(find.text('正在思考…'), findsOneWidget);
        expect(find.text('1.8s'), findsOneWidget);
        expect(find.text('调用工具 Bash'), findsOneWidget);

        // Error tool row reveals selectable error detail on tap without affecting thinking rows.
        expect(find.text('ENOENT: src/missing.ts'), findsNothing);
        await tester.tap(find.byKey(const Key('shell.activity.errorToggle.3')));
        await tester.pump();
        expect(find.text('ENOENT: src/missing.ts'), findsOneWidget);
      },
    );

    testWidgets(
      'TicketListTile displays TicketSummary.latestActivity and activityCount when cached activities are empty',
      (tester) async {
        const ticket = TicketSummary(
          id: 'T-777',
          shortName: 't-777',
          title: 'Run CI checks',
          role: 'coder',
          phase: TicketPhase.working,
          activityCount: 4,
          latestActivity: TicketActivity(
            id: 21,
            assignmentId: 'A-777',
            kind: 'tool',
            text: 'Bash',
            meta: ActivityMeta(
              callId: 'c-21',
              tool: 'Bash',
              target: 'flutter test',
              status: 'running',
            ),
            at: 1_700_000_000_000,
          ),
        );

        await tester.pumpWidget(
          wrap(TicketListTile(ticket: ticket, selected: false, onTap: () {})),
        );
        await tester.pump();

        expect(find.textContaining('正在执行 flutter test'), findsOneWidget);
        expect(find.text('4 条动态'), findsOneWidget);
      },
    );

    test('parses verbose ActivityMeta, TodoProgressItem, TraceEntryView.running, and RunStreamChunk', () {
      final act = TicketActivity.fromJson({
        'id': 30,
        'assignmentId': 'A-9',
        'kind': 'todo',
        'text': '1/2 · Run tests',
        'meta': {
          'actor': 'role',
          'role': 'coder',
          'thinkingText': 'Checking edge case',
          'inputSummary': '-1 / +1 行',
          'output': 'all green',
          'todos': [
            {'content': 'Patch code', 'status': 'completed'},
            {
              'content': 'Run tests',
              'status': 'in_progress',
              'activeForm': 'Running tests',
            },
          ],
        },
        'at': 9000,
      });
      expect(act.isTodo, isTrue);
      expect(act.isRoleActor, isTrue);
      expect(act.meta?.role, 'coder');
      expect(act.meta?.thinkingText, 'Checking edge case');
      expect(act.meta?.inputSummary, '-1 / +1 行');
      expect(act.meta?.output, 'all green');
      expect(act.meta?.todos.length, 2);
      expect(act.meta!.todos.last.activeForm, 'Running tests');

      final trace = TraceEntryView.fromJson({
        'seq': 1,
        'at': 1000,
        'kind': 'assignment.started',
        'running': true,
        'data': {'assignmentId': 'A-9'},
      });
      expect(trace.running, isTrue);

      final chunk = RunStreamChunk.fromJson({
        'assignmentId': 'A-9',
        'running': true,
        'restricted': false,
        'events': [
          {
            'seq': 1,
            'kind': 'tool_use',
            'summary': 'Bash npm test',
            'detail': 'npm test',
            'raw': '{"type":"tool_use"}',
          },
        ],
        'stderr': 'warn line',
        'nextOffset': 128,
        'nextStderrOffset': 9,
        'totalBytes': 256,
        'totalStderrBytes': 9,
        'hasMore': true,
      });
      expect(chunk.running, isTrue);
      expect(chunk.events.single.kind, 'tool_use');
      expect(chunk.nextOffset, 128);
      expect(chunk.hasMore, isTrue);
    });

    testWidgets(
      'TicketExecutionView renders >8 steps unclamped, pinned todo card, role/worker segments, flat rows that expand on tap, auto-expanded error, and filters',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: board,
          pollInterval: null,
        );
        addTearDown(() async {
          await detailBloc.close();
          await board.close();
          await conn.close();
        });

        const ticket = TicketSummary(
          id: 'T-exec',
          shortName: 't-exec',
          title: 'Deep refactor',
          phase: TicketPhase.working,
        );
        final activities = <TicketActivity>[
          const TicketActivity(
            id: 1,
            assignmentId: 'role:coder',
            kind: 'thinking',
            text: '正在思考…',
            meta: ActivityMeta(
              status: 'ok',
              actor: 'role',
              role: 'coder',
              thinkingText: 'PLAN_THOUGHT_VISIBLE',
            ),
            at: 1000,
          ),
          const TicketActivity(
            id: 2,
            assignmentId: 'A-exec',
            kind: 'todo',
            text: '1/2 · Run tests',
            meta: ActivityMeta(
              actor: 'worker',
              todos: [
                TodoProgressItem(content: 'Edit code', status: 'completed'),
                TodoProgressItem(content: 'Run tests', status: 'in_progress'),
              ],
            ),
            at: 1100,
          ),
          for (var i = 3; i <= 10; i++)
            TicketActivity(
              id: i,
              assignmentId: 'A-exec',
              kind: 'tool',
              text: i == 10 ? 'Bash' : 'Read',
              meta: ActivityMeta(
                callId: 'c-$i',
                tool: i == 10 ? 'Bash' : 'Read',
                target: i == 10 ? 'npm test' : 'src/f$i.ts',
                status: i == 10 ? 'error' : 'ok',
                durationMs: 100 + i,
                actor: 'worker',
                inputSummary: i == 3 ? '-1 / +1 行\n- old\n+ new' : null,
                output: i == 3 ? 'READ_OUTPUT_BODY' : null,
                detail: i == 10 ? 'FAIL: assertion failed' : null,
              ),
              at: 1000 + i * 100,
            ),
        ];
        final detailState = TicketDetailState(
          openTicketId: 'T-exec',
          ticket: ticket,
          activity: activities,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: conn),
                  BlocProvider.value(value: board),
                  BlocProvider.value(value: detailBloc),
                ],
                child: Scaffold(
                  body: SizedBox(
                    width: 680,
                    height: 900,
                    child: TicketExecutionView(
                      ticket: ticket,
                      detail: detailState,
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

        expect(
          find.byKey(const Key('shell.execution.todoCard')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.execution.segment.role:coder')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.execution.segment.A-exec')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.execution.step.1')), findsOneWidget);
        expect(find.text('PLAN_THOUGHT_VISIBLE'), findsNothing);
        await tester.tap(
          find.byKey(const Key('shell.execution.thinkingToggle.1')),
        );
        await tester.pump();
        expect(find.text('PLAN_THOUGHT_VISIBLE'), findsOneWidget);

        // A tool row is one quiet line; what it ran stays hidden until tapped.
        expect(
          find.byKey(const Key('shell.execution.inputBody.3')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.execution.outputBody.3')),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('shell.execution.stepToggle.3')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const Key('shell.execution.inputBody.3')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.execution.outputBody.3')),
          findsOneWidget,
        );

        // Scroll down inside the unclamped live list to reach step 10 (beyond 8 steps).
        await tester.scrollUntilVisible(
          find.byKey(const Key('shell.execution.step.10')),
          200,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('shell.execution.liveList')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.execution.step.10')),
          findsOneWidget,
        );
        // Error body is auto-expanded; thinking/input/output stay collapsed until opened.
        expect(
          find.byKey(const Key('shell.execution.errorBody.10')),
          findsOneWidget,
        );

        // Filter: errors only hides non-error step 3.
        await tester.tap(
          find.byKey(const Key('shell.execution.filter.errors')),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.execution.step.10')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.execution.step.3')), findsNothing);
      },
    );

    testWidgets(
      'WorkerStreamTab supports raw toggle, event filter, stderr view, and secret restricted banner',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: board,
          pollInterval: null,
        );
        addTearDown(() async {
          await detailBloc.close();
          await board.close();
          await conn.close();
        });

        const ticket = TicketSummary(
          id: 'T-s',
          shortName: 't-s',
          title: 'Stream view',
          phase: TicketPhase.working,
        );
        const normalStream = RunStreamState(
          assignmentId: 'A-1',
          running: false,
          events: [
            RunStreamLine(
              seq: 1,
              kind: 'tool_use',
              summary: 'Bash npm test',
              raw: '{"raw":"tool_payload"}',
            ),
            RunStreamLine(
              seq: 2,
              kind: 'assistant',
              summary: 'Checking test output',
              raw: '{"raw":"text_payload"}',
            ),
          ],
          stderr: 'stderr sample line',
        );
        final normalDetail = TicketDetailState(
          openTicketId: 'T-s',
          ticket: ticket,
          trace: const [
            TraceEntryView(
              seq: 1,
              at: 1000,
              kind: 'assignment.started',
              assignmentId: 'A-1',
              data: {'assignmentId': 'A-1'},
            ),
          ],
          runStreams: const {'A-1': normalStream},
        );

        Widget host(TicketDetailState state) => MaterialApp(
          theme: ThemeData(extensions: const [AppVisualTokens.light]),
          home: FTheme(
            data: systemCjkLightDesktopTheme,
            child: MultiBlocProvider(
              providers: [
                BlocProvider.value(value: conn),
                BlocProvider.value(value: board),
                BlocProvider.value(value: detailBloc),
              ],
              child: Scaffold(
                body: SizedBox(
                  width: 680,
                  height: 700,
                  child: WorkerStreamTab(
                    ticket: ticket,
                    detail: state,
                    initialAssignmentId: 'A-1',
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.pumpWidget(host(normalDetail));
        await tester.pump();
        expect(find.textContaining('Bash npm test'), findsOneWidget);
        expect(find.textContaining('tool_payload'), findsNothing);

        await tester.tap(
          find.byKey(const Key('shell.execution.stream.rawToggle')),
        );
        await tester.pump();
        expect(find.textContaining('tool_payload'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.execution.stream.filter.stderr')),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.execution.stream.stderrView')),
          findsOneWidget,
        );
        expect(find.textContaining('stderr sample line'), findsOneWidget);

        // Restricted secret data class banner.
        final secretDetail = TicketDetailState(
          openTicketId: 'T-s',
          ticket: ticket,
          trace: const [
            TraceEntryView(
              seq: 1,
              at: 1000,
              kind: 'assignment.started',
              assignmentId: 'A-1',
              data: {'assignmentId': 'A-1'},
            ),
          ],
          runStreams: const {
            'A-1': RunStreamState(
              assignmentId: 'A-1',
              restricted: true,
              restrictionReason: 'secret_data_class',
            ),
          },
        );
        await tester.pumpWidget(host(secretDetail));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.execution.stream.restricted')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'TaskDiagnosticsTab renders live analysis timing/effects, why, trace, and feedback confirmation',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: board,
          pollInterval: null,
        );
        addTearDown(() async {
          await detailBloc.close();
          await board.close();
          await conn.close();
        });

        const ticket = TicketSummary(
          id: 'T-diag',
          shortName: 't-diag',
          title: 'Diag ticket',
          phase: TicketPhase.working,
        );
        const detailState = TicketDetailState(
          openTicketId: 'T-diag',
          ticket: ticket,
          why: WhyExplanation(
            ref: 'T-diag',
            outcome: 'accepted',
            reason: 'rule match',
          ),
          trace: [
            TraceEntryView(
              seq: 1,
              at: 1000,
              kind: 'assignment.started',
              assignmentId: 'A-d1',
              data: {'assignmentId': 'A-d1'},
            ),
          ],
          runDetails: {
            'A-d1': TraceEntryView(
              seq: 1,
              at: 1000,
              kind: 'assignment.started',
              running: true,
              analysis: RunAnalysisView(
                timingBreakdown: RunTimingBreakdown(
                  generationMs: 500,
                  readSearchMs: 100,
                  commandMs: 300,
                  toolMs: 0,
                  totalMs: 900,
                ),
                effects: [
                  RunEffectEntry(kind: 'shell', target: 'npm test', count: 2),
                  RunEffectEntry(
                    kind: 'shell',
                    target: 'flutter analyze',
                    count: 1,
                    failed: true,
                  ),
                ],
                steps: [],
                stepCount: 0,
              ),
            ),
          },
          submittedFeedbackLabels: {'correct'},
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: conn),
                  BlocProvider.value(value: board),
                  BlocProvider.value(value: detailBloc),
                ],
                child: const Scaffold(
                  body: SizedBox(
                    width: 680,
                    height: 800,
                    child: TaskDiagnosticsTab(
                      ticket: ticket,
                      detail: detailState,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.execution.diagnostics.why')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspector.runTiming.A-d1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspector.runEffects.A-d1')),
          findsOneWidget,
        );
        expect(find.textContaining('shell: npm test ×2'), findsOneWidget);
        final failedEffectFinder = find.text('shell: flutter analyze [失败]');
        expect(failedEffectFinder, findsOneWidget);
        final failedEffectText = tester.widget<Text>(failedEffectFinder);
        expect(failedEffectText.style?.color, AppVisualTokens.light.dangerText);
        expect(
          find.byKey(const Key('shell.feedback.confirmation')),
          findsOneWidget,
        );
      },
    );

    test('TicketActivity.toolName strips legacy role prefix when meta.tool is absent', () {
      const legacy = TicketActivity(
        id: 1,
        assignmentId: 'role:PlanOrchestrator',
        kind: 'tool',
        text: 'PlanOrchestrator: bash',
        at: 1000,
      );
      expect(legacy.toolName, 'bash');

      const withMeta = TicketActivity(
        id: 2,
        assignmentId: 'role:PlanOrchestrator',
        kind: 'tool',
        text: 'PlanOrchestrator: bash',
        meta: ActivityMeta(tool: 'shell'),
        at: 1001,
      );
      expect(withMeta.toolName, 'shell');

      const mismatchedPrefix = TicketActivity(
        id: 3,
        assignmentId: 'role:coder',
        kind: 'tool',
        text: 'other: bash',
        at: 1002,
      );
      expect(mismatchedPrefix.toolName, 'other: bash');
    });

    testWidgets(
      'TicketExecutionView counts legacy role bash, shows one-line tool rows, and expands full multiline commands and spawn instructions on tap',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: board,
          pollInterval: null,
        );
        addTearDown(() async {
          await detailBloc.close();
          await board.close();
          await conn.close();
        });

        const ticket = TicketSummary(
          id: 'T-cmd',
          shortName: 't-cmd',
          title: 'Command display',
          phase: TicketPhase.working,
        );
        final detailState = TicketDetailState(
          openTicketId: 'T-cmd',
          ticket: ticket,
          activity: const [
            TicketActivity(
              id: 1,
              assignmentId: 'role:PlanOrchestrator',
              kind: 'tool',
              text: 'PlanOrchestrator: bash',
              at: 1000,
            ),
            TicketActivity(
              id: 2,
              assignmentId: 'role:PlanOrchestrator',
              kind: 'tool',
              text: 'bash',
              meta: ActivityMeta(
                callId: 'b1',
                tool: 'bash',
                target: 'cd repo && cli pod update',
                inputSummary: 'cd repo\nexport FOO=1\ncli pod update',
                status: 'ok',
                durationMs: 1200,
                actor: 'role',
                role: 'PlanOrchestrator',
              ),
              at: 1100,
            ),
            TicketActivity(
              id: 3,
              assignmentId: 'A-codex',
              kind: 'tool',
              text: 'shell',
              meta: ActivityMeta(
                callId: 's1',
                tool: 'shell',
                target: 'git status && npm test',
                inputSummary: 'git status\nnpm test -- --watch=false',
                status: 'ok',
                durationMs: 450,
                actor: 'worker',
              ),
              at: 1200,
            ),
            TicketActivity(
              id: 4,
              assignmentId: 'role:PlanOrchestrator',
              kind: 'tool',
              text: 'spawn',
              meta: ActivityMeta(
                callId: 'sp1',
                tool: 'spawn',
                target: 'coding · Run acceptance checks',
                inputSummary: 'Step 1: install app\nStep 2: verify UI',
                status: 'ok',
                actor: 'role',
                role: 'PlanOrchestrator',
              ),
              at: 1300,
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: conn),
                  BlocProvider.value(value: board),
                  BlocProvider.value(value: detailBloc),
                ],
                child: Scaffold(
                  body: SizedBox(
                    width: 680,
                    height: 900,
                    child: TicketExecutionView(
                      ticket: ticket,
                      detail: detailState,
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

        // Legacy PlanOrchestrator: bash + role bash + codex shell = 3 commands.
        expect(find.textContaining('命令 3'), findsOneWidget);

        // Each tool call is one line: name + target, details folded away.
        expect(find.byKey(const Key('shell.execution.step.1')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.execution.stepToggle.1')),
          findsNothing,
        );
        expect(
          find.textContaining('cd repo && cli pod update'),
          findsOneWidget,
        );
        expect(find.textContaining('git status && npm test'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.execution.inputBody.2')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.execution.inputBody.3')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.execution.inputBody.4')),
          findsNothing,
        );

        // Expand role bash full multiline command.
        await tester.tap(find.byKey(const Key('shell.execution.stepToggle.2')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const Key('shell.execution.inputBody.2')),
          findsOneWidget,
        );
        expect(find.textContaining('export FOO=1'), findsOneWidget);

        // Collapse back.
        await tester.tap(find.byKey(const Key('shell.execution.stepToggle.2')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const Key('shell.execution.inputBody.2')),
          findsNothing,
        );

        // Expand spawn instructions.
        await tester.tap(find.byKey(const Key('shell.execution.stepToggle.4')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const Key('shell.execution.inputBody.4')),
          findsOneWidget,
        );
        expect(find.textContaining('Step 2: verify UI'), findsOneWidget);
      },
    );

    testWidgets(
      'TaskDiagnosticsTab handles all four run-analysis states and retries on empty states',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: board,
          pollInterval: null,
        );
        addTearDown(() async {
          await detailBloc.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        const ticket = TicketSummary(
          id: 'T-diag-states',
          shortName: 't-diag-states',
          title: 'Run analysis states test',
          role: 'coder',
          phase: TicketPhase.ended,
        );
        const detailState = TicketDetailState(
          openTicketId: 'T-diag-states',
          ticket: ticket,
          trace: [
            TraceEntryView(
              seq: 1,
              at: 1000,
              kind: 'assignment.ended',
              assignmentId: 'A-unloaded',
              data: {'outcome': 'done'},
            ),
            TraceEntryView(
              seq: 2,
              at: 2000,
              kind: 'assignment.ended',
              assignmentId: 'A-noarch',
              data: {'outcome': 'stopped'},
            ),
            TraceEntryView(
              seq: 3,
              at: 3000,
              kind: 'assignment.ended',
              assignmentId: 'A-cleaned',
              data: {'outcome': 'done'},
            ),
            TraceEntryView(
              seq: 4,
              at: 4000,
              kind: 'assignment.ended',
              assignmentId: 'A-unparsed',
              data: {'outcome': 'done'},
            ),
            TraceEntryView(
              seq: 5,
              at: 5000,
              kind: 'assignment.ended',
              assignmentId: 'A-zero',
              data: {'outcome': 'done'},
            ),
            TraceEntryView(
              seq: 6,
              at: 6000,
              kind: 'assignment.started',
              assignmentId: 'A-running-noarch',
              data: {'assignmentId': 'A-running-noarch'},
            ),
          ],
          runDetails: {
            'A-noarch': TraceEntryView(
              seq: 2,
              at: 2000,
              kind: 'assignment.ended',
              assignmentId: 'A-noarch',
              data: {'outcome': 'stopped'},
            ),
            'A-running-noarch': TraceEntryView(
              seq: 6,
              at: 6000,
              kind: 'assignment.started',
              assignmentId: 'A-running-noarch',
              running: true,
              data: {'assignmentId': 'A-running-noarch'},
            ),
            'A-cleaned': TraceEntryView(
              seq: 3,
              at: 3000,
              kind: 'assignment.ended',
              assignmentId: 'A-cleaned',
              data: {'outcome': 'done', 'archive': '/tmp/missing'},
              files: [],
            ),
            'A-unparsed': TraceEntryView(
              seq: 4,
              at: 4000,
              kind: 'assignment.ended',
              assignmentId: 'A-unparsed',
              data: {'outcome': 'done', 'archive': '/tmp/present'},
              files: ['stdout.log'],
            ),
            'A-zero': TraceEntryView(
              seq: 5,
              at: 5000,
              kind: 'assignment.ended',
              assignmentId: 'A-zero',
              data: {'outcome': 'done', 'archive': '/tmp/zero'},
              files: ['stdout.log'],
              analysis: RunAnalysisView(
                timingBreakdown: RunTimingBreakdown(
                  generationMs: 0,
                  readSearchMs: 0,
                  commandMs: 0,
                  toolMs: 0,
                  totalMs: 0,
                ),
                effects: [],
                steps: [],
                stepCount: 0,
              ),
            ),
          },
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: conn),
                  BlocProvider.value(value: board),
                  BlocProvider.value(value: detailBloc),
                ],
                child: const Scaffold(
                  body: SizedBox(
                    width: 680,
                    height: 1200,
                    child: TaskDiagnosticsTab(
                      ticket: ticket,
                      detail: detailState,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // 1. Unloaded run shows load button and dispatches TicketRunDetailRequested.
        expect(
          find.byKey(const Key('shell.execution.loadRunAnalysis.A-unloaded')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.execution.loadRunAnalysis.A-unloaded')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('run:A-unloaded'));

        // 2a. Missing archive reason + retry.
        expect(
          find.byKey(const Key('shell.execution.runAnalysisEmpty.A-noarch')),
          findsOneWidget,
        );
        expect(find.text('该次执行无运行留档（可能已提前停止或未生成留档）'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.execution.reloadRunAnalysis.A-noarch')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('run:A-noarch'));

        // 2b. Cleaned archive directory reason + retry.
        expect(find.text('留档目录不存在或已清理，无法分析耗时与副作用'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.execution.reloadRunAnalysis.A-cleaned')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('run:A-cleaned'));

        // 2c. Unparsed data reason + retry.
        expect(
          find.text('未解析到耗时或副作用数据（若刚更新服务端代码，请重启 Hub 后重试）'),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.execution.reloadRunAnalysis.A-unparsed')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('run:A-unparsed'));

        // 3. Zero-data analysis reason + retry.
        expect(find.text('留档中无耗时或工具调用记录'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.execution.reloadRunAnalysis.A-zero')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('run:A-zero'));

        // 4. Running assignment without archive yet shows distinct copy + retry.
        expect(
          find.byKey(
            const Key('shell.execution.runAnalysisEmpty.A-running-noarch'),
          ),
          findsOneWidget,
        );
        expect(find.text('运行中，尚未生成留档（可稍后重新加载）'), findsOneWidget);
        await tester.tap(
          find.byKey(
            const Key('shell.execution.reloadRunAnalysis.A-running-noarch'),
          ),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('run:A-running-noarch'));
      },
    );

    testWidgets(
      'TaskDiagnosticsTab renders solo direct run duration, directExecutionNoLogHint, and feedback toast',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: board,
          pollInterval: null,
        );
        addTearDown(() async {
          await detailBloc.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        const ticket = TicketSummary(
          id: 'T-diag-solo',
          shortName: 't-diag-solo',
          title: 'Solo direct run diagnostics',
          role: 'Coder',
          phase: TicketPhase.ended,
        );
        const detailState = TicketDetailState(
          openTicketId: 'T-diag-solo',
          ticket: ticket,
          trace: [
            TraceEntryView(
              seq: 1,
              at: 10000,
              kind: 'role.dispatched',
              data: {'role': 'Coder'},
            ),
            TraceEntryView(
              seq: 2,
              at: 25000,
              kind: 'role.reported',
              assignmentId: 'A-solo-1',
              data: {'role': 'Coder', 'status': 'ready', 'direct': true},
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: conn),
                  BlocProvider.value(value: board),
                  BlocProvider.value(value: detailBloc),
                ],
                child: const ActionToastHost(
                  child: Scaffold(
                    body: SizedBox(
                      width: 680,
                      height: 800,
                      child: TaskDiagnosticsTab(
                        ticket: ticket,
                        detail: detailState,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('角色直接执行 · Coder · A-solo-1'), findsOneWidget);
        expect(
          find.textContaining('角色: Coder · 状态: ready · 耗时: 15 秒'),
          findsOneWidget,
        );
        expect(find.text(directExecutionNoLogHint), findsOneWidget);
        expect(
          find.byKey(const Key('shell.execution.loadRunAnalysis.A-solo-1')),
          findsNothing,
        );

        await tester.tap(
          find.byKey(const Key('shell.execution.feedback.correct')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('feedback:T-diag-solo:correct'));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        expect(find.text('已提交反馈：准确'), findsOneWidget);

        // Let toast auto-dismiss timer finish cleanly.
        await tester.pump(const Duration(seconds: 6));
      },
    );

    testWidgets(
      'RightPanelTaskDetail omits legacy executionLogButton and directs empty conversation to inline execution tab',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: board,
          pollInterval: null,
        );
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detailBloc,
          pollInterval: null,
        );
        addTearDown(() async {
          await mainSession.close();
          await detailBloc.close();
          await board.close();
          await conn.close();
        });

        const ticket = TicketSummary(
          id: 'T-empty-conv',
          shortName: 't-empty-conv',
          title: 'Empty conversation ticket',
          role: 'coder',
          phase: TicketPhase.ended,
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: conn),
                  BlocProvider.value(value: board),
                  BlocProvider.value(value: detailBloc),
                  BlocProvider.value(value: mainSession),
                ],
                child: const Scaffold(
                  body: SizedBox(
                    width: 680,
                    height: 800,
                    child: RightPanelTaskDetail(
                      ticket: ticket,
                      detail: TicketDetailState(
                        openTicketId: 'T-empty-conv',
                        ticket: ticket,
                      ),
                      session: MainSessionState(),
                      gov: GovernanceState(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.rightPanel.executionLogButton')),
          findsNothing,
        );
        expect(find.textContaining('执行过程'), findsOneWidget);
        expect(find.textContaining('执行日志'), findsNothing);
      },
    );
  });
}
