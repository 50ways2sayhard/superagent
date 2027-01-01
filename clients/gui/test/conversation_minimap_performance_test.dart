import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_minimap.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/router_conversation_view.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';

class _SetPlansState extends PlansEvent {
  const _SetPlansState(this.next);
  final PlansState next;

  @override
  List<Object?> get props => [next];
}

class _TestPlansBloc extends PlansBloc {
  _TestPlansBloc({required super.connection}) : super(pollInterval: null) {
    on<_SetPlansState>((event, emit) => emit(event.next));
  }
}

class _OverrideTicketsByIdBoardState extends TicketBoardState {
  final Map<String, TicketSummary> _overrideTicketsById;

  const _OverrideTicketsByIdBoardState({
    required super.tickets,
    required Map<String, TicketSummary> ticketsById,
  }) : _overrideTicketsById = ticketsById;

  @override
  Map<String, TicketSummary> get ticketsById => _overrideTicketsById;
}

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

List<MinimapTurn> _makeTurns(int count, {List<int>? customEntryIndices}) {
  final totalEntries = count * 2;
  return [
    for (var i = 0; i < count; i++)
      MinimapTurn(
        id: 'turn-$i',
        targetId: 'conv:$i',
        entryIndex: customEntryIndices != null ? customEntryIndices[i] : i * 2,
        totalEntries: totalEntries,
        turnNumber: i + 1,
        totalTurns: count,
        promptPreview: 'Prompt $i',
        replyPreview: 'Reply $i',
        onTap: () {},
      ),
  ];
}

int _linearScanNearest(List<MinimapTurn> turns, double frac) {
  var nextActive = turns.length - 1;
  var bestDist = double.infinity;
  for (var i = 0; i < turns.length; i++) {
    final dist = (turns[i].entryFraction - frac).abs();
    if (dist < bestDist) {
      bestDist = dist;
      nextActive = i;
    }
  }
  return nextActive;
}

