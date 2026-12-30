import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/macos_window_chrome.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';

import 'support/fake_transport.dart';

Future<
  ({ConnectionBloc bloc, ShellLayoutCubit layoutCubit, FakeTransport fake})
>
_pumpConnectedShell(
  WidgetTester tester, {
  required Size size,
  FakeTransport? fake,
  bool darkMode = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final storage = ConnectionStorage(prefs);
  final transport = fake ?? FakeTransport();
  final bloc = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => transport,
    storage: storage,
  );
  final layoutCubit = ShellLayoutCubit(storage: storage);
  layoutCubit.setThemeOverride(darkMode);

  debugMacOsDesktopChromeOverride = false;
  tester.view.physicalSize = size;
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

void main() {
  group('ShellViewportLayout & WindowSizeClass 600px breakpoint contract', () {
    test('WindowSizeClass.fromWidth aligns with DESIGN.md 600px and 1024px thresholds', () {
      expect(WindowSizeClass.fromWidth(360), WindowSizeClass.compact);
      expect(WindowSizeClass.fromWidth(599), WindowSizeClass.compact);
      expect(WindowSizeClass.fromWidth(600), WindowSizeClass.medium);
      expect(WindowSizeClass.fromWidth(648), WindowSizeClass.medium);
      expect(WindowSizeClass.fromWidth(649), WindowSizeClass.medium);
      expect(WindowSizeClass.fromWidth(768), WindowSizeClass.medium);
      expect(WindowSizeClass.fromWidth(800), WindowSizeClass.medium);
      expect(WindowSizeClass.fromWidth(1023), WindowSizeClass.medium);
      expect(WindowSizeClass.fromWidth(1024), WindowSizeClass.expanded);
    });

    test('ShellViewportLayout.resolve opens overlay sidebar at 600..648px and inline 248px sidebar at 649..1023px', () {
      expect(ShellLayoutState.minCenterStageWidth, 400.0);
      expect(ShellLayoutState.mediumLeftSidebarWidth, 248.0);

      const defaultState = ShellLayoutState();
      const expandedOverride = ShellLayoutState(
        leftSidebarManualOverrideOpen: true,
      );

      // 600px & 648px: auto-folded by default, overlay when expanded.
      for (final width in [600.0, 648.0]) {
        final folded = ShellViewportLayout.resolve(
          layout: defaultState,
          maxWidth: width,
          showLeftList: true,
        );
        expect(folded.sizeClass, WindowSizeClass.medium);
        expect(folded.sidebarOpen, isFalse);
        expect(folded.sidebarAsOverlay, isFalse);
        expect(folded.sidebarAutoFolded, isTrue);
        expect(folded.sidebarWidth, ShellLayoutState.foldedLeftSidebarWidth);

        final overlay = ShellViewportLayout.resolve(
          layout: expandedOverride,
          maxWidth: width,
          showLeftList: true,
        );
        expect(overlay.sizeClass, WindowSizeClass.medium);
        expect(overlay.sidebarOpen, isFalse);
        expect(overlay.sidebarAsOverlay, isTrue);
        expect(overlay.sidebarAutoFolded, isFalse);
        expect(overlay.sidebarWidth, ShellLayoutState.foldedLeftSidebarWidth);
        expect(
          overlay.centerWidth,
          greaterThanOrEqualTo(ShellLayoutState.minCenterStageWidth),
        );
      }

      // 649px, 768px, 800px, 1023px: inline 248px sidebar with >= 400px center stage.
      for (final width in [649.0, 768.0, 800.0, 1023.0]) {
        final inline = ShellViewportLayout.resolve(
          layout: expandedOverride,
          maxWidth: width,
          showLeftList: true,
        );
        expect(inline.sizeClass, WindowSizeClass.medium);
        expect(inline.sidebarOpen, isTrue);
        expect(inline.sidebarAsOverlay, isFalse);
        expect(inline.sidebarAutoFolded, isFalse);
        expect(inline.sidebarWidth, 248.0);
        expect(inline.centerWidth, closeTo(width - 249.0, 0.01));
        expect(inline.centerWidth, greaterThanOrEqualTo(400.0));
      }

      // 1024px: expanded layout.
      final desktop = ShellViewportLayout.resolve(
        layout: defaultState,
        maxWidth: 1024.0,
        showLeftList: true,
      );
      expect(desktop.sizeClass, WindowSizeClass.expanded);
      expect(desktop.sidebarOpen, isTrue);
      expect(desktop.sidebarAsOverlay, isFalse);
    });
  });

  group('Medium & Expanded sidebar expansion across 600px–1024px', () {
    for (final width in [600.0, 648.0]) {
      testWidgets(
        '${width.toInt()}px: clicking expand opens 248px overlay sidebar drawer and Escape/scrim closes it',
        (tester) async {
          await _pumpConnectedShell(tester, size: Size(width, 840));

          expect(find.byKey(const Key('shell.mediumLayout')), findsOneWidget);
          expect(
            find.byKey(const Key('shell.mediumSidebarOverlay')),
            findsNothing,
          );
          expect(
            tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
            closeTo(ShellLayoutState.foldedLeftSidebarWidth, 0.5),
          );

          await tester.tap(
            find.byKey(const Key('shell.toggleLeftSidebarButton')),
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('shell.mediumSidebarOverlay')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('shell.mediumSidebarScrim')),
            findsOneWidget,
          );
          expect(
            tester
                .getRect(find.byKey(const Key('shell.mediumSidebarOverlay')))
                .width,
            closeTo(248.0, 0.5),
          );
          expect(
            tester.getRect(find.byKey(const Key('shell.centerStage'))).width,
            greaterThanOrEqualTo(400.0),
          );

          // Escape dismisses overlay sidebar back to 68px rail.
          await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.mediumSidebarOverlay')),
            findsNothing,
          );
          expect(
            tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
            closeTo(ShellLayoutState.foldedLeftSidebarWidth, 0.5),
          );

          // Reopen and dismiss via scrim tap (preserving leftSidebarOpen preference).
          await tester.tap(
            find.byKey(const Key('shell.toggleLeftSidebarButton')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.mediumSidebarOverlay')),
            findsOneWidget,
          );
          final scrimRect = tester.getRect(
            find.byKey(const Key('shell.mediumSidebarScrim')),
          );
          await tester.tapAt(Offset(scrimRect.right - 16, scrimRect.center.dy));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.mediumSidebarOverlay')),
            findsNothing,
          );

          // Reopen and dismiss via toggle button inside overlay.
          await tester.tap(
            find.byKey(const Key('shell.toggleLeftSidebarButton')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.mediumSidebarOverlay')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('shell.toggleLeftSidebarButton')),
          );
          await tester.pumpAndSettle();
          await tester.pump(const Duration(milliseconds: 600));
          expect(
            find.byKey(const Key('shell.mediumSidebarOverlay')),
            findsNothing,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      '600–648px overlay: collapse button and Cmd/Ctrl+\\ both persist leftSidebarOpen=false when widening to 1024px',
      (tester) async {
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(648, 840),
        );

        // Start from explicitly closed leftSidebarOpen state.
        ctx.layoutCubit.toggleLeftSidebar(currentlyVisuallyOpen: true);
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.leftSidebarOpen, isFalse);

        // 1. Expand via toggle button -> collapse via toggle button -> widen to 1024px.
        await tester.tap(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mediumSidebarOverlay')),
          findsOneWidget,
        );
        expect(ctx.layoutCubit.state.leftSidebarOpen, isTrue);

        await tester.tap(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mediumSidebarOverlay')),
          findsNothing,
        );
        expect(ctx.layoutCubit.state.leftSidebarOpen, isFalse);

        tester.view.physicalSize = const Size(1024, 840);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.expandedLayout')), findsOneWidget);
        expect(ctx.layoutCubit.state.leftSidebarOpen, isFalse);
        expect(
          tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
          closeTo(ShellLayoutState.foldedLeftSidebarWidth, 0.5),
        );

        // 2. Return to 648px, open and collapse via Cmd/Ctrl+\, then widen to 1024px.
        tester.view.physicalSize = const Size(648, 840);
        await tester.pumpAndSettle();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mediumSidebarOverlay')),
          findsOneWidget,
        );
        expect(ctx.layoutCubit.state.leftSidebarOpen, isTrue);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mediumSidebarOverlay')),
          findsNothing,
        );
        expect(ctx.layoutCubit.state.leftSidebarOpen, isFalse);

        tester.view.physicalSize = const Size(1024, 840);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byKey(const Key('shell.expandedLayout')), findsOneWidget);
        expect(ctx.layoutCubit.state.leftSidebarOpen, isFalse);
        expect(
          tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
          closeTo(ShellLayoutState.foldedLeftSidebarWidth, 0.5),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'Crossing 649px -> 648px mid-sidebar-animation resets animating state so resize handle remains visible at 1024px',
      (tester) async {
        await _pumpConnectedShell(tester, size: const Size(649, 840));

        // Trigger the 580ms inline DividedSidebarSlot expand animation at 649px.
        await tester.tap(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 120));

        // Cross into 648px mid-animation, unmounting DividedSidebarSlot for the overlay placeholder.
        tester.view.physicalSize = const Size(648, 840);
        await tester.pump();
        await tester.pump();
        expect(
          find.byKey(const Key('shell.mediumSidebarOverlay')),
          findsOneWidget,
        );

        // Widen to 1024px expanded layout: _sidebarAnimating must be false so resize handle renders.
        tester.view.physicalSize = const Size(1024, 840);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(milliseconds: 600));
        expect(find.byKey(const Key('shell.expandedLayout')), findsOneWidget);
        expect(find.byKey(const Key('shell.leftResizeHandle')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    for (final width in [650.0, 768.0, 800.0]) {
      testWidgets(
        '${width.toInt()}px: clicking expand opens 248px inline sidebar beside center stage',
        (tester) async {
          await _pumpConnectedShell(tester, size: Size(width, 840));

          expect(find.byKey(const Key('shell.mediumLayout')), findsOneWidget);
          expect(
            tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
            closeTo(ShellLayoutState.foldedLeftSidebarWidth, 0.5),
          );

          await tester.tap(
            find.byKey(const Key('shell.toggleLeftSidebarButton')),
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('shell.mediumSidebarOverlay')),
            findsNothing,
          );
          expect(
            find.byKey(const Key('shell.mediumSidebarScrim')),
            findsNothing,
          );
          expect(
            tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
            closeTo(248.0, 0.5),
          );
          expect(
            tester.getRect(find.byKey(const Key('shell.centerStage'))).width,
            greaterThanOrEqualTo(400.0),
          );
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('1024px: renders expanded layout with open sidebar', (
      tester,
    ) async {
      await _pumpConnectedShell(tester, size: const Size(1024, 840));

      expect(find.byKey(const Key('shell.expandedLayout')), findsOneWidget);
      expect(
        tester.getRect(find.byKey(const Key('shell.leftSidebar'))).width,
        closeTo(ShellLayoutState.defaultLeftSidebarWidth, 0.5),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('Compact 5-tab bottom navigation at 360px and 390px', () {
    for (final width in [360.0, 390.0]) {
      testWidgets(
        '${width.toInt()}px: renders 5 tabs, highlights every NavSection, opens drawer on 更多, and uses AppVisualTokens danger badge',
        (tester) async {
          final ctx = await _pumpConnectedShell(
            tester,
            size: Size(width, 844),
            darkMode: false,
          );

          expect(find.byKey(const Key('shell.compactLayout')), findsOneWidget);
          final navFinder = find.byKey(const Key('shell.bottomNavigationBar'));
          expect(navFinder, findsOneWidget);

          final bar = tester.widget<FBottomNavigationBar>(navFinder);
          expect(bar.children.length, 5);
          expect(bar.index, 0);

          for (final label in ['对话', '工作', '定时任务', '记忆', '更多']) {
            expect(
              find.descendant(of: navFinder, matching: find.text(label)),
              findsOneWidget,
            );
          }

          // Workbench danger badge uses semantic AppVisualTokens colors.
          final badgeFinder = find.descendant(
            of: navFinder,
            matching: find.byKey(const Key('shell.nav.workbenchBadge')),
          );
          expect(badgeFinder, findsOneWidget);
          final badgeContainer = tester.widget<Container>(badgeFinder);
          final decoration = badgeContainer.decoration! as BoxDecoration;
          expect(decoration.color, AppVisualTokens.light.dangerBadgeBg);
          final badgeText = tester.widget<Text>(
            find.descendant(of: badgeFinder, matching: find.byType(Text)),
          );
          expect(badgeText.style?.color, AppVisualTokens.light.dangerBadgeFg);

          // Direct navigation for Work (1), Cron (2), Decisions (3).
          await tester.tap(
            find.descendant(of: navFinder, matching: find.text('工作')),
          );
          await tester.pumpAndSettle();
          expect(ctx.layoutCubit.state.section, NavSection.work);
          expect(tester.widget<FBottomNavigationBar>(navFinder).index, 1);

          await tester.tap(
            find.descendant(of: navFinder, matching: find.text('定时任务')),
          );
          await tester.pumpAndSettle();
          expect(ctx.layoutCubit.state.section, NavSection.cron);
          expect(tester.widget<FBottomNavigationBar>(navFinder).index, 2);

          await tester.tap(
            find.descendant(of: navFinder, matching: find.text('记忆')),
          );
          await tester.pumpAndSettle();
          expect(ctx.layoutCubit.state.section, NavSection.decisions);
          expect(tester.widget<FBottomNavigationBar>(navFinder).index, 3);

          // Tapping 更多 opens the mobile drawer.
          await tester.tap(
            find.descendant(of: navFinder, matching: find.text('更多')),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('shell.mobileDrawer')), findsOneWidget);

          // Selecting 健康与用量 highlights 更多 (index 4).
          await tester.tap(find.byKey(const Key('shell.nav.observability')));
          await tester.pumpAndSettle();
          expect(ctx.layoutCubit.state.section, NavSection.observability);
          expect(tester.widget<FBottomNavigationBar>(navFinder).index, 4);

          // Tapping 更多 while already on index 4 STILL opens the mobile drawer.
          await tester.tap(
            find.descendant(of: navFinder, matching: find.text('更多')),
          );
          await tester.pumpAndSettle();
          expect(find.byKey(const Key('shell.mobileDrawer')), findsOneWidget);

          // Selecting 设置 highlights 更多 (index 4).
          await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
          await tester.pumpAndSettle();
          expect(ctx.layoutCubit.state.section.isSettings, isTrue);
          expect(tester.widget<FBottomNavigationBar>(navFinder).index, 4);

          // Verify every single NavSection maps to a valid 0..4 index.
          for (final section in NavSection.values) {
            ctx.layoutCubit.selectSection(section);
            await tester.pump();
            final idx = tester.widget<FBottomNavigationBar>(navFinder).index;
            expect(idx, inInclusiveRange(0, 4));
            if (section == NavSection.observability || section.isSettings) {
              expect(idx, 4);
            }
          }

          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      '360px with 2.0x text scale: 5-tab compact nav renders without overflow',
      (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2.0;
        addTearDown(
          () => tester.platformDispatcher.clearTextScaleFactorTestValue(),
        );

        await _pumpConnectedShell(tester, size: const Size(360, 844));

        expect(find.byKey(const Key('shell.compactLayout')), findsOneWidget);
        final navFinder = find.byKey(const Key('shell.bottomNavigationBar'));
        expect(navFinder, findsOneWidget);
        final bar = tester.widget<FBottomNavigationBar>(navFinder);
        expect(bar.children.length, 5);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('SettingsStage responsive stacking & badge wrapping on 360px/390px/600px', () {
    for (final width in [360.0, 390.0]) {
      testWidgets(
        '${width.toInt()}px: all 4 affected SettingsStage subviews stack controls and wrap badges without overflow',
        (tester) async {
          final fake = FakeTransport()
            ..user = const HubUser(
              login: 'alice_long_engineering_username',
              admin: true,
            );
          final ctx = await _pumpConnectedShell(
            tester,
            size: Size(width, 844),
            fake: fake,
          );

          // 1. Appearance: SegmentedPillControl stacks below label.
          ctx.layoutCubit.openSettings(NavSection.appearance);
          await tester.pumpAndSettle();
          final themeLabelRect = tester.getRect(find.text('界面配色方案'));
          final themeControlRect = tester.getRect(
            find.byKey(const Key('shell.theme.system')),
          );
          expect(themeControlRect.top, greaterThan(themeLabelRect.bottom));
          expect(tester.takeException(), isNull);

          // 2. Notifications: sendTestNotificationButton stacks below label.
          ctx.layoutCubit.openSettings(NavSection.notifications);
          await tester.pumpAndSettle();
          final notifLabelRect = tester.getRect(find.text('验证通知投递'));
          final notifBtnRect = tester.getRect(
            find.byKey(const Key('shell.settings.sendTestNotificationButton')),
          );
          expect(notifBtnRect.top, greaterThan(notifLabelRect.bottom));
          expect(tester.takeException(), isNull);

          // 3. Account & Connection: identity header uses Wrap(6px spacing) without overflow.
          ctx.layoutCubit.openSettings(NavSection.general);
          await tester.pumpAndSettle();
          final accountWrap = find.ancestor(
            of: find.text('alice_long_engineering_username'),
            matching: find.byType(Wrap),
          );
          expect(accountWrap, findsOneWidget);
          final wrapWidget = tester.widget<Wrap>(accountWrap);
          expect(wrapWidget.spacing, 6.0);
          expect(wrapWidget.runSpacing, 6.0);
          expect(tester.takeException(), isNull);

          // 4. Hub Service: autoArchiveSelect & confirmModeSelect stack below labels.
          ctx.layoutCubit.openSettings(NavSection.hubService);
          await tester.pumpAndSettle();
          final archiveLabelRect = tester.getRect(find.text('已结束工单自动归档'));
          final archiveSelectRect = tester.getRect(
            find.byKey(const Key('shell.settings.autoArchiveSelect')),
          );
          expect(archiveSelectRect.top, greaterThan(archiveLabelRect.bottom));

          final confirmLabelRect = tester.getRect(find.text('对话配置变更确认模式'));
          final confirmSelectRect = tester.getRect(
            find.byKey(const Key('shell.settings.confirmModeSelect')),
          );
          expect(confirmSelectRect.top, greaterThan(confirmLabelRect.bottom));
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets(
      '600px: all 4 SettingsStage subviews render in medium layout without overflow',
      (tester) async {
        final fake = FakeTransport()
          ..user = const HubUser(
            login: 'alice_long_engineering_username',
            admin: true,
          );
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(600, 840),
          fake: fake,
        );

        expect(find.byKey(const Key('shell.mediumLayout')), findsOneWidget);

        for (final section in const [
          NavSection.appearance,
          NavSection.notifications,
          NavSection.general,
          NavSection.hubService,
        ]) {
          ctx.layoutCubit.openSettings(section);
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: 'No RenderFlex overflow expected on $section at 600px',
          );
        }
      },
    );
  });

  group('400px center-stage overflow audit', () {
    testWidgets(
      'All 6 center-stage views render cleanly at 400px center width (649px viewport with 248px inline sidebar)',
      (tester) async {
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(649, 840),
        );

        // Open inline 248px sidebar so center stage is exactly 400px wide.
        await tester.tap(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );
        await tester.pumpAndSettle();
        expect(
          tester.getRect(find.byKey(const Key('shell.centerStage'))).width,
          closeTo(400.0, 0.5),
        );

        final sections = <NavSection>[
          NavSection.workbench,
          NavSection.work,
          NavSection.cron,
          NavSection.decisions,
          NavSection.observability,
          NavSection.appearance,
          NavSection.notifications,
          NavSection.general,
          NavSection.hubService,
        ];

        for (final section in sections) {
          ctx.layoutCubit.selectSection(section);
          await tester.pumpAndSettle();
          if (primaryNavSections.contains(section)) {
            // Re-open inline sidebar (selectSection clears manual override) to verify 400px center width.
            await tester.tap(
              find.byKey(const Key('shell.toggleLeftSidebarButton')),
            );
            await tester.pumpAndSettle();
            expect(
              tester.getRect(find.byKey(const Key('shell.centerStage'))).width,
              closeTo(400.0, 0.5),
              reason: 'Center width should be 400px on $section',
            );
          }
          expect(
            tester.takeException(),
            isNull,
            reason: 'No RenderFlex overflow expected on $section at 400px',
          );
        }
      },
    );
  });
}
