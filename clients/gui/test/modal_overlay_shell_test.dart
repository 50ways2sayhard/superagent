import 'package:flutter/services.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
import 'package:superagent_gui/core/widgets/modal_overlay_shell.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/lobe_shell_view.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';

import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

Future<
  ({
    ConnectionBloc bloc,
    ShellLayoutCubit layoutCubit,
    RightDockCubit dockCubit,
    FakeTransport fake,
  })
>
_pumpConnectedShell(
  WidgetTester tester, {
  required Size size,
  FakeTransport? fake,
}) async {
  SharedPreferences.setMockInitialValues(const {});
  final prefs = await SharedPreferences.getInstance();
  final storage = ConnectionStorage(prefs);
  final transport = fake ?? FakeTransport();
  final bloc = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => transport,
    storage: storage,
  );
  final layoutCubit = ShellLayoutCubit(storage: storage)
    ..setThemeOverride(false);
  final terminalRegistry = TerminalSessionRegistry(
    connection: bloc,
    adapterFactory: FakeTerminalEmulatorAdapter.new,
  );
  final dockCubit = RightDockCubit(
    connection: bloc,
    onTabClosed: (tab) => terminalRegistry.disposeTabById(tab.id),
    onReset: (tabs) => terminalRegistry.disposeAllByIds(tabs.map((t) => t.id)),
  );

  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    bloc.close();
    layoutCubit.close();
    dockCubit.close();
    terminalRegistry.dispose();
  });

  await tester.pumpWidget(
    SuperAgentGuiApp(
      connectionBloc: bloc,
      layoutCubit: layoutCubit,
      rightDockCubit: dockCubit,
      terminalSessionRegistry: terminalRegistry,
    ),
  );
  await tester.pumpAndSettle();
  bloc.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:7788',
      token: 'tok-alice',
    ),
  );
  await tester.pumpAndSettle();
  return (
    bloc: bloc,
    layoutCubit: layoutCubit,
    dockCubit: dockCubit,
    fake: transport,
  );
}

bool _isDescendantOfFinder(
  WidgetTester tester,
  BuildContext? ctx,
  Finder root,
) {
  if (ctx == null) return false;
  final rootElements = root.evaluate().toSet();
  if (rootElements.isEmpty) return false;
  var current = ctx as Element?;
  while (current != null) {
    if (rootElements.contains(current)) return true;
    Element? parent;
    current.visitAncestorElements((ancestor) {
      parent = ancestor;
      return false;
    });
    current = parent;
  }
  return false;
}

DecoratedBox? _findForegroundFocusRing(WidgetTester tester, Finder scope) {
  final boxes = tester.widgetList<DecoratedBox>(
    find.descendant(of: scope, matching: find.byType(DecoratedBox)),
  );
  for (final box in boxes) {
    if (box.position == DecorationPosition.foreground) {
      return box;
    }
  }
  return null;
}

PlanDetailView _samplePlan() => const PlanDetailView(
  id: 42,
  slug: 'focus-plan',
  title: 'Focus Trap Plan',
  status: PlanStatus.executing,
  summary: 'Verify focus containment and restoration.',
  createdAt: 1700000000000,
  updatedAt: 1700000001000,
  steps: [
    PlanStepView(
      id: 1,
      stepKey: 'S1',
      title: 'Step One',
      description: 'First step details',
      order: 1,
      role: 'backend',
    ),
    PlanStepView(
      id: 2,
      stepKey: 'S2',
      title: 'Step Two',
      description: 'Second step details',
      order: 2,
      dependsOn: ['S1'],
      role: 'frontend',
    ),
  ],
  tasks: [
    TicketSummary(
      id: 'T-101',
      shortName: 't-101',
      title: 'Plan Task 101',
      phase: TicketPhase.personReview,
      role: 'backend',
    ),
  ],
);

