import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/macos_window_chrome.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/app_tooltip.dart';
import 'package:superagent_gui/core/widgets/status_indicators.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/lobe_shell_view.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

Future<
  ({ConnectionBloc bloc, ShellLayoutCubit layoutCubit, FakeTransport fake})
>
_pumpConnectedShell(
  WidgetTester tester, {
  required Size size,
  FakeTransport? fake,
  Map<String, Object> prefsValues = const {},
  bool reduceMotion = false,
  TextDirection textDirection = TextDirection.ltr,
  bool macOsChrome = false,
  bool darkMode = false,
  double textScaleFactor = 1.0,
}) async {
  SharedPreferences.setMockInitialValues(prefsValues);
  final prefs = await SharedPreferences.getInstance();
  final storage = ConnectionStorage(prefs);
  final transport = fake ?? FakeTransport();
  final bloc = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => transport,
    storage: storage,
  );
  final layoutCubit = ShellLayoutCubit(storage: storage);
  if (darkMode) {
    layoutCubit.setThemeOverride(true);
  } else {
    layoutCubit.setThemeOverride(false);
  }

  debugMacOsDesktopChromeOverride = macOsChrome;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  tester.platformDispatcher.textScaleFactorTestValue = textScaleFactor;
  tester.platformDispatcher.accessibilityFeaturesTestValue =
      FakeAccessibilityFeatures(disableAnimations: reduceMotion);
  addTearDown(() {
    debugMacOsDesktopChromeOverride = null;
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
    bloc.close();
    layoutCubit.close();
  });

  await tester.pumpWidget(
    Directionality(
      textDirection: textDirection,
      child: SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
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
  return (bloc: bloc, layoutCubit: layoutCubit, fake: transport);
}

List<PlanDetailView> _makePlans(int count) => [
  for (var i = 1; i <= count; i++)
    PlanDetailView(
      id: i,
      slug: 'plan-$i',
      title: '超长活跃计划标题用于验证滚动与省略号不换行-$i',
      status: i == 1 ? PlanStatus.pendingReview : PlanStatus.executing,
      summary: 'Summary $i',
      createdAt: 1700000000000 + i * 1000,
      updatedAt: 1700000000000 + i * 2000,
    ),
];

void main() {
  testWidgets(
    'Divided geometry, single hairline, shared canvas in light/dark, and exact 240/68 icon centers',
    (tester) async {
      final ctx = await _pumpConnectedShell(
        tester,
        size: const Size(1440, 900),
        macOsChrome: false,
        darkMode: false,
      );

      final sidebarRect = tester.getRect(
        find.byKey(const Key('shell.leftSidebar')),
      );
      expect(sidebarRect.width, closeTo(240.0, 0.5));
      expect(sidebarRect.left, closeTo(0.0, 0.5));

      // Header brand + fold button + nav rows + footer avatar all share 36px height and 16px gaps.
      final foldBtn = find.byKey(const Key('shell.toggleLeftSidebarButton'));
      final foldRectOpen = tester.getRect(foldBtn);
      expect(foldRectOpen.height, closeTo(36.0, 0.5));
      expect(foldRectOpen.width, closeTo(36.0, 0.5));
      expect(foldRectOpen.top, closeTo(16.0, 0.5));
      expect(sidebarRect.right - foldRectOpen.right, closeTo(16.0, 0.5));

      expect(find.byKey(const Key('shell.nav.welcome')), findsNothing);
      final routerIcon = find.descendant(
        of: find.byKey(const Key('shell.routerEntryTile')),
        matching: find.byIcon(FLucideIcons.sparkles),
      );
      final cronIcon = find.descendant(
        of: find.byKey(const Key('shell.nav.cron')),
        matching: find.byIcon(FLucideIcons.clock),
      );
      final workIcon = find.descendant(
        of: find.byKey(const Key('shell.nav.work')),
        matching: find.byIcon(FLucideIcons.kanban),
      );
      final settingsRectOpen = tester.getRect(
        find.byKey(const Key('shell.openSettingsButton')),
      );
      expect(settingsRectOpen.height, closeTo(36.0, 0.5));
      expect(settingsRectOpen.left, closeTo(16.0, 0.5));
      expect(900.0 - settingsRectOpen.bottom, closeTo(16.0, 0.5));

      final openCenters = <String, Offset>{
        'router': tester.getCenter(routerIcon),
        'work': tester.getCenter(workIcon),
        'cron': tester.getCenter(cronIcon),
      };
      for (final entry in openCenters.entries) {
        expect(
          entry.value.dx,
          closeTo(34.0, 0.5),
          reason: '${entry.key} open dx',
        );
      }

      // Single 1px hairline and matching canvas background (light mode).
      final centerStage = find.byKey(const Key('shell.centerStage'));
      final centerRectOpen = tester.getRect(centerStage);
      expect(centerRectOpen.left - sidebarRect.right, closeTo(1.0, 0.5));
      final sidebarContainer = tester
          .widgetList<Container>(
            find.ancestor(
              of: find.byKey(const Key('shell.leftSidebar')),
              matching: find.byType(Container),
            ),
          )
          .firstWhere((c) => c.decoration is BoxDecoration);
      final sidebarDecoration = sidebarContainer.decoration! as BoxDecoration;
      expect(sidebarDecoration.color, AppVisualTokens.light.canvas);

      // Dark mode shares dark canvas.
      ctx.layoutCubit.setThemeOverride(true);
      await tester.pumpAndSettle();
      final sidebarDarkContainer = tester
          .widgetList<Container>(
            find.ancestor(
              of: find.byKey(const Key('shell.leftSidebar')),
              matching: find.byType(Container),
            ),
          )
          .firstWhere((c) => c.decoration is BoxDecoration);
      expect(
        (sidebarDarkContainer.decoration! as BoxDecoration).color,
        AppVisualTokens.dark.canvas,
      );

      // Fold to 68px icon rail: every icon stays at exact same (dx, dy)!
      await tester.tap(foldBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 620));

      final foldedRect = tester.getRect(
        find.byKey(const Key('shell.leftSidebar')),
      );
      expect(foldedRect.width, closeTo(68.0, 0.5));
      final foldRectClosed = tester.getRect(foldBtn);
      expect(foldRectClosed.top, closeTo(foldRectOpen.top, 0.5));
      expect(foldRectClosed.center.dx, closeTo(34.0, 0.5));

      final foldedCenters = <String, Offset>{
        'router': tester.getCenter(routerIcon),
        'work': tester.getCenter(workIcon),
        'cron': tester.getCenter(cronIcon),
      };
      for (final key in openCenters.keys) {
        expect(
          foldedCenters[key]!.dx,
          closeTo(openCenters[key]!.dx, 0.5),
          reason: '$key dx drift',
        );
        expect(
          foldedCenters[key]!.dy,
          closeTo(openCenters[key]!.dy, 0.5),
          reason: '$key dy drift',
        );
      }

      // Nav labels never wrap and controls stay 36px high.
      for (final k in const [
        'shell.routerEntryTile',
        'shell.nav.work',
        'shell.nav.cron',
      ]) {
        expect(tester.getRect(find.byKey(Key(k))).height, closeTo(36.0, 0.5));
      }
    },
  );

  testWidgets(
    '10x rapid Cmd+\\ fold/open preserves fold button Element, focus, mid-flight reversal, and zero wrapping',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(1440, 900),
          macOsChrome: false,
        );

        final foldBtn = find.byKey(const Key('shell.toggleLeftSidebarButton'));
        final initialElement = tester.element(foldBtn);
        final initialTop = tester.getRect(foldBtn).top;

        // Move focus onto the fold button.
        final focusFinder = find.descendant(
          of: foldBtn,
          matching: find.byType(Focus),
        );
        final focusWidget = tester.widget<Focus>(focusFinder.first);
        focusWidget.focusNode?.requestFocus();
        await tester.pump();
        expect(focusWidget.focusNode?.hasFocus, isTrue);

        for (var i = 0; i < 10; i++) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
          // Pump partway through the 580ms animation to exercise mid-flight reversal.
          await tester.pump(const Duration(milliseconds: 140));
          expect(
            identical(tester.element(foldBtn), initialElement),
            isTrue,
            reason: 'Fold button must never unmount/remount on toggle $i',
          );
          expect(
            focusWidget.focusNode?.hasFocus,
            isTrue,
            reason: 'Fold button must keep keyboard focus on toggle $i',
          );
          expect(tester.getRect(foldBtn).top, closeTo(initialTop, 0.5));
        }

        // Check mid-flight width is strictly between 68 and 240.
        final midWidth = tester
            .getRect(find.byKey(const Key('shell.leftSidebar')))
            .width;
        expect(midWidth, greaterThanOrEqualTo(68.0));
        expect(midWidth, lessThanOrEqualTo(240.0));

        await tester.pumpAndSettle();
        // Even toggles end back open.
        expect(ctx.layoutCubit.state.leftSidebarOpen, isTrue);
        expect(
          tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
          closeTo(240.0, 0.5),
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'Reload while folded starts directly at 68px rail with zero flash',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        'superagent.ui.last_user_id': 'alice',
        'superagent.ui.left_sidebar_open.u.alice': false,
        'superagent.ui.left_sidebar_open.u.bob': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      final fake = FakeTransport();
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final layoutCubit = ShellLayoutCubit(storage: storage);
      expect(layoutCubit.state.leftSidebarOpen, isFalse);

      debugMacOsDesktopChromeOverride = false;
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugMacOsDesktopChromeOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
        layoutCubit.close();
      });

      await tester.pumpWidget(
        SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
      );
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      // Pump only one frame after connection settles — no 580ms slide allowed!
      await tester.pump();
      await tester.pump();
      await tester.pump();
      expect(
        tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
        closeTo(68.0, 0.5),
      );

      // Switching user to bob restores bob's saved open state.
      layoutCubit.setActiveUser('bob');
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      expect(layoutCubit.state.leftSidebarOpen, isTrue);
      expect(
        tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
        closeTo(240.0, 0.5),
      );
    },
  );

  testWidgets(
    'Right dock keeps center >= 400px: auto-folds & restores at 1024px, preserves user fold, overlays when wide, and auto-folds on narrow resize',
    (tester) async {
      final ctx = await _pumpConnectedShell(
        tester,
        size: const Size(1440, 900),
      );

      // At 1440px: sidebar + center + docked right dock all fit side by side.
      ctx.layoutCubit.openInspector();
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
        closeTo(240.0, 0.5),
      );
      expect(
        tester.getRect(find.byKey(const Key('shell.centerStage'))).width,
        greaterThanOrEqualTo(400.0),
      );
      expect(find.byKey(const Key('shell.mediumInspectorScrim')), findsNothing);

      ctx.layoutCubit.toggleRightInspector(sizeClass: WindowSizeClass.expanded);
      await tester.pumpAndSettle();

      // At 1024px: opening wide Right Dock (512px) auto-folds sidebar to 68px rail, center >= 400px.
      tester.view.physicalSize = const Size(1024, 900);
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
        closeTo(240.0, 0.5),
      );

      ctx.layoutCubit.setRightInspectorWide(true);
      ctx.layoutCubit.openInspector();
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      expect(
        tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
        closeTo(68.0, 0.5),
      );
      expect(
        tester.getRect(find.byKey(const Key('shell.centerStage'))).width,
        greaterThanOrEqualTo(400.0),
      );
      expect(find.byKey(const Key('shell.mediumInspectorScrim')), findsNothing);

      // Widening dock past 554px at 1024px overlays over dimmed scrim instead of squeezing center below 400px.
      ctx.layoutCubit.setRightInspectorWide(false);
      ctx.layoutCubit.setRightInspectorWidth(600.0);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.mediumInspectorScrim')),
        findsOneWidget,
      );
      expect(
        tester.getRect(find.byKey(const Key('shell.centerStage'))).width,
        greaterThanOrEqualTo(400.0),
      );

      // Closing overlay via Escape restores the product-folded sidebar back to 240px.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      expect(ctx.layoutCubit.state.rightInspectorOpen, isFalse);
      expect(
        tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
        closeTo(240.0, 0.5),
      );

      // If user folded sidebar manually first, closing dock keeps it folded!
      ctx.layoutCubit.setRightInspectorWidth(
        ShellLayoutState.defaultRightInspectorWidth,
      );
      await tester.tap(find.byKey(const Key('shell.toggleLeftSidebarButton')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      expect(
        tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
        closeTo(68.0, 0.5),
      );

      ctx.layoutCubit.openInspector();
      await tester.pumpAndSettle();
      ctx.layoutCubit.toggleRightInspector(sizeClass: WindowSizeClass.expanded);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      expect(
        tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
        closeTo(68.0, 0.5),
      );

      // Re-open sidebar, narrow 1024 -> 900 -> 1440: auto-folds at 900, restores at 1440.
      await tester.tap(find.byKey(const Key('shell.toggleLeftSidebarButton')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      expect(ctx.layoutCubit.state.leftSidebarOpen, isTrue);

      tester.view.physicalSize = const Size(900, 900);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      expect(
        tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
        closeTo(68.0, 0.5),
      );

      tester.view.physicalSize = const Size(1440, 900);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));
      expect(
        tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
        closeTo(240.0, 0.5),
      );
    },
  );

  testWidgets(
    'Phone 390px: lands on 主会话 with bottom tabs, 84% drawer (<= 360px), 44px rows, Escape closes & restores focus',
    (tester) async {
      await _pumpConnectedShell(tester, size: const Size(390, 844));

      expect(find.byKey(const Key('shell.compactLayout')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.bottomNavigationBar')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.routerStage')), findsOneWidget);

      final menuBtn = find.byKey(const Key('shell.openMobileDrawerButton'));
      expect(menuBtn, findsOneWidget);
      await tester.tap(menuBtn);
      await tester.pumpAndSettle();

      final drawer = find.byKey(const Key('shell.mobileDrawer'));
      expect(drawer, findsOneWidget);
      expect(tester.getRect(drawer).width, closeTo(390.0 * 0.84, 0.5));
      expect(find.byKey(const Key('shell.mobileDrawerScrim')), findsOneWidget);

      // Drawer rows are 44px tall and omit removed welcome tile.
      expect(find.byKey(const Key('shell.nav.welcome')), findsNothing);
      expect(
        tester.getRect(find.byKey(const Key('shell.routerEntryTile'))).height,
        closeTo(44.0, 0.5),
      );
      expect(
        tester.getRect(find.byKey(const Key('shell.nav.work'))).height,
        closeTo(44.0, 0.5),
      );
      expect(
        tester.getRect(find.byKey(const Key('shell.nav.cron'))).height,
        closeTo(44.0, 0.5),
      );

      // Escape closes drawer and returns focus to the trigger button.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.mobileDrawer')), findsNothing);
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
      expect(menuFocus.focusNode?.hasFocus, isTrue);

      // Picking a nav item closes the drawer and navigates.
      await tester.tap(menuBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.nav.work')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.mobileDrawer')), findsNothing);
      expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);
      expect(
        tester
            .widget<FBottomNavigationBar>(
              find.byKey(const Key('shell.bottomNavigationBar')),
            )
            .index,
        1,
      );

      // Opening Scheduled Tasks from the compact drawer highlights the 定时任务 bottom tab (index 2).
      await tester.tap(menuBtn);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.nav.cron')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.mobileDrawer')), findsNothing);
      expect(find.byKey(const Key('shell.cronStage')), findsOneWidget);
      expect(
        tester
            .widget<FBottomNavigationBar>(
              find.byKey(const Key('shell.bottomNavigationBar')),
            )
            .index,
        2,
      );
    },
  );

  testWidgets(
    'Rail flyout for active plans, semantics landmark/selected/expanded, reduced motion, RTL, and scrolling long list',
    (tester) async {
      final fake = FakeTransport();
      fake.currentPlans = _makePlans(15);
      final semanticsHandle = tester.ensureSemantics();
      try {
        // Test in short viewport with 15 long-titled active plans.
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(1440, 480),
          fake: fake,
        );

        // Semantics: navigation landmark, expanded=true on fold button, selected on 主会话.
        final navNode = tester.getSemantics(
          find.byKey(const Key('shell.leftSidebar')),
        );
        expect(navNode.label, '主导航');
        final foldSem = tester.getSemantics(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );
        expect(foldSem.flagsCollection.isExpanded, Tristate.isTrue);
        final routerSem = tester.getSemantics(
          find.byKey(const Key('shell.routerEntryTile')),
        );
        expect(routerSem.flagsCollection.isSelected, Tristate.isTrue);

        // Scrollable nav list keeps top header & footer pinned in a short viewport.
        final headerTop = tester
            .getRect(find.byKey(const Key('shell.toggleLeftSidebarButton')))
            .top;
        final footerBottom = tester
            .getRect(find.byKey(const Key('shell.openSettingsButton')))
            .bottom;
        await tester.drag(
          find.byKey(const Key('shell.sidebar.navList')),
          const Offset(0, -300),
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .getRect(find.byKey(const Key('shell.toggleLeftSidebarButton')))
              .top,
          closeTo(headerTop, 0.5),
        );
        expect(
          tester
              .getRect(find.byKey(const Key('shell.openSettingsButton')))
              .bottom,
          closeTo(footerBottom, 0.5),
        );

        // Fold to rail: active plans open as a flyout beside the rail, label stays in semantics.
        await tester.tap(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 650));

        final foldedSem = tester.getSemantics(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );
        expect(foldedSem.flagsCollection.isExpanded, Tristate.isFalse);
        final workSem = tester.getSemantics(
          find.byKey(const Key('shell.nav.work')),
        );
        expect(workSem.label, contains('工作'));

        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.nav.plans.flyout.all')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.nav.plans.flyout.all')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.plansStage')), findsOneWidget);

        // Navigate across table (board list), form (cron), and verify reduced motion snaps width immediately.
        ctx.layoutCubit.openWork(mode: 'list');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);

        ctx.layoutCubit.selectSection(NavSection.cron);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.cronStage')), findsOneWidget);

        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: true);
        await tester.tap(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );
        await tester.pump();
        // Immediately at 240px (no sliding under reduced motion), fades over 150ms.
        expect(
          tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
          closeTo(240.0, 0.5),
        );
        await tester.pump(const Duration(milliseconds: 200));
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'RTL mirrors sidebar to right edge with icons 34px from right edge',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      final fake = FakeTransport();
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final board = TicketBoardCubit(connection: bloc);
      final detail = TicketDetailBloc(connection: bloc, board: board);
      final mainSession = MainSessionBloc(
        connection: bloc,
        board: board,
        detail: detail,
      );
      final gov = GovernanceBloc(connection: bloc);
      final insights = InsightsBloc(connection: bloc);
      final plans = PlansBloc(connection: bloc);
      final layoutCubit = ShellLayoutCubit(storage: storage);

      debugMacOsDesktopChromeOverride = false;
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        debugMacOsDesktopChromeOverride = null;
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
        board.close();
        detail.close();
        mainSession.close();
        gov.close();
        insights.close();
        plans.close();
        layoutCubit.close();
      });

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider<ConnectionBloc>.value(value: bloc),
            BlocProvider<TicketBoardCubit>.value(value: board),
            BlocProvider<TicketDetailBloc>.value(value: detail),
            BlocProvider<MainSessionBloc>.value(value: mainSession),
            BlocProvider<GovernanceBloc>.value(value: gov),
            BlocProvider<InsightsBloc>.value(value: insights),
            BlocProvider<PlansBloc>.value(value: plans),
            BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
          ],
          child: MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: const Directionality(
                textDirection: TextDirection.rtl,
                child: LobeShellView(),
              ),
            ),
          ),
        ),
      );
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await tester.pumpAndSettle();

      final sidebarRect = tester.getRect(
        find.byKey(const Key('shell.leftSidebar')),
      );
      expect(sidebarRect.right, closeTo(1440.0, 0.5));
      expect(sidebarRect.width, closeTo(240.0, 0.5));

      final routerIcon = find.descendant(
        of: find.byKey(const Key('shell.routerEntryTile')),
        matching: find.byIcon(FLucideIcons.sparkles),
      );
      expect(1440.0 - tester.getCenter(routerIcon).dx, closeTo(34.0, 0.5));

      await tester.tap(find.byKey(const Key('shell.toggleLeftSidebarButton')));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 650));

      final foldedRect = tester.getRect(
        find.byKey(const Key('shell.leftSidebar')),
      );
      expect(foldedRect.right, closeTo(1440.0, 0.5));
      expect(foldedRect.width, closeTo(68.0, 0.5));
      expect(1440.0 - tester.getCenter(routerIcon).dx, closeTo(34.0, 0.5));
    },
  );

  testWidgets(
    'Toggling sidebar never remounts center stage and keeps workbench composer centered in sync',
    (tester) async {
      final ctx = await _pumpConnectedShell(
        tester,
        size: const Size(1440, 900),
        macOsChrome: false,
      );
      final foldBtn = find.byKey(const Key('shell.toggleLeftSidebarButton'));

      Future<void> verifyStableToggle(Finder stageFinder, String label) async {
        final initialElement = tester.element(stageFinder);
        for (final direction in const ['fold', 'open']) {
          await tester.tap(foldBtn);
          for (final step in const [0, 50, 200, 400]) {
            await tester.pump(Duration(milliseconds: step));
            expect(
              identical(tester.element(stageFinder), initialElement),
              isTrue,
              reason: '$label must not remount during $direction (+${step}ms)',
            );
            if (label == 'workbench') {
              final stageCenter = tester.getCenter(stageFinder).dx;
              final composerCenter = tester
                  .getCenter(find.byKey(const Key('shell.composerCard')))
                  .dx;
              expect(
                composerCenter,
                closeTo(stageCenter, 0.5),
                reason:
                    'Composer and router stage must stay horizontally aligned during $direction (+${step}ms)',
              );
            }
          }
          await tester.pump(const Duration(milliseconds: 650));
          expect(
            identical(tester.element(stageFinder), initialElement),
            isTrue,
            reason: '$label must not remount after $direction settles',
          );
          if (label == 'workbench') {
            final stageCenter = tester.getCenter(stageFinder).dx;
            final composerCenter = tester
                .getCenter(find.byKey(const Key('shell.composerCard')))
                .dx;
            expect(composerCenter, closeTo(stageCenter, 0.5));
          }
        }
      }

      // 1. Workbench (RouterConversationView + composer alignment).
      await verifyStableToggle(
        find.byKey(const Key('shell.routerStage')),
        'workbench',
      );

      // 2. Heavy stage (BoardStage, which freezes body width during animation).
      ctx.layoutCubit.openWork(mode: 'kanban');
      await tester.pumpAndSettle();
      await verifyStableToggle(
        find.byKey(const Key('shell.boardStage')),
        'board',
      );
    },
  );

  testWidgets(
    'Sidebar width and center edge animate monotonically with zero frame-0 snap',
    (tester) async {
      await _pumpConnectedShell(
        tester,
        size: const Size(1440, 900),
        macOsChrome: false,
      );
      final sidebar = find.byKey(const Key('shell.leftSidebar'));
      final center = find.byKey(const Key('shell.centerStage'));
      final foldBtn = find.byKey(const Key('shell.toggleLeftSidebarButton'));

      // Open -> Fold (240 -> 68).
      await tester.tap(foldBtn);
      var prevWidth = tester.getRect(sidebar).width;
      var prevCenterLeft = tester.getRect(center).left;
      expect(
        prevWidth,
        closeTo(240.0, 0.5),
        reason: 'Frame 0 of fold must start at 240px, never snap to 68px',
      );
      expect(prevCenterLeft, closeTo(241.0, 0.5));

      for (var ms = 16; ms <= 640; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        final w = tester.getRect(sidebar).width;
        final cl = tester.getRect(center).left;
        expect(
          w,
          lessThanOrEqualTo(prevWidth + 0.001),
          reason: 'Fold width jumped backward at ${ms}ms ($prevWidth -> $w)',
        );
        expect(
          cl,
          lessThanOrEqualTo(prevCenterLeft + 0.001),
          reason:
              'Fold center left jumped backward at ${ms}ms ($prevCenterLeft -> $cl)',
        );
        prevWidth = w;
        prevCenterLeft = cl;
      }
      expect(prevWidth, closeTo(68.0, 0.5));
      expect(prevCenterLeft, closeTo(69.0, 0.5));

      // Fold -> Open (68 -> 240).
      await tester.tap(foldBtn);
      prevWidth = tester.getRect(sidebar).width;
      prevCenterLeft = tester.getRect(center).left;
      expect(
        prevWidth,
        closeTo(68.0, 0.5),
        reason: 'Frame 0 of open must start at 68px, never snap to 240px',
      );
      expect(prevCenterLeft, closeTo(69.0, 0.5));

      for (var ms = 16; ms <= 640; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        final w = tester.getRect(sidebar).width;
        final cl = tester.getRect(center).left;
        expect(
          w,
          greaterThanOrEqualTo(prevWidth - 0.001),
          reason: 'Open width jumped backward at ${ms}ms ($prevWidth -> $w)',
        );
        expect(
          cl,
          greaterThanOrEqualTo(prevCenterLeft - 0.001),
          reason:
              'Open center left jumped backward at ${ms}ms ($prevCenterLeft -> $cl)',
        );
        prevWidth = w;
        prevCenterLeft = cl;
      }
      expect(prevWidth, closeTo(240.0, 0.5));
      expect(prevCenterLeft, closeTo(241.0, 0.5));
    },
  );

  testWidgets(
    'Folded rail avatar status and alert dots are never clipped by ClipRRect and expose online/offline/alert semantics',
    (tester) async {
      final fake = FakeTransport(
        currentStatus: const HubStatus(
          code: 1,
          items: [HubStatusItem(kind: 'warning', title: 'test alert')],
        ),
      );
      final semanticsHandle = tester.ensureSemantics();
      try {
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(1440, 900),
          fake: fake,
          macOsChrome: false,
        );

        final sidebar = find.byKey(const Key('shell.leftSidebar'));
        final openSettingsBtn = find.byKey(
          const Key('shell.openSettingsButton'),
        );
        final hubStatusDot = find.byKey(const Key('shell.hubStatusDot'));
        final oldRailAlertDot = find.byKey(
          const Key('shell.railHealthAlertDot'),
        );
        final obsNav = find.byKey(const Key('shell.nav.observability'));
        final obsBadge = find.byKey(const Key('shell.nav.observabilityBadge'));
        final obsRailDot = find.byKey(
          const Key('shell.nav.observabilityRailDot'),
        );
        final foldBtn = find.byKey(const Key('shell.toggleLeftSidebarButton'));

        expect(openSettingsBtn, findsOneWidget);
        expect(hubStatusDot, findsOneWidget);
        expect(oldRailAlertDot, findsNothing);
        expect(obsNav, findsOneWidget);
        expect(obsBadge, findsOneWidget);
        final onlineSem = tester.getSemantics(openSettingsBtn);
        expect(onlineSem.label, contains('已连接'));
        expect(onlineSem.label, isNot(contains('1 项健康告警')));
        final obsSem = tester.getSemantics(obsNav);
        expect(obsSem.label, contains('1 项健康告警'));

        final onlineDot = tester.widget<StatusDot>(
          find.ancestor(of: hubStatusDot, matching: find.byType(StatusDot)),
        );
        expect(onlineDot.shape, StatusDotShape.circle);

        final openAvatarCenterX = tester.getRect(openSettingsBtn).left + 18.0;
        expect(openAvatarCenterX, closeTo(34.0, 0.5));
        expect(
          find.descendant(
            of: openSettingsBtn,
            matching: find.ancestor(
              of: hubStatusDot,
              matching: find.byType(ClipRRect),
            ),
          ),
          findsNothing,
        );

        // Fold to 68px rail.
        await tester.tap(foldBtn);
        await tester.pumpAndSettle();

        final sidebarRect = tester.getRect(sidebar);
        final foldedBtnRect = tester.getRect(openSettingsBtn);
        expect(foldedBtnRect.center.dx, closeTo(openAvatarCenterX, 0.5));
        expect(foldedBtnRect.center.dx, closeTo(34.0, 0.5));

        expect(hubStatusDot, findsOneWidget);
        expect(oldRailAlertDot, findsNothing);
        expect(obsRailDot, findsOneWidget);

        final alertDot = tester.widget<StatusDot>(
          find.ancestor(of: obsRailDot, matching: find.byType(StatusDot)),
        );
        expect(alertDot.shape, StatusDotShape.diamond);

        for (final entry in [
          ('hubStatusDot', hubStatusDot, openSettingsBtn, 9.0),
          ('observabilityRailDot', obsRailDot, obsNav, 6.0),
        ]) {
          final (name, dotFinder, ownerFinder, expectedSize) = entry;
          expect(
            find.descendant(
              of: ownerFinder,
              matching: find.ancestor(
                of: dotFinder,
                matching: find.byType(ClipRRect),
              ),
            ),
            findsNothing,
            reason: '$name must not sit inside a ClipRRect',
          );
          final dotRect = tester.getRect(dotFinder);
          expect(
            dotRect.width,
            closeTo(expectedSize, 0.1),
            reason: '$name width',
          );
          expect(
            dotRect.height,
            closeTo(expectedSize, 0.1),
            reason: '$name height',
          );
          expect(dotRect.left, greaterThanOrEqualTo(sidebarRect.left));
          expect(dotRect.right, lessThanOrEqualTo(sidebarRect.right));
          expect(dotRect.top, greaterThanOrEqualTo(sidebarRect.top));
          expect(dotRect.bottom, lessThanOrEqualTo(sidebarRect.bottom));
        }

        // Toggle hub unreachable while folded: shape switches to diamond and semantics reports 未连接.
        fake.statusError = Exception('hub offline');
        ctx.bloc.add(const ConnectionHealthCheckTicked());
        await tester.pumpAndSettle();

        final offlineSem = tester.getSemantics(openSettingsBtn);
        expect(offlineSem.label, contains('未连接'));
        expect(offlineSem.label, isNot(contains('1 项健康告警')));
        final offlineDot = tester.widget<StatusDot>(
          find.ancestor(of: hubStatusDot, matching: find.byType(StatusDot)),
        );
        expect(offlineDot.shape, StatusDotShape.diamond);
        final offlineRect = tester.getRect(hubStatusDot);
        expect(offlineRect.width, closeTo(9.0, 0.1));
        expect(offlineRect.height, closeTo(9.0, 0.1));
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'Sidebar nav entries and project scope switcher expose attention state in semantics',
    (tester) async {
      final fake = FakeTransport(
        initialProjects: const [
          ProjectView(name: 'alpha', kind: 'local', path: '/tmp/alpha'),
          ProjectView(name: 'beta', kind: 'local', path: '/tmp/beta'),
        ],
        initialTickets: const [
          TicketSummary(
            id: 'T-201',
            shortName: 'T-201',
            title: 'Beta needs review',
            phase: TicketPhase.personReview,
            source: 'gui',
            scope: 'beta',
            createdAt: 1700000000000,
            updatedAt: 1700000001000,
          ),
        ],
      )..currentPlans = _makePlans(2);

      final semanticsHandle = tester.ensureSemantics();
      try {
        await _pumpConnectedShell(
          tester,
          size: const Size(1440, 900),
          fake: fake,
          macOsChrome: false,
        );

        // Collapse plans sublist so the work nav entry displays its attention dot.
        await tester.tap(find.byKey(const Key('shell.nav.plans.expandToggle')));
        await tester.pumpAndSettle();
        final workSem = tester.getSemantics(
          find.byKey(const Key('shell.nav.work')),
        );
        expect(workSem.label, contains('工作'));
        expect(workSem.label, contains('有待处理提醒'));

        // Sidebar must not render a duplicate project switcher.
        expect(
          find.byKey(const Key('shell.sidebar.projectSwitcher')),
          findsNothing,
        );

        // Open shared top-bar project scope selector and verify _itemDetails StatusDot semantics.
        final switcher = find.byKey(
          const Key('shell.header.projectScopeSelector'),
        );
        await tester.tap(switcher);
        await tester.pumpAndSettle();

        final betaDot = find.byKey(
          const Key('shell.header.projectScope.beta.needsPerson'),
        );
        expect(betaDot, findsOneWidget);
        expect(tester.getSemantics(betaDot).label, contains('1 项待你决定'));

        // Select 'alpha' so 'beta' attention becomes hidden other-project attention.
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.alpha')),
        );
        await tester.pumpAndSettle();

        final switcherSem = tester.getSemantics(switcher);
        expect(switcherSem.label, contains('项目范围：alpha'));
        expect(switcherSem.label, contains('其他项目有 1 项待你决定'));
        expect(
          find.byKey(const Key('shell.header.projectScope.hiddenAttentionDot')),
          findsOneWidget,
        );
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'Plans sublist animates smoothly on collapse/expand, reverses mid-flight, and honors reduced motion',
    (tester) async {
      final fake = FakeTransport()..currentPlans = _makePlans(4);
      await _pumpConnectedShell(
        tester,
        size: const Size(1440, 900),
        fake: fake,
        macOsChrome: false,
      );

      final toggle = find.byKey(const Key('shell.nav.plans.expandToggle'));
      final clip = find.byKey(const Key('shell.sidebar.activePlansClip'));
      final list = find.byKey(const Key('shell.sidebar.activePlansList'));

      expect(toggle, findsOneWidget);
      expect(clip, findsOneWidget);
      final openHeight = tester.getRect(clip).height;
      expect(openHeight, greaterThan(100.0));

      // Collapse (1 -> 0).
      await tester.tap(toggle);
      await tester.pump();
      var prevHeight = tester.getRect(clip).height;
      expect(
        prevHeight,
        closeTo(openHeight, 0.5),
        reason: 'Frame 0 of plans collapse must start at openHeight',
      );
      var sawIntermediateCollapse = false;
      for (var ms = 16; ms <= 320; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        if (clip.evaluate().isEmpty) break;
        final h = tester.getRect(clip).height;
        expect(
          h,
          lessThanOrEqualTo(prevHeight + 0.001),
          reason:
              'Collapse height jumped backward at ${ms}ms ($prevHeight -> $h)',
        );
        if (h > 1.0 && h < openHeight - 1.0) {
          sawIntermediateCollapse = true;
        }
        prevHeight = h;
      }
      expect(sawIntermediateCollapse, isTrue);
      await tester.pump(const Duration(milliseconds: 320));
      expect(list, findsNothing);
      expect(clip, findsNothing);

      // Expand (0 -> 1).
      await tester.tap(toggle);
      await tester.pump();
      prevHeight = tester.getRect(clip).height;
      expect(
        prevHeight,
        closeTo(0.0, 0.5),
        reason: 'Frame 0 of plans expand must start at 0',
      );
      var sawIntermediateExpand = false;
      for (var ms = 16; ms <= 320; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        final h = tester.getRect(clip).height;
        expect(
          h,
          greaterThanOrEqualTo(prevHeight - 0.001),
          reason:
              'Expand height jumped backward at ${ms}ms ($prevHeight -> $h)',
        );
        if (h > 1.0 && h < openHeight - 1.0) {
          sawIntermediateExpand = true;
        }
        prevHeight = h;
      }
      expect(sawIntermediateExpand, isTrue);
      expect(tester.getRect(clip).height, closeTo(openHeight, 0.5));

      // Mid-flight reversal (collapse 64ms, then reverse back to open).
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      final midHeight = tester.getRect(clip).height;
      expect(midHeight, greaterThan(5.0));
      expect(midHeight, lessThan(openHeight - 5.0));

      await tester.tap(toggle);
      await tester.pump();
      prevHeight = tester.getRect(clip).height;
      expect(
        prevHeight,
        closeTo(midHeight, 0.5),
        reason: 'Mid-flight reversal must resume from current height',
      );
      for (var ms = 16; ms <= 320; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        final h = tester.getRect(clip).height;
        expect(
          h,
          greaterThanOrEqualTo(prevHeight - 0.001),
          reason:
              'Reversal height jumped backward at ${ms}ms ($prevHeight -> $h)',
        );
        prevHeight = h;
      }
      expect(tester.getRect(clip).height, closeTo(openHeight, 0.5));

      // Reduced motion: fades without sliding, unmounts after 150ms.
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      await tester.tap(toggle);
      await tester.pump(const Duration(milliseconds: 48));
      expect(clip, findsOneWidget);
      expect(tester.getRect(clip).height, closeTo(openHeight, 0.5));
      await tester.pump(const Duration(milliseconds: 200));
      expect(list, findsNothing);
    },
  );

  testWidgets(
    'Folding and unfolding the sidebar with active plans never overflows the plan tile Row',
    (tester) async {
      final fake = FakeTransport()..currentPlans = _makePlans(4);
      await _pumpConnectedShell(
        tester,
        size: const Size(1440, 900),
        fake: fake,
        macOsChrome: false,
      );

      expect(
        find.byKey(const Key('shell.sidebar.plan.plan-1')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      final foldBtn = find.byKey(const Key('shell.toggleLeftSidebarButton'));
      final planTile = find.byKey(const Key('shell.sidebar.plan.plan-1'));
      final openLeft = tester.getRect(planTile).left;

      // Fold: every animation frame keeps the plan tile's leading icon anchored
      // and never throws a RenderFlex overflow.
      await tester.tap(foldBtn);
      await tester.pump();
      Object? firstError;
      for (var ms = 16; ms <= 640; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        final error = tester.takeException();
        if (error != null) firstError ??= error;
        if (planTile.evaluate().isNotEmpty) {
          final iconRect = tester.getRect(
            find.descendant(of: planTile, matching: find.byType(StatusIcon)),
          );
          expect(
            iconRect.left,
            closeTo(openLeft + 9, 0.5),
            reason: 'Plan status icon must stay anchored at ${ms}ms',
          );
        }
      }
      expect(
        firstError,
        isNull,
        reason: 'Fold animation overflowed: $firstError',
      );

      // Unfold: same invariant in reverse.
      await tester.tap(foldBtn);
      await tester.pump();
      for (var ms = 16; ms <= 640; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        final error = tester.takeException();
        if (error != null) firstError ??= error;
        if (planTile.evaluate().isNotEmpty) {
          final iconRect = tester.getRect(
            find.descendant(of: planTile, matching: find.byType(StatusIcon)),
          );
          expect(
            iconRect.left,
            closeTo(openLeft + 9, 0.5),
            reason: 'Plan status icon must stay anchored at ${ms}ms',
          );
        }
      }
      expect(
        firstError,
        isNull,
        reason: 'Unfold animation overflowed: $firstError',
      );
    },
  );

  testWidgets(
    'primaryNavSections binds Ctrl+1..5 (ignoring 6..9) and compact drawer exposes cron, decisions, and observability',
    (tester) async {
      expect(primaryNavSections, const [
        NavSection.workbench,
        NavSection.work,
        NavSection.cron,
        NavSection.decisions,
        NavSection.observability,
      ]);

      final ctx = await _pumpConnectedShell(
        tester,
        size: const Size(1440, 900),
        macOsChrome: false,
      );

      Future<void> sendCtrlDigit(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
      }

      await sendCtrlDigit(LogicalKeyboardKey.digit2);
      expect(ctx.layoutCubit.state.section, NavSection.work);
      await sendCtrlDigit(LogicalKeyboardKey.digit3);
      expect(ctx.layoutCubit.state.section, NavSection.cron);
      await sendCtrlDigit(LogicalKeyboardKey.digit4);
      expect(ctx.layoutCubit.state.section, NavSection.decisions);
      await sendCtrlDigit(LogicalKeyboardKey.digit5);
      expect(ctx.layoutCubit.state.section, NavSection.observability);

      for (final key in const [
        LogicalKeyboardKey.digit6,
        LogicalKeyboardKey.digit7,
        LogicalKeyboardKey.digit8,
        LogicalKeyboardKey.digit9,
      ]) {
        await sendCtrlDigit(key);
        expect(ctx.layoutCubit.state.section, NavSection.observability);
      }

      await sendCtrlDigit(LogicalKeyboardKey.digit1);
      expect(ctx.layoutCubit.state.section, NavSection.workbench);

      // Resize to compact mobile and verify cron maps to index 2 and observability maps to 更多 (index 4).
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();

      final semanticsHandle = tester.ensureSemantics();
      try {
        await tester.tap(find.byKey(const Key('shell.openMobileDrawerButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.cron')));
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.section, NavSection.cron);
        expect(
          tester
              .widget<FBottomNavigationBar>(
                find.byKey(const Key('shell.bottomNavigationBar')),
              )
              .index,
          2,
        );

        // Reopen drawer: cron tile carries selected semantics, then jump to observability.
        await tester.tap(find.byKey(const Key('shell.openMobileDrawerButton')));
        await tester.pumpAndSettle();
        final cronSem = tester.getSemantics(
          find.byKey(const Key('shell.nav.cron')),
        );
        expect(cronSem.flagsCollection.isSelected, Tristate.isTrue);
        expect(find.byKey(const Key('shell.nav.decisions')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.nav.observability')));
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.section, NavSection.observability);
        expect(
          tester
              .widget<FBottomNavigationBar>(
                find.byKey(const Key('shell.bottomNavigationBar')),
              )
              .index,
          4,
        );
      } finally {
        semanticsHandle.dispose();
      }
    },
  );

  testWidgets(
    'Shell chrome grows without overflow or clipping at 2.0x text scale',
    (tester) async {
      final fake = FakeTransport()..currentPlans = _makePlans(12);
      final ctx = await _pumpConnectedShell(
        tester,
        size: const Size(1440, 900),
        fake: fake,
        macOsChrome: false,
        textScaleFactor: 2.0,
      );

      ctx.layoutCubit.openInspector();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(
        MediaQuery.textScalerOf(
          tester.element(find.byKey(const Key('shell.leftSidebar'))),
        ).scale(10.0),
        closeTo(20.0, 0.01),
      );

      void expectUnclipped(Finder container, {required double minFloor}) {
        expect(container, findsOneWidget);
        final boxRect = tester.getRect(container);
        expect(boxRect.height, greaterThanOrEqualTo(minFloor));
        final textFinder = find.descendant(
          of: container,
          matching: find.byType(Text),
        );
        expect(textFinder, findsWidgets);
        for (final element in textFinder.evaluate()) {
          final textRect = tester.getRect(
            find.byElementPredicate((e) => e == element),
          );
          expect(
            textRect.top,
            greaterThanOrEqualTo(boxRect.top - 0.5),
            reason: 'Text clipped at top inside $container',
          );
          expect(
            textRect.bottom,
            lessThanOrEqualTo(boxRect.bottom + 0.5),
            reason: 'Text clipped at bottom inside $container',
          );
        }
      }

      for (final key in const [
        'shell.routerEntryTile',
        'shell.nav.work',
        'shell.nav.cron',
      ]) {
        final finder = find.byKey(Key(key));
        await tester.scrollUntilVisible(
          finder,
          120,
          scrollable: find.descendant(
            of: find.byKey(const Key('shell.sidebar.navList')),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        expectUnclipped(finder, minFloor: 36.0);
        expect(
          tester.getRect(finder).height,
          greaterThan(36.0),
          reason: '$key should expand beyond 36px at 2.0x text scale',
        );
      }

      // Account row expands above 36px without vertical clipping.
      final accountRow = find.byKey(const Key('shell.openSettingsButton'));
      expectUnclipped(accountRow, minFloor: 36.0);
      expect(tester.getRect(accountRow).height, greaterThan(36.0));

      // Active plans overflow row expands above 28px without vertical clipping.
      final morePlansRow = find.byKey(
        const Key('shell.sidebar.activePlans.more'),
      );
      await tester.scrollUntilVisible(
        morePlansRow,
        -120,
        scrollable: find.descendant(
          of: find.byKey(const Key('shell.sidebar.navList')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      expectUnclipped(morePlansRow, minFloor: 28.0);
      expect(tester.getRect(morePlansRow).height, greaterThan(28.0));

      // Center stage header keeps minHeight floor and fits scaled text.
      final centerHeader = find.byKey(const Key('shell.centerStageHeader'));
      expectUnclipped(centerHeader, minFloor: AppVisualTokens.headerHeight);

      // Right dock tab bar grows above 52px to fit scaled dock tab chips.
      final dockCubit = BlocProvider.of<RightDockCubit>(
        tester.element(find.byKey(const Key('shell.centerStage'))),
      );
      dockCubit.openContextTab();
      await tester.pumpAndSettle();
      final dockTabBar = find.byKey(const Key('shell.rightDock.tabBar'));
      expectUnclipped(dockTabBar, minFloor: AppVisualTokens.headerHeight);
      expect(
        tester.getRect(dockTabBar).height,
        greaterThan(AppVisualTokens.headerHeight),
      );
    },
  );

  testWidgets(
    'Pane resize handles support keyboard arrows, Shift steps, semantics, single-pointer menu, clamping, and drag',
    (tester) async {
      final semanticsHandle = tester.ensureSemantics();
      try {
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(1440, 900),
          macOsChrome: false,
        );
        ctx.layoutCubit.openInspector();
        await tester.pumpAndSettle();

        final leftHandle = find.byKey(const Key('shell.leftResizeHandle'));
        final rightHandle = find.byKey(const Key('shell.rightResizeHandle'));
        expect(leftHandle, findsOneWidget);
        expect(rightHandle, findsOneWidget);

        // Semantics expose slider role, localized label, and current width.
        final leftSem = tester.getSemantics(leftHandle);
        expect(leftSem.flagsCollection.isSlider, isTrue);
        expect(leftSem.label, '调整左侧栏宽度');
        expect(leftSem.value, '240px');

        final rightSem = tester.getSemantics(rightHandle);
        expect(rightSem.flagsCollection.isSlider, isTrue);
        expect(rightSem.label, '调整右侧面板宽度');
        expect(rightSem.value, '320px');

        // Focus left handle and resize via arrow keys + Shift + clamping.
        final leftFocus = tester.widget<Focus>(
          find
              .descendant(
                of: leftHandle,
                matching: find.byWidgetPredicate(
                  (w) =>
                      w is Focus &&
                      w.focusNode?.debugLabel == 'shell.leftResizeHandle',
                ),
              )
              .first,
        );
        leftFocus.focusNode!.requestFocus();
        await tester.pump();
        expect(leftFocus.focusNode!.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.leftSidebarWidth, closeTo(264.0, 0.5));

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.leftSidebarWidth, closeTo(312.0, 0.5));

        // Clamp at maxLeftSidebarWidth (360px).
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(
          ctx.layoutCubit.state.leftSidebarWidth,
          closeTo(ShellLayoutState.maxLeftSidebarWidth, 0.5),
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.leftSidebarWidth, closeTo(336.0, 0.5));

        // Single-pointer menu on left handle: narrower, wider, reset.
        await tester.tap(leftHandle);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.leftResizeHandle.narrower')),
        );
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.leftSidebarWidth, closeTo(312.0, 0.5));

        await tester.tap(leftHandle);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.leftResizeHandle.wider')));
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.leftSidebarWidth, closeTo(336.0, 0.5));

        await tester.tap(leftHandle);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.leftResizeHandle.reset')));
        await tester.pumpAndSettle();
        expect(
          ctx.layoutCubit.state.leftSidebarWidth,
          closeTo(ShellLayoutState.defaultLeftSidebarWidth, 0.5),
        );

        // Pointer drag still resizes left sidebar.
        await tester.drag(leftHandle, const Offset(30, 0));
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.leftSidebarWidth, greaterThan(240.0));

        // Focus right handle and resize via arrow keys + Shift + clamping.
        final rightFocus = tester.widget<Focus>(
          find
              .descendant(
                of: rightHandle,
                matching: find.byWidgetPredicate(
                  (w) =>
                      w is Focus &&
                      w.focusNode?.debugLabel == 'shell.rightResizeHandle',
                ),
              )
              .first,
        );
        rightFocus.focusNode!.requestFocus();
        await tester.pump();
        expect(rightFocus.focusNode!.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.rightInspectorWidth, closeTo(344.0, 0.5));

        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.rightInspectorWidth, closeTo(392.0, 0.5));

        // Clamp at minRightInspectorWidth (288px).
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        for (var i = 0; i < 4; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        }
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pumpAndSettle();
        expect(
          ctx.layoutCubit.state.rightInspectorWidth,
          closeTo(ShellLayoutState.minRightInspectorWidth, 0.5),
        );

        // Single-pointer menu on right handle: wider, reset.
        await tester.tap(rightHandle);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.rightResizeHandle.wider')),
        );
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.rightInspectorWidth, closeTo(312.0, 0.5));

        await tester.tap(rightHandle);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.rightResizeHandle.reset')),
        );
        await tester.pumpAndSettle();
        expect(
          ctx.layoutCubit.state.rightInspectorWidth,
          closeTo(ShellLayoutState.defaultRightInspectorWidth, 0.5),
        );

        // Pointer drag still resizes right dock.
        await tester.drag(rightHandle, const Offset(-30, 0));
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.rightInspectorWidth, greaterThan(320.0));
      } finally {
        semanticsHandle.dispose();
      }
    },
  );
  testWidgets('Pane resize handles invert arrow keys in RTL layout', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final storage = ConnectionStorage(prefs);
    final fake = FakeTransport();
    final bloc = ConnectionBloc(
      clientFactory: ({required baseUrl, required token}) => fake,
      storage: storage,
    );
    final board = TicketBoardCubit(connection: bloc);
    final detail = TicketDetailBloc(connection: bloc, board: board);
    final mainSession = MainSessionBloc(
      connection: bloc,
      board: board,
      detail: detail,
    );
    final gov = GovernanceBloc(connection: bloc);
    final insights = InsightsBloc(connection: bloc);
    final plans = PlansBloc(connection: bloc);
    final rightDock = RightDockCubit(connection: bloc);
    final layoutCubit = ShellLayoutCubit(storage: storage);

    debugMacOsDesktopChromeOverride = false;
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      debugMacOsDesktopChromeOverride = null;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
      bloc.close();
      board.close();
      detail.close();
      mainSession.close();
      gov.close();
      insights.close();
      plans.close();
      rightDock.close();
      layoutCubit.close();
    });

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<ConnectionBloc>.value(value: bloc),
          BlocProvider<TicketBoardCubit>.value(value: board),
          BlocProvider<TicketDetailBloc>.value(value: detail),
          BlocProvider<MainSessionBloc>.value(value: mainSession),
          BlocProvider<GovernanceBloc>.value(value: gov),
          BlocProvider<InsightsBloc>.value(value: insights),
          BlocProvider<PlansBloc>.value(value: plans),
          BlocProvider<RightDockCubit>.value(value: rightDock),
          BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: const [AppVisualTokens.light]),
          home: FTheme(
            data: systemCjkLightDesktopTheme,
            child: const Directionality(
              textDirection: TextDirection.rtl,
              child: LobeShellView(),
            ),
          ),
        ),
      ),
    );
    bloc.add(
      const ConnectionRequested(
        hubUrl: 'http://127.0.0.1:7788',
        token: 'tok-alice',
      ),
    );
    await tester.pumpAndSettle();
    layoutCubit.openInspector();
    await tester.pumpAndSettle();

    final leftHandle = find.byKey(const Key('shell.leftResizeHandle'));
    final rightHandle = find.byKey(const Key('shell.rightResizeHandle'));

    // In RTL, sidebar is on the right so ArrowLeft widens it.
    final leftFocus = tester.widget<Focus>(
      find
          .descendant(
            of: leftHandle,
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Focus &&
                  w.focusNode?.debugLabel == 'shell.leftResizeHandle',
            ),
          )
          .first,
    );
    leftFocus.focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(layoutCubit.state.leftSidebarWidth, closeTo(264.0, 0.5));

    // In RTL, right dock is on the left so ArrowRight widens it.
    final rightFocus = tester.widget<Focus>(
      find
          .descendant(
            of: rightHandle,
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Focus &&
                  w.focusNode?.debugLabel == 'shell.rightResizeHandle',
            ),
          )
          .first,
    );
    rightFocus.focusNode!.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(layoutCubit.state.rightInspectorWidth, closeTo(344.0, 0.5));
  });

  testWidgets(
    'Promoted 记忆 and 健康与用量 keep LeftSidebarPane visible, show live badges, and omit Settings chrome',
    (tester) async {
      final fake =
          FakeTransport(
              currentStatus: const HubStatus(
                code: 2,
                items: [
                  HubStatusItem(kind: 'warning', title: 'disk almost full'),
                  HubStatusItem(kind: 'error', title: 'worker timeout'),
                ],
              ),
            )
            ..currentMemories = const [
              MemoryEntryView(
                id: 11,
                horizon: 'short',
                scopeKind: 'global',
                trust: 'unverified',
                key: 'mem.pending.1',
                abstractText: '待确认记忆 1',
                promotionProposal: MemoryPromotionProposal(
                  targetScopeKind: 'global',
                  key: 'mem.pending.1',
                  abstractText: '待确认记忆 1',
                ),
              ),
              MemoryEntryView(
                id: 12,
                horizon: 'short',
                scopeKind: 'global',
                trust: 'unverified',
                key: 'mem.pending.2',
                abstractText: '待确认记忆 2',
                promotionProposal: MemoryPromotionProposal(
                  targetScopeKind: 'global',
                  key: 'mem.pending.2',
                  abstractText: '待确认记忆 2',
                ),
              ),
            ];

      final ctx = await _pumpConnectedShell(
        tester,
        size: const Size(1440, 900),
        fake: fake,
        macOsChrome: false,
      );

      // Sidebar group "运行与记忆" appears below "自动化".
      final autoGroup = find.text('自动化');
      final opsMemoryGroup = find.text('运行与记忆');
      expect(autoGroup, findsOneWidget);
      expect(opsMemoryGroup, findsOneWidget);
      expect(
        tester.getTopLeft(opsMemoryGroup).dy,
        greaterThan(tester.getTopLeft(autoGroup).dy),
      );

      // Live badges appear directly on 记忆 and 健康与用量 rows, not on settings button.
      final decisionsBadge = find.byKey(const Key('shell.nav.decisionsBadge'));
      final obsBadge = find.byKey(const Key('shell.nav.observabilityBadge'));
      expect(decisionsBadge, findsOneWidget);
      expect(
        find.descendant(of: decisionsBadge, matching: find.text('2')),
        findsOneWidget,
      );
      expect(obsBadge, findsOneWidget);
      expect(
        find.descendant(of: obsBadge, matching: find.text('2')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.railHealthAlertDot')), findsNothing);

      // Clicking 记忆 keeps LeftSidebarPane visible and shows clean header.
      await tester.tap(find.byKey(const Key('shell.nav.decisions')));
      await tester.pumpAndSettle();
      expect(ctx.layoutCubit.state.section, NavSection.decisions);
      expect(find.byKey(const Key('shell.leftSidebar')), findsOneWidget);
      expect(find.byKey(const Key('shell.decisionsStage')), findsOneWidget);
      expect(find.byKey(const Key('shell.settingsStage')), findsNothing);
      expect(find.text('返回对话'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('shell.centerStageHeader')),
          matching: find.textContaining('记忆 ('),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('设置 ·'), findsNothing);

      // Clicking 健康与用量 keeps LeftSidebarPane visible and shows clean header.
      await tester.tap(find.byKey(const Key('shell.nav.observability')));
      await tester.pumpAndSettle();
      expect(ctx.layoutCubit.state.section, NavSection.observability);
      expect(find.byKey(const Key('shell.leftSidebar')), findsOneWidget);
      expect(find.byKey(const Key('shell.observabilityStage')), findsOneWidget);
      expect(find.byKey(const Key('shell.settingsStage')), findsNothing);
      expect(find.text('返回对话'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const Key('shell.centerStageHeader')),
          matching: find.text('健康与用量'),
        ),
        findsOneWidget,
      );
      expect(find.text('设置 · 健康与用量'), findsNothing);
    },
  );

  testWidgets(
    'SettingsStage groups items into 3 sections, excludes promoted views, splits 连接与账号 / 本机服务与策略, and clarifies Hooks workspace defaults',
    (tester) async {
      final ctx = await _pumpConnectedShell(
        tester,
        size: const Size(1440, 900),
        macOsChrome: false,
      );

      await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell.settingsStage')), findsOneWidget);
      expect(find.text('返回对话'), findsOneWidget);

      // Three settings groups are rendered; promoted live views are excluded.
      expect(find.text('工作区'), findsOneWidget);
      expect(find.text('扩展与运行'), findsOneWidget);
      expect(find.text('应用与 Hub'), findsOneWidget);
      expect(find.byKey(const Key('shell.nav.decisions')), findsNothing);
      expect(find.byKey(const Key('shell.nav.observability')), findsNothing);

      // 连接与账号 (NavSection.general) contains account/Hub session actions only.
      await tester.tap(find.byKey(const Key('shell.nav.general')));
      await tester.pumpAndSettle();
      expect(ctx.layoutCubit.state.section, NavSection.general);
      expect(
        find.byKey(const Key('shell.generalSettingsStage')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.switchHubButton')), findsOneWidget);
      expect(find.byKey(const Key('shell.disconnectButton')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.settings.autoArchiveSelect')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.settings.confirmModeSelect')),
        findsNothing,
      );

      // 本机服务与策略 (NavSection.hubService) contains policy controls only.
      await tester.tap(find.byKey(const Key('shell.nav.hubService')));
      await tester.pumpAndSettle();
      expect(ctx.layoutCubit.state.section, NavSection.hubService);
      expect(
        find.byKey(const Key('shell.hubServiceSettingsStage')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.settings.autoArchiveSelect')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.settings.confirmModeSelect')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.switchHubButton')), findsNothing);
      expect(find.byKey(const Key('shell.disconnectButton')), findsNothing);

      // HooksStage clarifies workspace default rules.
      await tester.tap(find.byKey(const Key('shell.nav.hooks')));
      await tester.pumpAndSettle();
      expect(find.textContaining('工作区默认'), findsOneWidget);

      // Compact SettingsStage pill strip also excludes 记忆 and 健康与用量.
      tester.view.physicalSize = const Size(520, 844);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.nav.decisions')), findsNothing);
      expect(find.byKey(const Key('shell.nav.observability')), findsNothing);
      expect(find.byKey(const Key('shell.nav.general')), findsOneWidget);
      expect(find.byKey(const Key('shell.nav.hubService')), findsOneWidget);
    },
  );

  testWidgets(
    'macOS sidebar shortcut hints stay hidden until Cmd is held, align flush right, hide on blur, and remain in folded tooltip',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      try {
        final fake = FakeTransport()
          ..currentPlans = _makePlans(1)
          ..currentCronJobs = const [CronJobView(job: 'nightly')];
        await _pumpConnectedShell(
          tester,
          size: const Size(1440, 900),
          fake: fake,
          macOsChrome: true,
        );

        for (var i = 1; i <= 5; i++) {
          expect(find.text('⌘$i'), findsNothing);
        }

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
        for (var i = 1; i <= 5; i++) {
          expect(find.text('⌘$i'), findsOneWidget);
        }

        final routerTileRect = tester.getRect(
          find.byKey(const Key('shell.routerEntryTile')),
        );
        final workTileRect = tester.getRect(
          find.byKey(const Key('shell.nav.work')),
        );
        final expandToggleRect = tester.getRect(
          find.byKey(const Key('shell.nav.plans.expandToggle')),
        );
        final cmd1Rect = tester.getRect(find.text('⌘1'));
        final cmd2Rect = tester.getRect(find.text('⌘2'));
        final cmd3Rect = tester.getRect(find.text('⌘3'));
        final cmd4Rect = tester.getRect(find.text('⌘4'));
        final cmd5Rect = tester.getRect(find.text('⌘5'));

        expect(cmd1Rect.right, closeTo(routerTileRect.right - 10, 1.0));
        expect(cmd3Rect.right, closeTo(cmd1Rect.right, 1.0));
        expect(cmd4Rect.right, closeTo(cmd1Rect.right, 1.0));
        expect(cmd5Rect.right, closeTo(cmd1Rect.right, 1.0));
        expect(cmd2Rect.right, closeTo(workTileRect.right - 34, 1.0));
        expect(cmd2Rect.right, lessThanOrEqualTo(expandToggleRect.left + 1.0));

        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
        for (var i = 1; i <= 5; i++) {
          expect(find.text('⌘$i'), findsNothing);
        }

        // Blur / lifecycle auto-hide prevents stuck hints after Cmd+Tab.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
        expect(find.text('⌘1'), findsOneWidget);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(find.text('⌘1'), findsNothing);

        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(find.text('⌘1'), findsNothing);

        // Folded icon-rail tooltip still carries ⌘1 even without holding Cmd.
        await tester.tap(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );
        await tester.pumpAndSettle();
        final tooltipFinder = find.ancestor(
          of: find.byKey(const Key('shell.routerEntryTile')),
          matching: find.byType(AppTooltip),
        );
        final tooltip = tester.widget<AppTooltip>(tooltipFinder.first);
        expect(tooltip.message, contains('⌘1'));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'non-macOS sidebar shortcut hints require Ctrl (not Meta) and fit flush right at 1.35x text scale without overflow',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      try {
        final fake = FakeTransport()
          ..currentPlans = _makePlans(1)
          ..currentCronJobs = const [CronJobView(job: 'nightly')];
        await _pumpConnectedShell(
          tester,
          size: const Size(1440, 900),
          fake: fake,
          macOsChrome: false,
          textScaleFactor: 1.35,
        );

        expect(find.text('Ctrl+1'), findsNothing);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();
        expect(find.text('Ctrl+1'), findsNothing);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        for (var i = 1; i <= 5; i++) {
          expect(find.text('Ctrl+$i'), findsOneWidget);
        }

        final routerTileRect = tester.getRect(
          find.byKey(const Key('shell.routerEntryTile')),
        );
        final ctrl1Rect = tester.getRect(find.text('Ctrl+1'));
        expect(ctrl1Rect.right, closeTo(routerTileRect.right - 10, 1.0));
        expect(tester.takeException(), isNull);

        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        for (var i = 1; i <= 5; i++) {
          expect(find.text('Ctrl+$i'), findsNothing);
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'hovering a left-rail row never dips darker than its resting fill mid-transition',
    (tester) async {
      final ctx = await _pumpConnectedShell(
        tester,
        size: const Size(1440, 900),
        macOsChrome: false,
      );

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);

      // Every left-rail hover surface: the main nav rows and the Settings
      // navigation (desktop column plus its compact pill strip).
      var highlighted = 0;
      for (final key in const [
        'shell.nav.cron',
        'shell.routerEntryTile',
        'shell.nav.work',
      ]) {
        highlighted += await _expectHoverNeverDipsDarker(tester, mouse, key);
      }

      await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.settingsStage')), findsOneWidget);
      for (final key in const ['shell.nav.projects', 'shell.nav.executors']) {
        highlighted += await _expectHoverNeverDipsDarker(tester, mouse, key);
      }

      // Compact width swaps the settings column for the horizontal pill strip.
      tester.view.physicalSize = const Size(520, 844);
      await tester.pumpAndSettle();
      expect(ctx.layoutCubit.state.section, NavSection.projects);
      highlighted += await _expectHoverNeverDipsDarker(
        tester,
        mouse,
        'shell.nav.fleet',
      );

      expect(
        highlighted,
        greaterThan(0),
        reason: 'no probed row actually highlighted on hover',
      );
    },
  );
}

/// Moves the mouse onto the row at [rowKey] and samples its whole fill
/// transition: every frame must stay between the resting and hover fills. A
/// `Colors.transparent` resting fill lerps through transparent black, so it
/// flashes darker than the hover fill before settling. Returns `1` when the row
/// actually changed fill on hover (an already-selected row keeps `active`).
Future<int> _expectHoverNeverDipsDarker(
  WidgetTester tester,
  TestGesture mouse,
  String rowKey,
) async {
  final row = find.byKey(Key(rowKey));
  expect(row, findsOneWidget, reason: '$rowKey is not on screen');

  await mouse.moveTo(tester.getCenter(row));
  await tester.pump();
  final restingLuma = _rowFillLuma(tester, row);

  final samples = <double>[];
  for (var ms = 0; ms < 140; ms += 7) {
    await tester.pump(const Duration(milliseconds: 7));
    samples.add(_rowFillLuma(tester, row));
  }
  await tester.pumpAndSettle();

  final hoverLuma = _rowFillLuma(tester, row);
  final darkest = hoverLuma < restingLuma ? hoverLuma : restingLuma;
  final lightest = hoverLuma < restingLuma ? restingLuma : hoverLuma;
  expect(
    hoverLuma,
    lessThanOrEqualTo(restingLuma + 0.5),
    reason: '$rowKey got lighter on hover',
  );
  for (var i = 0; i < samples.length; i++) {
    expect(
      samples[i],
      greaterThanOrEqualTo(darkest - 0.5),
      reason: '$rowKey fill dipped darker than hover at ${i * 7}ms',
    );
    expect(
      samples[i],
      lessThanOrEqualTo(lightest + 0.5),
      reason: '$rowKey fill overshot resting at ${i * 7}ms',
    );
  }

  await mouse.moveTo(Offset.zero);
  await tester.pumpAndSettle();
  return hoverLuma < restingLuma - 0.5 ? 1 : 0;
}

/// Luminance of the row's own animated background fill.
double _rowFillLuma(WidgetTester tester, Finder row) {
  final decoration = tester
      .widgetList<Container>(
        find.descendant(of: row, matching: find.byType(Container)),
      )
      .map((container) => container.decoration)
      .whereType<BoxDecoration>()
      .firstWhere((box) => box.color != null);
  final color = decoration.color!;
  return (0.2126 * color.r + 0.7152 * color.g + 0.0722 * color.b) *
          255 *
          color.a +
      255 * (1 - color.a);
}
