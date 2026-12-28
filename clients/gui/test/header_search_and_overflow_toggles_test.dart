import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/app_tooltip.dart';
import 'package:superagent_gui/core/widgets/status_indicators.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/center_stage_header.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';

import 'support/fake_transport.dart';

Future<
  ({ConnectionBloc bloc, ShellLayoutCubit layoutCubit, FakeTransport fake})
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
  final layoutCubit = ShellLayoutCubit(storage: storage);
  layoutCubit.setThemeOverride(false);

  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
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

Future<ShellLayoutCubit> _pumpStandaloneHeader(
  WidgetTester tester, {
  required double width,
  required WindowSizeClass sizeClass,
  NavSection section = NavSection.workbench,
  bool needsAttentionOnly = false,
  bool quietMode = true,
  List<TicketSummary> tickets = const [],
  VoidCallback? onOpenQuickSearch,
}) async {
  final layoutCubit = ShellLayoutCubit();
  layoutCubit.selectSection(section);
  layoutCubit.setMainSessionNeedsAttentionOnly(needsAttentionOnly);
  layoutCubit.setMainSessionQuietMode(quietMode);
  addTearDown(layoutCubit.close);

  await tester.binding.setSurfaceSize(Size(width, 400));
  addTearDown(() => tester.binding.setSurfaceSize(null));

  await tester.pumpWidget(
    BlocProvider<ShellLayoutCubit>.value(
      value: layoutCubit,
      child: MaterialApp(
        theme: ThemeData(
          brightness: Brightness.light,
          extensions: const [AppVisualTokens.light],
        ),
        home: FTheme(
          data: FTheme.neutral.light.desktop,
          child: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: SizedBox(
                width: width,
                child: BlocBuilder<ShellLayoutCubit, ShellLayoutState>(
                  builder: (context, layout) => CenterStageHeader(
                    layout: layout,
                    conn: const HubConnectionState(),
                    gov: const GovernanceState(),
                    insights: const InsightsState(),
                    board: TicketBoardState(tickets: tickets),
                    sizeClass: sizeClass,
                    onOpenQuickSearch: onOpenQuickSearch,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return layoutCubit;
}

void main() {
  group('CenterStageHeader search button & platform shortcut hint', () {
    testWidgets(
      'displays ⌘K hint on macOS and Ctrl+K hint on non-macOS platforms',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;

          var taps = 0;
          await _pumpStandaloneHeader(
            tester,
            width: 900,
            sizeClass: WindowSizeClass.expanded,
            onOpenQuickSearch: () => taps++,
          );

          final searchBtn = find.byKey(
            const Key('shell.header.quickSearchButton'),
          );
          expect(searchBtn, findsOneWidget);
          final macTooltip = tester.widget<AppTooltip>(
            find
                .ancestor(of: searchBtn, matching: find.byType(AppTooltip))
                .first,
          );
          expect(macTooltip.message, contains('⌘K'));
          expect(macTooltip.excludeFromSemantics, isTrue);
          expect(tester.getSemantics(searchBtn).label, contains('⌘K'));

          await tester.tap(searchBtn);
          await tester.pump();
          expect(taps, 1);

          debugDefaultTargetPlatformOverride = TargetPlatform.linux;
          await _pumpStandaloneHeader(
            tester,
            width: 900,
            sizeClass: WindowSizeClass.expanded,
            onOpenQuickSearch: () => taps++,
          );

          final linuxTooltip = tester.widget<AppTooltip>(
            find
                .ancestor(of: searchBtn, matching: find.byType(AppTooltip))
                .first,
          );
          expect(linuxTooltip.message, contains('Ctrl+K'));
          expect(linuxTooltip.excludeFromSemantics, isTrue);
          expect(tester.getSemantics(searchBtn).label, contains('Ctrl+K'));
        } finally {
          debugDefaultTargetPlatformOverride = null;
          handle.dispose();
        }
      },
    );

    testWidgets(
      'compact viewport search button opens QuickSearchOverlay across all sections with 44x44 touch targets and single-row header',
      (tester) async {
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(375, 812),
        );

        final headerRect = tester.getRect(
          find.byKey(const Key('shell.centerStageHeader')),
        );
        // 52px headerHeight (+ optional 1px bottom hairline).
        expect(
          headerRect.height,
          lessThanOrEqualTo(AppVisualTokens.headerHeight + 1),
        );

        final searchBtn = find.byKey(
          const Key('shell.header.quickSearchButton'),
        );
        final overflowBtn = find.byKey(const Key('shell.compactOverflowMenu'));
        expect(searchBtn, findsOneWidget);
        expect(overflowBtn, findsOneWidget);
        expect(tester.getSize(searchBtn).width, greaterThanOrEqualTo(44));
        expect(tester.getSize(searchBtn).height, greaterThanOrEqualTo(44));
        expect(tester.getSize(overflowBtn).width, greaterThanOrEqualTo(44));
        expect(tester.getSize(overflowBtn).height, greaterThanOrEqualTo(44));

        // 1) Workbench section
        await tester.tap(searchBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );

        // 2) Work section
        ctx.layoutCubit.selectSection(NavSection.work);
        await tester.pumpAndSettle();
        await tester.tap(searchBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );

        // 3) Settings section
        ctx.layoutCubit.openSettings(NavSection.general);
        await tester.pumpAndSettle();
        await tester.tap(searchBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );

        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'medium and expanded search button opens QuickSearchOverlay and keyboard shortcuts still restore focus on dismiss',
      (tester) async {
        await _pumpConnectedShell(tester, size: const Size(1280, 800));

        // Click search button on expanded viewport.
        final searchBtn = find.byKey(
          const Key('shell.header.quickSearchButton'),
        );
        expect(searchBtn, findsOneWidget);
        await tester.tap(searchBtn);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );

        // Existing Cmd+K / Ctrl+K shortcuts still open QuickSearchOverlay and
        // restore focus to the composer on Escape.
        final composerEditable = find.descendant(
          of: find.byKey(const Key('shell.composerField')),
          matching: find.byType(EditableText),
        );
        await tester.tap(composerEditable);
        await tester.pumpAndSettle();
        expect(
          tester.widget<EditableText>(composerEditable).focusNode.hasFocus,
          isTrue,
        );

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );
        expect(
          tester.widget<EditableText>(composerEditable).focusNode.hasFocus,
          isTrue,
        );
      },
    );
  });

  group('Compact overflow menu session toggles', () {
    testWidgets(
      'exposes stateful attention filter and quiet mode toggles in workbench and hides them in other sections',
      (tester) async {
        final layoutCubit = await _pumpStandaloneHeader(
          tester,
          width: 320,
          sizeClass: WindowSizeClass.compact,
          section: NavSection.workbench,
          needsAttentionOnly: false,
          quietMode: true,
          tickets: const [
            TicketSummary(
              id: 'T-1',
              shortName: 't-1',
              title: 'Needs person',
              phase: TicketPhase.personAnswer,
            ),
          ],
          onOpenQuickSearch: () {},
        );

        // No layout overflow even at 320px with needsPersonPill + search + overflow.
        expect(tester.takeException(), isNull);
        expect(
          tester
              .getRect(find.byKey(const Key('shell.centerStageHeader')))
              .height,
          AppVisualTokens.headerHeight,
        );

        // Quiet mode is enabled by default, so active dot is visible.
        expect(
          find.byKey(const Key('shell.header.overflowActiveDot')),
          findsOneWidget,
        );

        // Open compact overflow menu and toggle attention filter ON.
        await tester.tap(find.byKey(const Key('shell.compactOverflowMenu')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.overflow.filterNeedsAttention')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.overflow.quietMode')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.overflow.filterNeedsAttention')),
        );
        await tester.pumpAndSettle();
        expect(layoutCubit.state.mainSessionNeedsAttentionOnly, isTrue);

        // Open menu again and toggle quiet mode OFF, then filter OFF.
        await tester.tap(find.byKey(const Key('shell.compactOverflowMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.overflow.quietMode')));
        await tester.pumpAndSettle();
        expect(layoutCubit.state.mainSessionQuietMode, isFalse);
        // Attention filter is still ON, so active dot stays visible.
        expect(
          find.byKey(const Key('shell.header.overflowActiveDot')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.compactOverflowMenu')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.overflow.filterNeedsAttention')),
        );
        await tester.pumpAndSettle();
        expect(layoutCubit.state.mainSessionNeedsAttentionOnly, isFalse);
        // Both toggles OFF -> active dot disappears.
        expect(
          find.byKey(const Key('shell.header.overflowActiveDot')),
          findsNothing,
        );

        // Switch to Work section: session toggles and active dot are omitted.
        layoutCubit.setMainSessionNeedsAttentionOnly(true);
        layoutCubit.selectSection(NavSection.work);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.header.overflowActiveDot')),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('shell.compactOverflowMenu')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.overflow.filterNeedsAttention')),
          findsNothing,
        );
        expect(find.byKey(const Key('shell.overflow.quietMode')), findsNothing);
      },
    );
  });

  group('Non-compact contextual overflow menu fallback', () {
    testWidgets(
      'hides contextual overflow when both inline toggles fit, shows only quiet toggle at 210<=middleWidth<285, and shows both when middleWidth<210',
      (tester) async {
        // 1) Wide header: both inline toggles visible, no contextual overflow menu.
        final layoutCubit = await _pumpStandaloneHeader(
          tester,
          width: 720,
          sizeClass: WindowSizeClass.expanded,
          section: NavSection.workbench,
          needsAttentionOnly: false,
          quietMode: true,
          onOpenQuickSearch: () {},
        );
        expect(
          find.byKey(const Key('shell.header.mainSessionFilter')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.quietModeToggle')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.sessionOverflowMenu')),
          findsNothing,
        );

        // 2) Narrow medium/expanded where 210 <= middleWidth < 285:
        //    filter toggle stays inline, quiet toggle moves to contextual overflow
        //    without duplicating the filter toggle.
        await _pumpStandaloneHeader(
          tester,
          width: 480,
          sizeClass: WindowSizeClass.medium,
          section: NavSection.workbench,
          needsAttentionOnly: false,
          quietMode: true,
          onOpenQuickSearch: () {},
        );
        expect(
          find.byKey(const Key('shell.header.mainSessionFilter')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.quietModeToggle')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.header.sessionOverflowMenu')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.overflowActiveDot')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.header.sessionOverflowMenu')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.overflow.filterNeedsAttention')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.overflow.quietMode')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.overflow.quietMode')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.header.overflowActiveDot')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);

        // 3) Very narrow non-compact where middleWidth < 210:
        //    both inline toggles hidden; while needsAttentionOnly is ON only
        //    the attention filter appears in overflow (quiet mode is
        //    inapplicable), and after turning attention filter OFF both
        //    toggles appear in contextual overflow.
        final narrowCubit = await _pumpStandaloneHeader(
          tester,
          width: 340,
          sizeClass: WindowSizeClass.medium,
          section: NavSection.workbench,
          needsAttentionOnly: true,
          quietMode: false,
          onOpenQuickSearch: () {},
        );
        expect(
          find.byKey(const Key('shell.header.mainSessionFilter')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.header.quietModeToggle')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.header.sessionOverflowMenu')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.overflowActiveDot')),
          findsOneWidget,
        );
        expect(
          find.ancestor(
            of: find.byKey(const Key('shell.header.overflowActiveDot')),
            matching: find.byType(StatusDot),
          ),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.header.sessionOverflowMenu')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.overflow.filterNeedsAttention')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.overflow.quietMode')), findsNothing);
        await tester.tap(
          find.byKey(const Key('shell.overflow.filterNeedsAttention')),
        );
        await tester.pumpAndSettle();
        expect(narrowCubit.state.mainSessionNeedsAttentionOnly, isFalse);
        expect(
          find.byKey(const Key('shell.header.overflowActiveDot')),
          findsNothing,
        );

        // Once attention-only filter is OFF, both hidden toggles are exposed.
        await tester.tap(
          find.byKey(const Key('shell.header.sessionOverflowMenu')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.overflow.filterNeedsAttention')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.overflow.quietMode')),
          findsOneWidget,
        );
        expect(layoutCubit.isClosed, isFalse);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'wide viewport enabling needs-attention-only hides inline quiet toggle without popping up contextual overflow menu',
      (tester) async {
        final layoutCubit = await _pumpStandaloneHeader(
          tester,
          width: 720,
          sizeClass: WindowSizeClass.expanded,
          section: NavSection.workbench,
          needsAttentionOnly: false,
          quietMode: true,
          onOpenQuickSearch: () {},
        );

        expect(
          find.byKey(const Key('shell.header.mainSessionFilter')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.quietModeToggle')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.sessionOverflowMenu')),
          findsNothing,
        );

        // Click "待我处理" on wide viewport.
        await tester.tap(
          find.byKey(const Key('shell.header.filterNeedsAttention')),
        );
        await tester.pumpAndSettle();
        expect(layoutCubit.state.mainSessionNeedsAttentionOnly, isTrue);

        // Inline quiet toggle is intentionally hidden while needs-attention-only
        // is active, and no contextual "..." overflow menu should appear.
        expect(
          find.byKey(const Key('shell.header.mainSessionFilter')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.quietModeToggle')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.header.sessionOverflowMenu')),
          findsNothing,
        );

        // Switch back to "全部": inline quiet toggle returns and overflow stays absent.
        await tester.tap(find.byKey(const Key('shell.header.filterAll')));
        await tester.pumpAndSettle();
        expect(layoutCubit.state.mainSessionNeedsAttentionOnly, isFalse);
        expect(
          find.byKey(const Key('shell.header.quietModeToggle')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.sessionOverflowMenu')),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'enabling attention filter with pending attention items and shrinking viewport still allows escaping via overflow menu',
      (tester) async {
        final fake = FakeTransport();
        fake.currentTickets = const [
          TicketSummary(
            id: 'T-attn-1',
            shortName: 'attn-1',
            title: 'Pending approval',
            phase: TicketPhase.personAnswer,
            project: 'proj-a',
          ),
        ];
        final ctx = await _pumpConnectedShell(
          tester,
          size: const Size(1280, 800),
          fake: fake,
        );

        // Enable attention filter on expanded desktop.
        await tester.tap(
          find.byKey(const Key('shell.header.filterNeedsAttention')),
        );
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.mainSessionNeedsAttentionOnly, isTrue);

        // Shrink viewport to compact mobile width while pending attention items exist.
        tester.view.physicalSize = const Size(375, 812);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.header.mainSessionFilter')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.header.overflowActiveDot')),
          findsOneWidget,
        );

        // Open compact overflow menu and turn attention filter OFF to return to all messages.
        await tester.tap(find.byKey(const Key('shell.compactOverflowMenu')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.overflow.filterNeedsAttention')),
        );
        await tester.pumpAndSettle();
        expect(ctx.layoutCubit.state.mainSessionNeedsAttentionOnly, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
