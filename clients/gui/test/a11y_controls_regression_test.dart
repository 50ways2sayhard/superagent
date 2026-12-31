import 'dart:ui' show PointerDeviceKind, Tristate;

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hook_editor_dialog.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/decisions_stage.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/router_conversation_view.dart';
import 'package:superagent_gui/features/plans/ui/plan_steps_graph.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/ticket_execution_view.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

Widget _wrapApp(Widget child) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  group('PlanStepsGraphView zoom controls accessibility', () {
    testWidgets(
      'zoomOut and zoomIn render via AppIconButton.compact with descriptive labels and enabled state',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          const steps = [
            PlanStepView(
              id: 1,
              stepKey: 'S1',
              order: 0,
              title: 'Step 1',
              description: 'First',
              role: 'coder',
            ),
            PlanStepView(
              id: 2,
              stepKey: 'S2',
              order: 1,
              title: 'Step 2',
              description: 'Second',
              role: 'coder',
              dependsOn: ['S1'],
            ),
          ];

          await tester.pumpWidget(
            _wrapApp(
              const SizedBox(
                width: 800,
                height: 480,
                child: PlanStepsGraphView(
                  steps: steps,
                  fillAvailableSpace: true,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final zoomOutFinder = find.byKey(
            const Key('plans.detail.stepsGraph.zoomOut'),
          );
          final zoomInFinder = find.byKey(
            const Key('plans.detail.stepsGraph.zoomIn'),
          );

          expect(tester.widget(zoomOutFinder), isA<AppIconButton>());
          expect(tester.widget(zoomInFinder), isA<AppIconButton>());

          final zoomOutSem = tester.getSemantics(zoomOutFinder);
          expect(zoomOutSem.label, '缩小');
          expect(zoomOutSem.tooltip, isEmpty);
          expect(zoomOutSem.flagsCollection.isButton, isTrue);
          expect(zoomOutSem.flagsCollection.isEnabled, Tristate.isTrue);

          final zoomInSem = tester.getSemantics(zoomInFinder);
          expect(zoomInSem.label, '放大');
          expect(zoomInSem.tooltip, isEmpty);
          expect(zoomInSem.flagsCollection.isButton, isTrue);
          expect(zoomInSem.flagsCollection.isEnabled, Tristate.isTrue);

          // Minimum 24x24px target bounds preserved.
          final zoomOutSize = tester.getSize(zoomOutFinder);
          final zoomInSize = tester.getSize(zoomInFinder);
          expect(zoomOutSize.width, greaterThanOrEqualTo(24));
          expect(zoomOutSize.height, greaterThanOrEqualTo(24));
          expect(zoomInSize.width, greaterThanOrEqualTo(24));
          expect(zoomInSize.height, greaterThanOrEqualTo(24));

          // Zooming out to the lower clamp exposes disabled semantics.
          for (var i = 0; i < 8; i++) {
            await tester.tap(zoomOutFinder);
            await tester.pump();
          }
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(zoomOutFinder).flagsCollection.isEnabled,
            Tristate.isFalse,
          );
          expect(
            tester.getSemantics(zoomInFinder).flagsCollection.isEnabled,
            Tristate.isTrue,
          );
        } finally {
          handle.dispose();
        }
      },
    );
  });

  group('_ReadinessStepRow keyboard focus visibility', () {
    testWidgets(
      'Tab focuses interactive readiness row with 2px borderFocus ring, preserves hover, and activates on Enter and Space',
      (tester) async {
        final layout = ShellLayoutCubit();
        final scrollCtrl = ScrollController();
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scrollCtrl.dispose();
          layout.close();
        });

        const conn = HubConnectionState(
          phase: HubConnectionPhase.connected,
          user: HubUser(login: 'admin', admin: true),
        );
        const gov = GovernanceState(hasLoaded: true);

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(
              brightness: Brightness.light,
              extensions: const [AppVisualTokens.light],
            ),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: BlocProvider<ShellLayoutCubit>.value(
                value: layout,
                child: Scaffold(
                  body: RouterConversationView(
                    conn: conn,
                    gov: gov,
                    board: const TicketBoardState(),
                    session: const MainSessionState(),
                    scrollControllerFor: (_) => scrollCtrl,
                    onUserScroll: (_) => false,
                    highlightedMessageKey: null,
                    wrapTarget: (_, child) => child,
                    onJumpToMessage: (_) {},
                    onSelectReplyTarget: (_) {},
                    readPaginationAnchor: (_) => null,
                    writePaginationAnchor: (_, _) {},
                    isSlotReadyForLoadMore: (_) => true,
                    isSlotVisuallySettled: (_) => true,
                    onLoadMoreOlder: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final rowFinder = find.byKey(
          const Key('shell.readiness.step.projects'),
        );
        expect(rowFinder, findsOneWidget);

        final controlFinder = find.descendant(
          of: rowFinder,
          matching: find.byType(FocusableInteractiveControl),
        );
        expect(controlFinder, findsOneWidget);

        final control = tester.widget<FocusableInteractiveControl>(
          controlFinder,
        );
        expect(control.showFocusRing, isTrue);

        // Tab to focus the interactive readiness row (enters traditional highlight mode).
        final rowFocusNode = Focus.of(
          tester.element(
            find
                .descendant(
                  of: controlFinder,
                  matching: find.byType(GestureDetector),
                )
                .first,
          ),
        );
        var focusedRow = false;
        for (var i = 0; i < 12; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          if (FocusManager.instance.primaryFocus == rowFocusNode) {
            focusedRow = true;
            break;
          }
        }
        expect(focusedRow, isTrue);
        await tester.pump();

        // Verify a 2px tokens.borderFocus foreground focus ring is painted.
        final foregroundBoxes = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: controlFinder,
                matching: find.byType(DecoratedBox),
              ),
            )
            .where((w) => w.position == DecorationPosition.foreground)
            .toList();
        expect(foregroundBoxes, hasLength(1));
        final ringDec = foregroundBoxes.single.decoration as BoxDecoration;
        final ringBorder = ringDec.border! as Border;
        expect(ringBorder.top.color, AppVisualTokens.light.borderFocus);
        expect(ringBorder.top.width, 2.0);
        expect(ringBorder.top.strokeAlign, BorderSide.strokeAlignInside);

        // Hover preserves hover fill styling.
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await gesture.addPointer(location: Offset.zero);
        addTearDown(gesture.removePointer);
        await gesture.moveTo(tester.getCenter(controlFinder));
        await tester.pumpAndSettle();
        final hoveredBox = tester.widget<AnimatedContainer>(
          find
              .descendant(
                of: controlFinder,
                matching: find.byType(AnimatedContainer),
              )
              .first,
        );
        expect(
          (hoveredBox.decoration as BoxDecoration?)?.color,
          AppVisualTokens.light.hover,
        );
        await gesture.moveTo(Offset.zero);
        await tester.pumpAndSettle();

        // Enter activates the row and opens NavSection.projects.
        expect(layout.state.section, NavSection.workbench);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(layout.state.section, NavSection.projects);

        // Reset section and verify Space also activates the row.
        layout.selectSection(NavSection.workbench);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(layout.state.section, NavSection.projects);
      },
    );
  });

  group('Disclosure toggles expose button role and expanded state', () {
    testWidgets(
      'shell.execution.stepToggle exposes isButton and updates isExpanded on pointer and keyboard activation',
      (tester) async {
        final handle = tester.ensureSemantics();
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        addTearDown(() {
          detailBloc.close();
          board.close();
          conn.close();
        });
        try {
          const ticket = TicketSummary(
            id: 'tk-1',
            shortName: 'TK-1',
            title: 'Run checks',
            phase: TicketPhase.working,
          );
          const activity = TicketActivity(
            id: 42,
            assignmentId: 'A-1',
            kind: 'tool',
            text: 'bash',
            meta: ActivityMeta(
              callId: 'c-1',
              tool: 'bash',
              target: 'npm test',
              inputSummary: 'npm test -- --verbose',
              status: 'ok',
              durationMs: 120,
              actor: 'worker',
            ),
            at: 1000,
          );
          const detailState = TicketDetailState(
            openTicketId: 'tk-1',
            ticket: ticket,
            activity: [activity],
          );

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(
                brightness: Brightness.light,
                extensions: const [AppVisualTokens.light],
              ),
              home: AppTheme(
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
                      height: 600,
                      child: TicketExecutionView(
                        ticket: ticket,
                        detail: detailState,
                        gov: GovernanceState(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          final toggleFinder = find.byKey(
            const Key('shell.execution.stepToggle.42'),
          );
          expect(toggleFinder, findsOneWidget);

          final initialSem = tester.getSemantics(toggleFinder);
          expect(initialSem.flagsCollection.isButton, isTrue);
          expect(initialSem.flagsCollection.isExpanded, Tristate.isFalse);

          // Pointer tap expands.
          await tester.tap(toggleFinder);
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(toggleFinder).flagsCollection.isExpanded,
            Tristate.isTrue,
          );

          // Focus via keyboard and press Space to collapse.
          final gestureElement = tester.element(
            find
                .descendant(
                  of: toggleFinder,
                  matching: find.byType(GestureDetector),
                )
                .first,
          );
          Focus.of(gestureElement).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(toggleFinder).flagsCollection.isExpanded,
            Tristate.isFalse,
          );

          // Press Enter to expand again.
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(toggleFinder).flagsCollection.isExpanded,
            Tristate.isTrue,
          );
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'hooks.editor.advancedToggle exposes isButton and updates isExpanded on pointer and keyboard activation',
      (tester) async {
        final handle = tester.ensureSemantics();
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          gov.close();
          conn.close();
        });
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(
                brightness: Brightness.light,
                extensions: const [AppVisualTokens.light],
              ),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: conn),
                    BlocProvider.value(value: gov),
                  ],
                  child: Scaffold(
                    body: Builder(
                      builder: (ctx) => Center(
                        child: SaButton.custom(
                          key: const Key('test.openHookEditor'),
                          onPressed: () =>
                              showHookEditorDialog(ctx, projects: const []),
                          child: const Text('Open'),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('test.openHookEditor')));
          await tester.pumpAndSettle();

          final toggleFinder = find.byKey(
            const Key('hooks.editor.advancedToggle'),
          );
          await tester.ensureVisible(toggleFinder);
          await tester.pumpAndSettle();

          final initialSem = tester.getSemantics(toggleFinder);
          expect(initialSem.flagsCollection.isButton, isTrue);
          expect(initialSem.flagsCollection.isExpanded, Tristate.isFalse);

          // Pointer tap expands.
          await tester.tap(toggleFinder);
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(toggleFinder).flagsCollection.isExpanded,
            Tristate.isTrue,
          );

          // Keyboard Enter collapses.
          final gestureElement = tester.element(
            find
                .descendant(
                  of: toggleFinder,
                  matching: find.byType(GestureDetector),
                )
                .first,
          );
          Focus.of(gestureElement).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(toggleFinder).flagsCollection.isExpanded,
            Tristate.isFalse,
          );
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'DecisionsStage memory card detail toggle exposes isButton and updates isExpanded on pointer and keyboard activation',
      (tester) async {
        final handle = tester.ensureSemantics();
        final fake = FakeTransport()
          ..currentMemories = const [
            MemoryEntryView(
              id: 1,
              horizon: 'long',
              scopeKind: 'global',
              scopeId: '',
              trust: 'confirmed',
              key: 'a11y.disclosure',
              abstractText: 'Use shared disclosure controls',
              content: 'Detailed guidance for FocusableInteractiveControl.',
              status: 'active',
              sourceKind: 'manual',
              createdBy: 'alice',
              createdAt: 1700000000000,
              updatedAt: 1700000000000,
            ),
          ];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(connection: conn);
        final scrollCtrl = ScrollController();
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scrollCtrl.dispose();
          insights.close();
          gov.close();
          conn.close();
        });
        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(
                brightness: Brightness.light,
                extensions: const [AppVisualTokens.light],
              ),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: conn),
                    BlocProvider.value(value: gov),
                    BlocProvider.value(value: insights),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, connState) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, govState) =>
                                BlocBuilder<InsightsBloc, InsightsState>(
                                  builder: (_, insightsState) => DecisionsStage(
                                    conn: connState,
                                    gov: govState,
                                    insights: insightsState,
                                    scrollController: scrollCtrl,
                                  ),
                                ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          );

          conn.add(
            const ConnectionRequested(
              hubUrl: 'http://127.0.0.1:7788',
              token: 'admin-token',
            ),
          );
          await tester.pumpAndSettle();

          final toggleFinder = find.byKey(
            const Key('shell.memories.contentToggle.1'),
          );
          expect(toggleFinder, findsOneWidget);

          final initialSem = tester.getSemantics(toggleFinder);
          expect(initialSem.flagsCollection.isButton, isTrue);
          expect(initialSem.flagsCollection.isExpanded, Tristate.isFalse);

          // Pointer tap expands.
          await tester.tap(toggleFinder);
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(toggleFinder).flagsCollection.isExpanded,
            Tristate.isTrue,
          );

          // Keyboard Space collapses.
          final gestureElement = tester.element(
            find
                .descendant(
                  of: toggleFinder,
                  matching: find.byType(GestureDetector),
                )
                .first,
          );
          Focus.of(gestureElement).requestFocus();
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pumpAndSettle();
          expect(
            tester.getSemantics(toggleFinder).flagsCollection.isExpanded,
            Tristate.isFalse,
          );
        } finally {
          handle.dispose();
        }
      },
    );
  });
}
