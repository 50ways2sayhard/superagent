import 'dart:io';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/dock/active_context_dock_tab.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/task_diagnostics_tab.dart';
import 'package:superagent_gui/features/tickets/ui/detail/ticket_execution_view.dart';
import 'package:superagent_gui/features/tickets/ui/detail/ticket_session_progress.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/context_snapshot_view.dart';
import 'package:superagent_gui/features/tickets/ui/shared/ticket_diagnostics_widgets.dart';

import 'support/fake_transport.dart';

TicketActivity _makeActivity(
  int id, {
  String assignmentId = 'A-1',
  String kind = 'tool',
  String status = 'ok',
  String tool = 'Bash',
  String? target,
  String? text,
  bool isError = false,
}) {
  return TicketActivity(
    id: id,
    assignmentId: assignmentId,
    kind: kind,
    text: text ?? tool,
    meta: kind == 'tool'
        ? ActivityMeta(
            callId: 'call-$id',
            tool: tool,
            target: target ?? 'cmd-$id',
            status: isError ? 'error' : status,
            detail: isError ? 'boom-$id' : null,
          )
        : null,
    at: 1_700_000_000_000 + id * 1000,
  );
}

TraceEntryView _makeTrace(
  int seq, {
  String kind = 'tool.called',
  String? assignmentId,
  Map<String, dynamic>? data,
}) {
  return TraceEntryView(
    seq: seq,
    kind: kind,
    at: 1_700_000_000_000 + seq * 1000,
    assignmentId: assignmentId,
    data: data ?? {'role': 'coder', 'status': 'ok', 'step': seq},
  );
}