void main() {
  group('ModalOverlayShell unit behavior', () {
    testWidgets(
      'blocks background semantics/pointer/focus, excludes scrim from Tab, traps Tab inside overlay, and restores focus on Escape',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          var active = false;
          var backgroundTaps = 0;
          var insideATaps = 0;
          var insideBTaps = 0;
          final openerFocus = FocusNode(debugLabel: 'opener');
          addTearDown(openerFocus.dispose);

          late StateSetter setState;
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(extensions: const [AppVisualTokens.light]),
              home: FTheme(
                data: systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: SizedBox.expand(
                    child: StatefulBuilder(
                      builder: (context, ss) {
                        setState = ss;
                        return ModalOverlayShell(
                          active: active,
                          debugLabel: 'unit.overlay',
                          scrimKey: const Key('unit.scrim'),
                          onDismiss: () => ss(() => active = false),
                          overlay: Align(
                            alignment: Alignment.centerRight,
                            child: SizedBox(
                              width: 240,
                              child: Column(
                                key: const Key('unit.overlayContent'),
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  FocusableInteractiveControl(
                                    key: const Key('unit.insideA'),
                                    onTap: () => insideATaps++,
                                    child: const Text('Inside A'),
                                  ),
                                  FocusableInteractiveControl(
                                    key: const Key('unit.insideB'),
                                    onTap: () => insideBTaps++,
                                    child: const Text('Inside B'),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          child: Column(
                            key: const Key('unit.background'),
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              FocusableInteractiveControl(
                                key: const Key('unit.opener'),
                                focusNode: openerFocus,
                                onTap: () {
                                  backgroundTaps++;
                                  ss(() => active = true);
                                },
                                child: const Text('Open Overlay'),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          );

          openerFocus.requestFocus();
          await tester.pump();
          expect(openerFocus.hasFocus, isTrue);

          // Open via keyboard Enter.
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(active, isTrue);
          expect(backgroundTaps, 1);
          expect(openerFocus.hasFocus, isFalse);

          // Background is excluded from semantics, pointer, and focus.
          final bgFinder = find.byKey(const Key('unit.background'));
          final excludeSemantics = tester.widget<ExcludeSemantics>(
            find
                .ancestor(of: bgFinder, matching: find.byType(ExcludeSemantics))
                .first,
          );
          expect(excludeSemantics.excluding, isTrue);

          // Scrim is wrapped in ExcludeSemantics and ExcludeFocus.
          final scrimFinder = find.byKey(const Key('unit.scrim'));
          expect(
            find.ancestor(of: scrimFinder, matching: find.byType(ExcludeFocus)),
            findsWidgets,
          );
          expect(
            find.ancestor(
              of: scrimFinder,
              matching: find.byType(ExcludeSemantics),
            ),
            findsWidgets,
          );

          // Tabbing repeatedly cycles strictly inside overlay and never reaches scrim or background.
          final overlayFinder = find.byKey(const Key('unit.overlayContent'));
          for (var i = 0; i < 6; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pump();
            final primary = FocusManager.instance.primaryFocus;
            expect(primary, isNotNull);
            expect(
              _isDescendantOfFinder(tester, primary!.context, overlayFinder),
              isTrue,
              reason: 'Tab #$i escaped overlay to $primary',
            );
            expect(
              _isDescendantOfFinder(tester, primary.context, scrimFinder),
              isFalse,
            );
            expect(
              _isDescendantOfFinder(tester, primary.context, bgFinder),
              isFalse,
            );
          }

          // Shift+Tab also stays trapped inside overlay.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
          await tester.pump();
          expect(
            _isDescendantOfFinder(
              tester,
              FocusManager.instance.primaryFocus?.context,
              overlayFinder,
            ),
            isTrue,
          );

          // Escape closes and restores focus to opener.
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(active, isFalse);
          expect(openerFocus.hasFocus, isTrue);

          // Reopen and close via pointer tap on scrim; still restores focus.
          setState(() => active = true);
          await tester.pumpAndSettle();
          await tester.tapAt(const Offset(10, 10));
          await tester.pumpAndSettle();
          expect(active, isFalse);
          expect(openerFocus.hasFocus, isTrue);
          expect(insideATaps, 0);
          expect(insideBTaps, 0);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets('respects restoreFocusOnClose: false when navigating away', (
      tester,
    ) async {
      var active = false;
      var restoreFocus = true;
      final openerFocus = FocusNode(debugLabel: 'opener');
      final destinationFocus = FocusNode(debugLabel: 'destination');
      addTearDown(() {
        openerFocus.dispose();
        destinationFocus.dispose();
      });

      late StateSetter setState;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [AppVisualTokens.light]),
          home: FTheme(
            data: systemCjkLightDesktopTheme,
            child: Scaffold(
              body: StatefulBuilder(
                builder: (context, ss) {
                  setState = ss;
                  return ModalOverlayShell(
                    active: active,
                    debugLabel: 'unit.noRestore',
                    restoreFocusOnClose: restoreFocus,
                    onDismiss: () => ss(() => active = false),
                    overlay: Center(
                      child: FocusableInteractiveControl(
                        key: const Key('unit.navigate'),
                        onTap: () {
                          ss(() {
                            restoreFocus = false;
                            active = false;
                          });
                          WidgetsBinding.instance.addPostFrameCallback((_) {
                            destinationFocus.requestFocus();
                          });
                        },
                        child: const Text('Navigate'),
                      ),
                    ),
                    child: Column(
                      children: [
                        FocusableInteractiveControl(
                          focusNode: openerFocus,
                          onTap: () => ss(() {
                            restoreFocus = true;
                            active = true;
                          }),
                          child: const Text('Opener'),
                        ),
                        FocusableInteractiveControl(
                          focusNode: destinationFocus,
                          onTap: () {},
                          child: const Text('Destination'),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );

      openerFocus.requestFocus();
      await tester.pump();
      setState(() => active = true);
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('unit.navigate')));
      await tester.pumpAndSettle();
      expect(active, isFalse);
      expect(openerFocus.hasFocus, isFalse);
      expect(destinationFocus.hasFocus, isTrue);
    });
  });

  group('Shell overlays, ordered traversal, and focus rings', () {
    testWidgets(
      'Desktop expanded Tab traversal visits sidebar -> leftResizeHandle -> centerStage -> rightResizeHandle -> rightDock',
      (tester) async {
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(1440, 900),
        );
        ctx.layoutCubit.openInspector();
        await tester.pumpAndSettle();

        final sidebarFinder = find.byKey(const Key('shell.leftSidebar'));
        final leftHandleFinder = find.byKey(
          const Key('shell.leftResizeHandle'),
        );
        final centerFinder = find.byKey(const Key('shell.centerStage'));
        final rightHandleFinder = find.byKey(
          const Key('shell.rightResizeHandle'),
        );
        final rightDockFinder = find.byKey(const Key('shell.rightDock.tabBar'));

        expect(sidebarFinder, findsOneWidget);
        expect(leftHandleFinder, findsOneWidget);
        expect(centerFinder, findsOneWidget);
        expect(rightHandleFinder, findsOneWidget);
        expect(rightDockFinder, findsOneWidget);

        // Start focus on the left sidebar fold button.
        final foldBtn = find.byKey(const Key('shell.toggleLeftSidebarButton'));
        final foldFocus = tester.widget<Focus>(
          find
              .descendant(
                of: foldBtn,
                matching: find.byWidgetPredicate(
                  (w) => w is Focus && w.focusNode != null,
                ),
              )
              .first,
        );
        foldFocus.focusNode!.requestFocus();
        await tester.pump();

        // Walk Tab and record the sequence of distinct regions visited (until wrap).
        final visitedRegions = <String>[];
        String? classify(FocusNode? node) {
          if (node == null) return null;
          if (node.debugLabel == 'shell.leftResizeHandle') {
            return 'leftResizeHandle';
          }
          if (node.debugLabel == 'shell.rightResizeHandle') {
            return 'rightResizeHandle';
          }
          final c = node.context;
          if (_isDescendantOfFinder(tester, c, sidebarFinder)) {
            return 'sidebar';
          }
          if (_isDescendantOfFinder(tester, c, centerFinder)) {
            return 'centerStage';
          }
          if (_isDescendantOfFinder(tester, c, rightDockFinder) ||
              _isDescendantOfFinder(
                tester,
                c,
                find.byKey(const Key('shell.rightDock.tab.context')),
              )) {
            return 'rightDock';
          }
          return null;
        }

        final initialRegion = classify(FocusManager.instance.primaryFocus);
        if (initialRegion != null) visitedRegions.add(initialRegion);

        for (var i = 0; i < 60; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final region = classify(FocusManager.instance.primaryFocus);
          if (region != null &&
              (visitedRegions.isEmpty || visitedRegions.last != region)) {
            visitedRegions.add(region);
          }
          if (visitedRegions.length >= 5 &&
              visitedRegions.last == 'rightDock') {
            break;
          }
        }

        expect(
          visitedRegions.take(5).toList(),
          equals([
            'sidebar',
            'leftResizeHandle',
            'centerStage',
            'rightResizeHandle',
            'rightDock',
          ]),
        );
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Quick search traps Tab without hitting scrim and restores focus on Escape',
      (tester) async {
        await _pumpConnectedShell(tester, size: const Size(1440, 900));

        final foldBtn = find.byKey(const Key('shell.toggleLeftSidebarButton'));
        final foldFocus = tester.widget<Focus>(
          find
              .descendant(
                of: foldBtn,
                matching: find.byWidgetPredicate(
                  (w) => w is Focus && w.focusNode != null,
                ),
              )
              .first,
        );
        foldFocus.focusNode!.requestFocus();
        await tester.pump();
        expect(foldFocus.focusNode!.hasFocus, isTrue);

        // Open Quick Search via Ctrl+K.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();

        final scrimFinder = find.byKey(const Key('shell.quickSearch.scrim'));
        final sidebarFinder = find.byKey(const Key('shell.leftSidebar'));
        expect(scrimFinder, findsOneWidget);

        // Tabbing stays inside quick search and never reaches scrim or sidebar.
        for (var i = 0; i < 8; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final primary = FocusManager.instance.primaryFocus;
          expect(
            _isDescendantOfFinder(tester, primary?.context, scrimFinder),
            isFalse,
          );
          expect(
            _isDescendantOfFinder(tester, primary?.context, sidebarFinder),
            isFalse,
          );
        }

        // Escape dismisses quick search and restores focus to fold button.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(scrimFinder, findsNothing);
        expect(foldFocus.focusNode!.hasFocus, isTrue);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Quick search exposes a screen-reader reachable close control',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await _pumpConnectedShell(tester, size: const Size(1440, 900));

          // Open Quick Search via Ctrl+K.
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.quickSearch.overlay')),
            findsOneWidget,
          );

          // The scrim stays a pointer-only dismiss layer (ModalOverlayShell
          // wraps it in ExcludeSemantics), so the overlay itself must expose a
          // labelled close control for assistive technology.
          final closeFinder = find.byKey(const Key('shell.quickSearch.close'));
          expect(closeFinder, findsOneWidget);

          final closeSem = tester.getSemantics(closeFinder).getSemanticsData();
          expect(closeSem.label, '关闭快速搜索');
          expect(closeSem.flagsCollection.isButton, isTrue);
          expect(closeSem.hasAction(SemanticsAction.tap), isTrue);

          // The control is reachable by Tab from the search input.
          final inputFinder = find.byKey(const Key('shell.quickSearch.input'));
          expect(inputFinder, findsOneWidget);
          var reachedClose = false;
          for (var i = 0; i < 8 && !reachedClose; i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pump();
            final primary = FocusManager.instance.primaryFocus;
            reachedClose = _isDescendantOfFinder(
              tester,
              primary?.context,
              closeFinder,
            );
          }
          expect(
            reachedClose,
            isTrue,
            reason: 'Close control never became keyboard reachable',
          );

          // Activating it dismisses the overlay.
          await tester.tap(closeFinder);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.quickSearch.overlay')),
            findsNothing,
          );
          await tester.pump(const Duration(seconds: 1));
          await tester.pumpAndSettle();
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'Medium overlay RightDockPane traps Tab, excludes scrim, and restores focus on Escape',
      (tester) async {
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(900, 800),
        );

        final foldBtn = find.byKey(const Key('shell.toggleLeftSidebarButton'));
        final foldFocus = tester.widget<Focus>(
          find
              .descendant(
                of: foldBtn,
                matching: find.byWidgetPredicate(
                  (w) => w is Focus && w.focusNode != null,
                ),
              )
              .first,
        );
        foldFocus.focusNode!.requestFocus();
        await tester.pump();

        ctx.layoutCubit.toggleRightInspector(sizeClass: WindowSizeClass.medium);
        await tester.pumpAndSettle();

        final scrimFinder = find.byKey(const Key('shell.mediumInspectorScrim'));
        final centerFinder = find.byKey(const Key('shell.centerStage'));
        expect(scrimFinder, findsOneWidget);

        for (var i = 0; i < 8; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final primary = FocusManager.instance.primaryFocus;
          expect(
            _isDescendantOfFinder(tester, primary?.context, scrimFinder),
            isFalse,
          );
          expect(
            _isDescendantOfFinder(tester, primary?.context, centerFinder),
            isFalse,
          );
        }

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(scrimFinder, findsNothing);
        expect(foldFocus.focusNode!.hasFocus, isTrue);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Compact mobile drawer and compact inspector trap Tab and restore focus on Escape',
      (tester) async {
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(390, 844),
        );

        // 1. Mobile drawer.
        final menuBtn = find.byKey(const Key('shell.openMobileDrawerButton'));
        await tester.tap(menuBtn);
        await tester.pumpAndSettle();

        final drawerFinder = find.byKey(const Key('shell.mobileDrawer'));
        final drawerScrim = find.byKey(const Key('shell.mobileDrawerScrim'));
        final centerFinder = find.byKey(const Key('shell.centerStage'));
        expect(drawerFinder, findsOneWidget);
        expect(drawerScrim, findsOneWidget);

        for (var i = 0; i < 8; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final primary = FocusManager.instance.primaryFocus;
          expect(
            _isDescendantOfFinder(tester, primary?.context, drawerFinder),
            isTrue,
          );
          expect(
            _isDescendantOfFinder(tester, primary?.context, drawerScrim),
            isFalse,
          );
          expect(
            _isDescendantOfFinder(tester, primary?.context, centerFinder),
            isFalse,
          );
        }

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(drawerFinder, findsNothing);

        final menuFocus = tester.widget<Focus>(
          find
              .descendant(
                of: menuBtn,
                matching: find.byWidgetPredicate(
                  (w) => w is Focus && w.focusNode != null,
                ),
              )
              .first,
        );
        expect(menuFocus.focusNode!.hasFocus, isTrue);

        // 2. Compact inspector (opened while menuBtn has focus).
        ctx.layoutCubit.toggleRightInspector(
          sizeClass: WindowSizeClass.compact,
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.rightDock.tabBar')), findsOneWidget);

        for (var i = 0; i < 6; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final primary = FocusManager.instance.primaryFocus;
          expect(
            _isDescendantOfFinder(tester, primary?.context, centerFinder),
            isFalse,
          );
        }

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.rightDock.tabBar')), findsNothing);
        expect(menuFocus.focusNode!.hasFocus, isTrue);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      '_DockTabChip and desktop plans.detail.backButton show 2px AppVisualTokens.borderFocus ring and activate via Enter/Space',
      (tester) async {
        final fake = FakeTransport()..currentPlans = [_samplePlan()];
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(1440, 900),
          fake: fake,
        );

        // Open a plan in Work > Plans and open RightDock with an extra Files tab.
        ctx.layoutCubit.openWork(mode: 'plans');
        ctx.layoutCubit.openInspector();
        ctx.dockCubit.openFilesTab();
        final shellCtx = tester.element(find.byType(LobeShellView));
        shellCtx.read<PlansBloc>().add(const PlanSelected(42));
        await tester.pumpAndSettle();

        // Verify _DockTabChip focus ring & keyboard activation.
        final contextTabFinder = find.byKey(
          const Key('shell.rightDock.tab.context'),
        );
        expect(contextTabFinder, findsOneWidget);
        expect(ctx.dockCubit.state.activeTab.pinned, isFalse);

        // Enter keyboard focus highlight mode via Tab, then focus contextTab.
        FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.alwaysTraditional;
        addTearDown(() {
          FocusManager.instance.highlightStrategy =
              FocusHighlightStrategy.automatic;
        });
        Focus.of(
          tester.element(
            find
                .descendant(
                  of: contextTabFinder,
                  matching: find.byType(GestureDetector),
                )
                .first,
          ),
        ).requestFocus();
        await tester.pump();

        final dockRing = _findForegroundFocusRing(tester, contextTabFinder);
        expect(dockRing, isNotNull);
        final dockBorder =
            (dockRing!.decoration as BoxDecoration).border! as Border;
        expect(dockBorder.top.width, 2.0);
        expect(dockBorder.top.color, AppVisualTokens.light.borderFocus);

        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pumpAndSettle();
        expect(ctx.dockCubit.state.activeTab.pinned, isTrue);

        // Verify desktop plans.detail.backButton focus ring & Enter activation.
        final backBtnFinder = find.byKey(const Key('plans.detail.backButton'));
        expect(backBtnFinder, findsOneWidget);
        Focus.of(
          tester.element(
            find
                .descendant(
                  of: backBtnFinder,
                  matching: find.byType(GestureDetector),
                )
                .first,
          ),
        ).requestFocus();
        await tester.pump();
        await tester.pump();

        final backRing = _findForegroundFocusRing(tester, backBtnFinder);
        expect(backRing, isNotNull);
        final backBorder =
            (backRing!.decoration as BoxDecoration).border! as Border;
        expect(backBorder.top.width, 2.0);
        expect(backBorder.top.color, AppVisualTokens.light.borderFocus);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.detail.backButton')), findsNothing);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
      },
    );
  });

  group('PlanDetailPane overlays', () {
    testWidgets(
      'Narrow-width PlanExecutionDrawer sheet blocks background, traps Tab, and restores focus on Escape and close button',
      (tester) async {
        final fake = FakeTransport()..currentPlans = [_samplePlan()];
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(820, 800),
          fake: fake,
        );
        ctx.layoutCubit.openWork(mode: 'plans');
        final shellCtx = tester.element(find.byType(LobeShellView));
        shellCtx.read<PlansBloc>().add(const PlanSelected(42));
        await tester.pumpAndSettle();

        final toggleFinder = find.byKey(const Key('plans.detail.drawerToggle'));
        expect(toggleFinder, findsOneWidget);

        // Focus drawer toggle and activate with Enter.
        final toggleFocusNode = Focus.of(
          tester.element(
            find
                .descendant(of: toggleFinder, matching: find.byType(Icon))
                .first,
          ),
        );
        toggleFocusNode.requestFocus();
        await tester.pump();
        expect(toggleFocusNode.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        final scrimFinder = find.byKey(
          const Key('plans.detail.executionDrawer.scrim'),
        );
        final sheetFinder = find.byKey(
          const Key('plans.detail.executionDrawer'),
        );
        expect(scrimFinder, findsOneWidget);
        expect(sheetFinder, findsOneWidget);

        // Tab cycles strictly inside the sheet and never lands on scrim or background.
        for (var i = 0; i < 8; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          final primary = FocusManager.instance.primaryFocus;
          expect(
            _isDescendantOfFinder(tester, primary?.context, sheetFinder),
            isTrue,
            reason: 'Tab #$i escaped PlanExecutionDrawer sheet to $primary',
          );
          expect(
            _isDescendantOfFinder(tester, primary?.context, scrimFinder),
            isFalse,
          );
        }

        // Escape dismisses and restores focus to drawer toggle.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(scrimFinder, findsNothing);
        expect(toggleFocusNode.hasFocus, isTrue);

        // Reopen and close via close button; focus is restored to drawer toggle.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(sheetFinder, findsOneWidget);

        await tester.tap(
          find.byKey(const Key('plans.detail.executionDrawer.close')),
        );
        await tester.pumpAndSettle();
        expect(sheetFinder, findsNothing);
        expect(toggleFocusNode.hasFocus, isTrue);
        await tester.pump(const Duration(milliseconds: 600));
      },
    );

    testWidgets(
      'Floating step detail sheet moves focus in, dismisses on Escape with focus restoration, and preserves background graph click dismissal',
      (tester) async {
        final fake = FakeTransport()..currentPlans = [_samplePlan()];
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(1280, 860),
          fake: fake,
        );
        ctx.layoutCubit.openWork(mode: 'plans');
        final shellCtx = tester.element(find.byType(LobeShellView));
        shellCtx.read<PlansBloc>().add(const PlanSelected(42));
        await tester.pumpAndSettle();

        // Switch to Blueprint mode (which hosts PlanStepsGraphView).
        await tester.tap(find.byKey(const Key('plans.detail.mode.blueprint')));
        await tester.pumpAndSettle();

        final stepNodeFinder = find.byKey(
          const Key('plans.detail.stepNode.S1'),
        );
        expect(stepNodeFinder, findsOneWidget);

        // Focus S1 step node and activate with Enter.
        final stepFocusNode = Focus.of(
          tester.element(find.byKey(const Key('plans.detail.stepTooltip.S1'))),
        );
        stepFocusNode.requestFocus();
        await tester.pump();
        await tester.pump();
        expect(stepFocusNode.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        final stepSheetFinder = find.byKey(
          const Key('plans.detail.stepDetail'),
        );
        expect(stepSheetFinder, findsOneWidget);

        // Focus moved into the floating step detail sheet scope.
        final primary = FocusManager.instance.primaryFocus;
        expect(primary, isNotNull);
        expect(
          primary!.debugLabel == 'plans.stepDetailSheet' ||
              _isDescendantOfFinder(tester, primary.context, stepSheetFinder),
          isTrue,
        );

        // Escape dismisses the sheet and restores focus to the step node.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(stepSheetFinder, findsNothing);
        expect(stepFocusNode.hasFocus, isTrue);

        // Reopen and verify background graph tap still dismisses and restores focus.
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(stepSheetFinder, findsOneWidget);

        // Tap empty background canvas area on the left of the visible graph.
        await tester.ensureVisible(
          find.byKey(const Key('plans.detail.stepsGraph')),
        );
        await tester.pumpAndSettle();
        final bgRect = tester.getRect(
          find.byKey(const ValueKey<String>('graph.backgroundDismiss')),
        );
        await tester.tapAt(Offset(bgRect.left + 12, bgRect.bottom - 12));
        await tester.pumpAndSettle();
        expect(stepSheetFinder, findsNothing);
        expect(stepFocusNode.hasFocus, isTrue);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
      },
    );
  });
}