void main() {
  group('collapseMinimapWhitespace', () {
    test('preserves 2-line prompt and 3-line reply preview text within bound', () {
      const prompt =
          'Please inspect the router timeline\n  and optimize   minimap rendering.';
      const reply =
          'Done.\nMemoized _buildMinimapTurns,\nbounded whitespace parsing,\nand virtualized ticks with ListView.builder.';
      expect(
        collapseMinimapWhitespace(prompt),
        'Please inspect the router timeline and optimize minimap rendering.',
      );
      expect(
        collapseMinimapWhitespace(reply),
        'Done. Memoized _buildMinimapTurns, bounded whitespace parsing, and virtualized ticks with ListView.builder.',
      );
    });

    test('handles empty, whitespace-only, short, and long inputs safely', () {
      expect(collapseMinimapWhitespace(''), '');
      expect(collapseMinimapWhitespace('   \n\t\r  '), '');
      expect(collapseMinimapWhitespace('a'), 'a');

      final longText = List.filled(500, 'word').join('   \n');
      final collapsed = collapseMinimapWhitespace(longText);
      expect(collapsed, isNotEmpty);
      expect(collapsed.length, lessThanOrEqualTo(256));
      expect(collapsed.startsWith('word word'), isTrue);
    });

    test('does not throw or split UTF-16 surrogate pairs at slice boundary', () {
      // Place a 2-code-unit emoji ('😀' = U+1F600 = 0xD83D 0xDE00) so its high
      // surrogate lands at index 255 (the exact 256-code-unit boundary).
      final prefix = 'a' * 255;
      final str = '$prefix😀tail text that should be truncated';
      final result = collapseMinimapWhitespace(str);
      expect(result.length, 255);
      // Verify no dangling high/low surrogates exist in the result.
      for (var i = 0; i < result.length; i++) {
        final cu = result.codeUnitAt(i);
        expect(cu >= 0xD800 && cu <= 0xDFFF, isFalse);
      }

      // Multi-byte CJK + emoji mix under and over 256 code units.
      final cjkEmoji = '你好世界🚀\n  测试长文本\t' * 40;
      final cjkResult = collapseMinimapWhitespace(cjkEmoji);
      expect(cjkResult, isNotEmpty);
      expect(cjkResult.contains('\n'), isFalse);
      expect(cjkResult.contains('\t'), isFalse);
      // Ensure runes iteration decodes cleanly without unpaired surrogates.
      expect(cjkResult.runes.length, greaterThan(0));
    });

    test('skips more than 256 leading Unicode spaces before slicing', () {
      final fullWidthLeading = '${'\u3000' * 300}你好\u3000世界';
      expect(collapseMinimapWhitespace(fullWidthLeading), '你好 世界');

      final nbspLeading = '${'\u00A0' * 300}Hello\u00A0World';
      expect(collapseMinimapWhitespace(nbspLeading), 'Hello World');

      expect(collapseMinimapWhitespace('\u3000\u00A0\u2003' * 100), '');
    });
  });

  group('findNearestMinimapTurnIndex', () {
    test(
      'matches linear scan across 2 turns, start, middle, end, and exact ties',
      () {
        // 2 turns: entryFraction = [0.0, 1.0]
        final twoTurns = [
          MinimapTurn(
            id: 't0',
            targetId: 'conv:0',
            entryIndex: 0,
            totalEntries: 2,
            turnNumber: 1,
            totalTurns: 2,
            promptPreview: 'First',
            onTap: () {},
          ),
          MinimapTurn(
            id: 't1',
            targetId: 'conv:1',
            entryIndex: 1,
            totalEntries: 2,
            turnNumber: 2,
            totalTurns: 2,
            promptPreview: 'Second',
            onTap: () {},
          ),
        ];

        for (final frac in [0.0, 0.25, 0.5, 0.5000001, 0.75, 1.0]) {
          expect(
            findNearestMinimapTurnIndex(twoTurns, frac),
            _linearScanNearest(twoTurns, frac),
            reason: '2-turn mismatch at frac=$frac',
          );
        }
        // Exact tie at 0.5 must break in favor of lower index (0).
        expect(findNearestMinimapTurnIndex(twoTurns, 0.5), 0);

        // 50 turns with non-uniform spacing and duplicates.
        final dupIndices = <int>[0, 0, 4, 10, 10, 10, 25, 50, 50, 75, 99, 99];
        final dupTurns = [
          for (var i = 0; i < dupIndices.length; i++)
            MinimapTurn(
              id: 'd-$i',
              targetId: 'conv:$i',
              entryIndex: dupIndices[i],
              totalEntries: 100,
              turnNumber: i + 1,
              totalTurns: dupIndices.length,
              promptPreview: 'Turn $i',
              onTap: () {},
            ),
        ];

        for (var step = 0; step <= 200; step++) {
          final frac = step / 200.0;
          expect(
            findNearestMinimapTurnIndex(dupTurns, frac),
            _linearScanNearest(dupTurns, frac),
            reason: 'Duplicate-fraction mismatch at frac=$frac',
          );
        }
      },
    );

    testWidgets('tracks active index accurately on reverse scroll axis', (
      tester,
    ) async {
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);

      final turns = [
        for (var i = 0; i < 10; i++)
          MinimapTurn(
            id: 'r-$i',
            targetId: 'conv:$i',
            entryIndex: i,
            totalEntries: 10,
            turnNumber: i + 1,
            totalTurns: 10,
            promptPreview: 'Turn $i',
            onTap: () {},
          ),
      ];

      await tester.pumpWidget(
        _wrapApp(
          Row(
            children: [
              Expanded(
                child: ListView.builder(
                  controller: scrollController,
                  reverse: true,
                  itemCount: 20,
                  itemExtent: 100,
                  itemBuilder: (_, i) => Text('Item $i'),
                ),
              ),
              ConversationMinimap(
                turns: turns,
                scrollController: scrollController,
              ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();

      // At pixels == 0 in a reverse list (bottom = newest), frac == 1.0 -> last turn active.
      final lastControl = tester.widget<FocusableInteractiveControl>(
        find.byKey(const Key('shell.conversation.minimap.r-9')),
      );
      expect(lastControl.selected, isTrue);

      // Jump to maxScrollExtent (top = oldest), frac == 0.0 -> first turn active.
      scrollController.jumpTo(scrollController.position.maxScrollExtent);
      await tester.pump();
      final firstControl = tester.widget<FocusableInteractiveControl>(
        find.byKey(const Key('shell.conversation.minimap.r-0')),
      );
      expect(firstControl.selected, isTrue);
      final lastControlAfter = tester.widget<FocusableInteractiveControl>(
        find.byKey(const Key('shell.conversation.minimap.r-9')),
      );
      expect(lastControlAfter.selected, isFalse);

      // Jump to midpoint -> middle turn matches linear scan.
      final midPixels = scrollController.position.maxScrollExtent / 2;
      scrollController.jumpTo(midPixels);
      await tester.pump();
      final expectedIdx = _linearScanNearest(turns, 0.5);
      final midControl = tester.widget<FocusableInteractiveControl>(
        find.byKey(Key('shell.conversation.minimap.r-$expectedIdx')),
      );
      expect(midControl.selected, isTrue);
    });
  });

  group('ConversationMinimap virtualization and scoped tick rebuilds', () {
    testWidgets(
      'mounts fewer than 80 ticks for 500 turns and rebuilds at most 2 ticks on scroll',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        final scrollController = ScrollController();
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scrollController.dispose();
        });

        final turns = _makeTurns(500);

        await tester.pumpWidget(
          _wrapApp(
            Row(
              children: [
                Expanded(
                  child: ListView.builder(
                    controller: scrollController,
                    itemCount: 500,
                    itemExtent: 80,
                    itemBuilder: (_, i) => Text('Message $i'),
                  ),
                ),
                Center(
                  child: ConversationMinimap(
                    turns: turns,
                    scrollController: scrollController,
                  ),
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Confirm ListView.builder virtualization mounts only visible + cacheExtent ticks.
        final mountedTicks = find
            .byType(FocusableInteractiveControl)
            .evaluate()
            .length;
        expect(mountedTicks, greaterThan(0));
        expect(mountedTicks, lessThan(80));

        // Scroll to the start (index 0 active) and settle.
        scrollController.jumpTo(0);
        await tester.pump();

        // Measure rebuilds when moving scroll position from turn 0 to turn 5.
        final rebuiltTickKeys = <Key?>[];
        var minimapRebuilds = 0;
        final previousCallback = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          final w = e.widget;
          if (w is ConversationMinimap) {
            minimapRebuilds++;
          } else if (w is FocusableInteractiveControl) {
            rebuiltTickKeys.add(w.key);
          }
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previousCallback);

        final span = scrollController.position.maxScrollExtent;
        // Move to ~turn 5 (which is mounted in the first 40 visible ticks).
        scrollController.jumpTo(span * turns[5].entryFraction);
        await tester.pump();

        expect(
          minimapRebuilds,
          0,
          reason: 'ConversationMinimap itself must not rebuild on scroll',
        );
        expect(
          rebuiltTickKeys.length,
          lessThanOrEqualTo(2),
          reason: 'At most the previous and next active ticks should rebuild on active-turn change',
        );
        expect(
          rebuiltTickKeys,
          containsAll(<Key>[
            const Key('shell.conversation.minimap.turn-0'),
            const Key('shell.conversation.minimap.turn-5'),
          ]),
        );

        // Verify selected flags updated cleanly.
        expect(
          tester
              .widget<FocusableInteractiveControl>(
                find.byKey(const Key('shell.conversation.minimap.turn-0')),
              )
              .selected,
          isFalse,
        );
        expect(
          tester
              .widget<FocusableInteractiveControl>(
                find.byKey(const Key('shell.conversation.minimap.turn-5')),
              )
              .selected,
          isTrue,
        );

        // Minimap ListView must opt out of PrimaryScrollController.
        final minimapListView = tester.widget<ListView>(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.minimap')),
            matching: find.byType(ListView),
          ),
        );
        expect(minimapListView.primary, isFalse);
      },
    );

    testWidgets(
      'shrinking turns while active index exceeds new maxIdx does not call setState during build',
      (tester) async {
        final scrollController = ScrollController();
        addTearDown(scrollController.dispose);

        final initialTurns = _makeTurns(10);
        await tester.pumpWidget(
          _wrapApp(
            Row(
              children: [
                Expanded(
                  child: ListView.builder(
                    controller: scrollController,
                    itemCount: 20,
                    itemExtent: 80,
                    itemBuilder: (_, i) => Text('Item $i'),
                  ),
                ),
                ConversationMinimap(
                  turns: initialTurns,
                  scrollController: scrollController,
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Jump to the end so active index is 9 (> new maxIdx 3).
        scrollController.jumpTo(scrollController.position.maxScrollExtent);
        await tester.pump();
        expect(
          tester
              .widget<FocusableInteractiveControl>(
                find.byKey(const Key('shell.conversation.minimap.turn-9')),
              )
              .selected,
          isTrue,
        );

        // Shrink turns from 10 -> 4 while activeIndex == 9.
        final shrunkTurns = _makeTurns(4);
        await tester.pumpWidget(
          _wrapApp(
            Row(
              children: [
                Expanded(
                  child: ListView.builder(
                    controller: scrollController,
                    itemCount: 20,
                    itemExtent: 80,
                    itemBuilder: (_, i) => Text('Item $i'),
                  ),
                ),
                ConversationMinimap(
                  turns: shrunkTurns,
                  scrollController: scrollController,
                ),
              ],
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<FocusableInteractiveControl>(
                find.byKey(const Key('shell.conversation.minimap.turn-3')),
              )
              .selected,
          isTrue,
        );

        // Shrink turns from 4 -> 1 (below 2-turn visibility threshold).
        final singleTurn = _makeTurns(1);
        await tester.pumpWidget(
          _wrapApp(
            Row(
              children: [
                Expanded(
                  child: ListView.builder(
                    controller: scrollController,
                    itemCount: 20,
                    itemExtent: 80,
                    itemBuilder: (_, i) => Text('Item $i'),
                  ),
                ),
                ConversationMinimap(
                  turns: singleTurn,
                  scrollController: scrollController,
                ),
              ],
            ),
          ),
        );
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.conversation.minimap')),
          findsNothing,
        );
      },
    );
  });

  group('RouterConversationView minimap turn memoization', () {
    testWidgets(
      'unrelated rebuilds with minimap enabled and quietMode true do not rebuild minimap turns',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        final scrollCtrl = ScrollController();
        final layout = ShellLayoutCubit()
          ..setConversationMinimapEnabled(true)
          ..setMainSessionQuietMode(true);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scrollCtrl.dispose();
          layout.close();
        });

        final conversationItems = <ConversationItemView>[
          const ConversationItemView(
            id: 1,
            speaker: 'person',
            author: 'Alice',
            text: 'First prompt',
            at: 1700000000000,
          ),
          const ConversationItemView(
            id: 2,
            speaker: 'role',
            role: 'router',
            author: 'Router',
            text: 'First reply',
            at: 1700000001000,
          ),
          const ConversationItemView(
            id: 3,
            speaker: 'person',
            author: 'Alice',
            text: 'Second prompt',
            at: 1700000002000,
          ),
          const ConversationItemView(
            id: 4,
            speaker: 'role',
            role: 'router',
            author: 'Router',
            text: 'Second reply',
            at: 1700000003000,
          ),
        ];

        final session = MainSessionState(
          initialLoaded: true,
          conversationItems: conversationItems,
        );
        const gov = GovernanceState(hasLoaded: true);
        const board = TicketBoardState();

        Widget buildTree({
          required HubConnectionState conn,
          String? highlightedMessageKey,
        }) {
          return MaterialApp(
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
                    board: board,
                    session: session,
                    scrollControllerFor: (_) => scrollCtrl,
                    onUserScroll: (_) => false,
                    highlightedMessageKey: highlightedMessageKey,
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
          );
        }

        RouterConversationView.debugMinimapTurnsBuildCount = 0;

        await tester.pumpWidget(
          buildTree(
            conn: const HubConnectionState(
              phase: HubConnectionPhase.connected,
              user: HubUser(login: 'admin', admin: true),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ConversationMinimap), findsOneWidget);
        expect(RouterConversationView.debugMinimapTurnsBuildCount, 1);

        // Trigger multiple unrelated rebuilds of RouterConversationView (e.g.
        // connection state / highlighted message key updates while quietMode
        // is true and foldQuietTimelineEntries allocates a fresh list each time).
        for (var i = 0; i < 5; i++) {
          await tester.pumpWidget(
            buildTree(
              conn: HubConnectionState(
                phase: HubConnectionPhase.connected,
                user: const HubUser(login: 'admin', admin: true),
                hubReachable: i.isEven,
              ),
              highlightedMessageKey: i.isOdd ? 'conv:1' : null,
            ),
          );
          await tester.pump();
        }

        expect(
          RouterConversationView.debugMinimapTurnsBuildCount,
          1,
          reason: 'Unrelated RouterConversationView rebuilds must reuse cached minimap turns even when quietMode is true',
        );

        // Toggling quietMode is a genuine cache-key change and must recompute.
        layout.setMainSessionQuietMode(false);
        await tester.pump();
        expect(RouterConversationView.debugMinimapTurnsBuildCount, 2);
      },
    );

    testWidgets(
      'invalidates minimap turn cache on plans, deletedPlanIds, ticketsById, and quiet fold toggles',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        final scrollCtrl = ScrollController();
        final connBloc = ConnectionBloc();
        final plansBloc = _TestPlansBloc(connection: connBloc);
        final layout = ShellLayoutCubit()
          ..setConversationMinimapEnabled(true)
          ..setMainSessionQuietMode(true);
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scrollCtrl.dispose();
          await plansBloc.close();
          await connBloc.close();
          await layout.close();
        });

        final conversationItems = <ConversationItemView>[
          const ConversationItemView(
            id: 1,
            speaker: 'person',
            author: 'Alice',
            text: 'First prompt',
            at: 1700000000000,
          ),
          const ConversationItemView(
            id: 2,
            speaker: 'role',
            role: 'router',
            author: 'Router',
            text: 'First reply',
            at: 1700000001000,
          ),
          // Two contiguous system items form a collapsible quiet fold.
          const ConversationItemView(
            id: 10,
            speaker: 'system',
            origin: ConversationOrigin.system,
            author: 'System',
            text: 'Background notice 1',
            at: 1700000002000,
          ),
          const ConversationItemView(
            id: 11,
            speaker: 'system',
            origin: ConversationOrigin.system,
            author: 'System',
            text: 'Background notice 2',
            at: 1700000003000,
          ),
          const ConversationItemView(
            id: 12,
            speaker: 'person',
            author: 'Alice',
            text: 'Second prompt',
            at: 1700000004000,
          ),
          const ConversationItemView(
            id: 13,
            speaker: 'role',
            role: 'router',
            author: 'Router',
            text: 'Second reply',
            at: 1700000005000,
          ),
        ];

        final session = MainSessionState(
          initialLoaded: true,
          conversationItems: conversationItems,
        );
        const gov = GovernanceState(hasLoaded: true);
        const conn = HubConnectionState(
          phase: HubConnectionPhase.connected,
          user: HubUser(login: 'admin', admin: true),
        );
        final sharedTickets = <TicketSummary>[];

        Widget buildTree({required TicketBoardState board}) {
          return MaterialApp(
            theme: ThemeData(
              brightness: Brightness.light,
              extensions: const [AppVisualTokens.light],
            ),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider<ShellLayoutCubit>.value(value: layout),
                  BlocProvider<PlansBloc>.value(value: plansBloc),
                ],
                child: Scaffold(
                  body: RouterConversationView(
                    conn: conn,
                    gov: gov,
                    board: board,
                    session: session,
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
          );
        }

        final initialTicketsById = <String, TicketSummary>{};
        final initialBoard = _OverrideTicketsByIdBoardState(
          tickets: sharedTickets,
          ticketsById: initialTicketsById,
        );

        RouterConversationView.debugMinimapTurnsBuildCount = 0;
        RouterConversationView.debugTimelinePlanBuildCount = 0;

        await tester.pumpWidget(buildTree(board: initialBoard));
        await tester.pumpAndSettle();
        expect(RouterConversationView.debugMinimapTurnsBuildCount, 1);

        // 1. Updating PlansState.plans invalidates minimap turns cache.
        const samplePlan = PlanSummary(
          id: 42,
          slug: 'plan-42',
          title: 'Sample Plan',
          status: PlanStatus.drafting,
          initiator: 'admin',
          version: 1,
          syncToProjectFile: false,
          stepCount: 1,
          expandedStepCount: 0,
          completedTaskCount: 0,
          totalTaskCount: 1,
          backlogTaskCount: 0,
          needsAttentionCount: 0,
          artifactCount: 0,
          roles: [],
          createdAt: 1700000000000,
          updatedAt: 1700000000000,
        );
        final nextPlansList = <PlanSummary>[samplePlan];
        plansBloc.add(
          _SetPlansState(PlansState(plans: nextPlansList, hasLoaded: true)),
        );
        await tester.pumpAndSettle();
        expect(RouterConversationView.debugMinimapTurnsBuildCount, 2);

        // 2. Updating PlansState.deletedPlanIds invalidates minimap turns cache.
        plansBloc.add(
          _SetPlansState(
            PlansState(
              plans: nextPlansList,
              deletedPlanIds: const {42},
              hasLoaded: true,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(RouterConversationView.debugMinimapTurnsBuildCount, 3);

        // 3. Updating ticketsById invalidates minimap turns cache even when
        //    the underlying timeline plan is unchanged.
        final planBuildsBeforeTicketsById =
            RouterConversationView.debugTimelinePlanBuildCount;
        final updatedBoard = _OverrideTicketsByIdBoardState(
          tickets: sharedTickets,
          ticketsById: {
            'T-1': const TicketSummary(
              id: 'T-1',
              shortName: 'T-1',
              phase: TicketPhase.working,
            ),
          },
        );
        await tester.pumpWidget(buildTree(board: updatedBoard));
        await tester.pump();
        expect(
          RouterConversationView.debugTimelinePlanBuildCount,
          planBuildsBeforeTicketsById,
        );
        expect(RouterConversationView.debugMinimapTurnsBuildCount, 4);

        // 4. Expanding and collapsing a quiet fold invalidates minimap turns cache.
        final foldChip = find.byKey(const Key('shell.quietFold.fold:10:11'));
        expect(foldChip, findsOneWidget);
        await tester.tap(foldChip);
        await tester.pumpAndSettle();
        expect(RouterConversationView.debugMinimapTurnsBuildCount, 5);

        // Collapse the fold back via the same header chip.
        await tester.tap(foldChip);
        await tester.pumpAndSettle();
        expect(RouterConversationView.debugMinimapTurnsBuildCount, 6);
      },
    );
  });
}