void main() {
  group('Execution & diagnostics virtualization benchmarks and regressions', () {
    testWidgets(
      'ActiveContextDockTab and ContextSnapshotView have zero rebuilds across 100 streamed ticket.activity events on the open ticket',
      (tester) async {
        final fake = FakeTransport();
        fake.currentTickets = const [
          TicketSummary(
            id: 'T-open',
            shortName: 't-open',
            title: 'Long running open ticket',
            role: 'coder',
            phase: TicketPhase.working,
          ),
        ];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          debugOnRebuildDirtyWidget = null;
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          conn.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: conn, layoutCubit: layoutCubit),
        );
        await tester.pump();
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Open the ticket in TicketDetailBloc so ticket.activity events hit
        // TicketDetailBloc for the active open ticket.
        final detailBloc = BlocProvider.of<TicketDetailBloc>(
          tester.element(find.byKey(const Key('shell.centerStage'))),
        );
        detailBloc.add(const TicketPanelOpened('T-open'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Open the Right Dock and open ActiveContextDockTab explicitly (on-demand).
        final dockCubit = BlocProvider.of<RightDockCubit>(
          tester.element(find.byKey(const Key('shell.centerStage'))),
        );
        dockCubit.openContextTab();
        await tester.tap(
          find.byKey(const Key('shell.toggleRightInspectorButton')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(
          find.byKey(const Key('shell.rightDock.activeContext')),
          findsOneWidget,
        );
        expect(find.byType(ContextSnapshotView), findsOneWidget);

        var activeContextRebuilds = 0;
        var contextSnapshotRebuilds = 0;

        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          final w = e.widget;
          if (w is ActiveContextDockTab) activeContextRebuilds++;
          if (w is ContextSnapshotView) contextSnapshotRebuilds++;
        };

        final sw = Stopwatch()..start();
        for (var i = 1; i <= 100; i++) {
          fake.emitHubChange(
            'ticket.activity',
            ticketId: 'T-open',
            activity: _makeActivity(i, status: 'running', target: 'step-$i'),
          );
          await tester.pump();
        }
        sw.stop();

        debugPrint(
          '[BENCH] ActiveContextDockTab 100 open-ticket activity events: '
          'ActiveContextDockTab rebuilds=$activeContextRebuilds, '
          'ContextSnapshotView rebuilds=$contextSnapshotRebuilds, '
          'elapsed=${sw.elapsedMilliseconds}ms',
        );

        expect(detailBloc.state.activity.length, 100);
        expect(
          activeContextRebuilds,
          0,
          reason:
              'ActiveContextDockTab must not rebuild on ticket.activity stream',
        );
        expect(
          contextSnapshotRebuilds,
          0,
          reason:
              'ContextSnapshotView must not rebuild on ticket.activity stream',
        );
      },
    );

    testWidgets(
      'TicketExecutionView virtualizes 200 activity rows in fixed viewport and preserves auto-follow and settled folding',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);

        addTearDown(() async {
          debugOnRebuildDirtyWidget = null;
          await detailBloc.close();
          await board.close();
          await conn.close();
        });

        const ticket = TicketSummary(
          id: 'T-200',
          shortName: 't-200',
          title: '200-step execution',
          role: 'coder',
          phase: TicketPhase.working,
        );
        final activities = List<TicketActivity>.generate(
          200,
          (i) => _makeActivity(
            i + 1,
            assignmentId: i < 100 ? 'role:coder' : 'A-worker-1',
            target: 'step-${i + 1}',
            isError: i == 195,
          ),
        );
        final detail = TicketDetailState(
          openTicketId: 'T-200',
          ticket: ticket,
          activity: activities,
        );

        var stepRowBuilds = 0;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          if (e.widget is TicketSessionStepRow) {
            stepRowBuilds++;
          }
        };

        Widget buildHost(TicketSummary t, TicketDetailState d) {
          return MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: conn),
                  BlocProvider.value(value: board),
                  BlocProvider.value(value: detailBloc),
                ],
                child: Scaffold(
                  body: SizedBox(
                    width: 480,
                    height: 500,
                    child: TicketExecutionView(
                      ticket: t,
                      detail: d,
                      gov: const GovernanceState(),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        final sw = Stopwatch()..start();
        await tester.pumpWidget(buildHost(ticket, detail));
        await tester.pump();
        sw.stop();

        final mountedStepRows = find
            .byType(TicketSessionStepRow)
            .evaluate()
            .length;
        debugPrint(
          '[BENCH] TicketExecutionView initial mount (200 steps, 480x500): '
          'mountedStepRows=$mountedStepRows, stepRowBuilds=$stepRowBuilds, '
          'elapsed=${sw.elapsedMilliseconds}ms',
        );

        expect(
          mountedStepRows,
          lessThan(60),
          reason: 'TicketExecutionView must virtualize rows instead of building all 200',
        );

        // Stream 10 more steps with variable-height text/tool rows and confirm
        // auto-follow scrolls down to the latest appended step.
        stepRowBuilds = 0;
        final streamSw = Stopwatch()..start();
        var currentActivities = List<TicketActivity>.from(activities);
        for (var k = 1; k <= 10; k++) {
          final nextId = 200 + k;
          currentActivities = [
            ...currentActivities,
            _makeActivity(
              nextId,
              assignmentId: 'A-worker-1',
              kind: k.isEven ? 'text' : 'tool',
              text: k.isEven
                  ? 'Detailed narration line $nextId\nSecond line of variable height content\nThird line'
                  : 'Bash',
              target: 'live-cmd-$nextId',
            ),
          ];
          await tester.pumpWidget(
            buildHost(ticket, detail.copyWith(activity: currentActivities)),
          );
          await tester.pump();
          await tester.pump();
        }
        streamSw.stop();

        debugPrint(
          '[BENCH] TicketExecutionView 10 streamed appends: '
          'stepRowBuilds=$stepRowBuilds, elapsed=${streamSw.elapsedMilliseconds}ms',
        );

        expect(
          find.byKey(const Key('shell.execution.step.210')),
          findsOneWidget,
          reason: 'Auto-follow must reach the latest appended row (#210)',
        );

        // Settled state folds into TicketSessionSummaryRow and unfolds on tap.
        const settledTicket = TicketSummary(
          id: 'T-200',
          shortName: 't-200',
          title: '200-step execution',
          role: 'coder',
          phase: TicketPhase.ended,
        );
        await tester.pumpWidget(
          buildHost(
            settledTicket,
            detail.copyWith(ticket: settledTicket, activity: currentActivities),
          ),
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.execution.settledSummary')),
          findsOneWidget,
        );
        expect(find.byType(TicketSessionStepRow), findsNothing);

        await tester.tap(
          find.byKey(const Key('shell.execution.settledSummary')),
        );
        await tester.pump();
        expect(
          find.byType(TicketSessionStepRow).evaluate().length,
          greaterThan(0),
        );
        expect(
          find.byType(TicketSessionStepRow).evaluate().length,
          lessThan(60),
        );
      },
    );

    testWidgets(
      'TaskDiagnosticsTab virtualizes 200 trace rows and isolates single TicketRawJsonDisclosure toggles',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);

        addTearDown(() async {
          debugOnRebuildDirtyWidget = null;
          await detailBloc.close();
          await board.close();
          await conn.close();
        });

        const ticket = TicketSummary(
          id: 'T-diag',
          shortName: 't-diag',
          title: '200-trace diagnostics',
          role: 'coder',
          phase: TicketPhase.ended,
        );

        final trace = <TraceEntryView>[
          _makeTrace(
            1,
            kind: 'role.dispatched',
            data: {'role': 'coder', 'status': 'ok'},
          ),
          _makeTrace(
            2,
            kind: 'role.reported',
            assignmentId: 'A-solo',
            data: {'role': 'coder', 'direct': true, 'outcome': 'done'},
          ),
          for (var i = 3; i <= 200; i++)
            _makeTrace(
              i,
              kind: 'tool.called',
              assignmentId: 'A-1',
              data: {'role': 'coder', 'status': 'ok', 'step': i},
            ),
        ];

        final detail = TicketDetailState(
          openTicketId: 'T-diag',
          ticket: ticket,
          trace: trace,
        );

        var rawDisclosureBuilds = 0;
        var diagnosticsTabBuilds = 0;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          if (e.widget is TicketRawJsonDisclosure) rawDisclosureBuilds++;
          if (e.widget is TaskDiagnosticsTab) diagnosticsTabBuilds++;
        };

        final sw = Stopwatch()..start();
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: conn),
                  BlocProvider.value(value: board),
                  BlocProvider.value(value: detailBloc),
                ],
                child: Scaffold(
                  body: SizedBox(
                    width: 480,
                    height: 500,
                    child: TaskDiagnosticsTab(ticket: ticket, detail: detail),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        sw.stop();

        final mountedDisclosures = find
            .byType(TicketRawJsonDisclosure)
            .evaluate()
            .length;
        debugPrint(
          '[BENCH] TaskDiagnosticsTab initial mount (200 traces, 480x500): '
          'mountedDisclosures=$mountedDisclosures, '
          'rawDisclosureBuilds=$rawDisclosureBuilds, '
          'elapsed=${sw.elapsedMilliseconds}ms',
        );

        expect(
          mountedDisclosures,
          lessThan(50),
          reason: 'TaskDiagnosticsTab must virtualize trace rows instead of building all 200',
        );

        // Scroll slightly if needed so trace #1 raw toggle is visible, then toggle it.
        final toggleFinder = find.byKey(
          const Key('shell.execution.traceRaw.1'),
        );
        await tester.scrollUntilVisible(
          toggleFinder,
          120,
          scrollable: find.descendant(
            of: find.byKey(const Key('shell.execution.diagnosticsTab')),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pump();

        rawDisclosureBuilds = 0;
        diagnosticsTabBuilds = 0;
        final toggleSw = Stopwatch()..start();
        await tester.tap(toggleFinder);
        await tester.pump();
        toggleSw.stop();

        debugPrint(
          '[BENCH] TaskDiagnosticsTab toggle single TicketRawJsonDisclosure: '
          'TaskDiagnosticsTab rebuilds=$diagnosticsTabBuilds, '
          'TicketRawJsonDisclosure rebuilds=$rawDisclosureBuilds, '
          'elapsed=${toggleSw.elapsedMilliseconds}ms',
        );

        expect(
          diagnosticsTabBuilds,
          0,
          reason: 'Toggling one raw JSON disclosure must not rebuild TaskDiagnosticsTab',
        );
        expect(
          rawDisclosureBuilds,
          1,
          reason: 'Toggling one raw JSON disclosure must rebuild only that single trace row',
        );
      },
    );

    test('ActiveContextDockTab does not use unscoped context.watch<TicketDetailBloc>()', () {
      final src = File(
        'lib/features/shell/ui/dock/active_context_dock_tab.dart',
      ).readAsStringSync();
      expect(
        src.contains('context.watch<TicketDetailBloc>()'),
        isFalse,
        reason: 'ActiveContextDockTab must use context.select over the 5 context fields',
      );
    });
  });
}
