import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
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
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';

Widget _wrapApp(Widget child) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [AppVisualTokens.light],
    ),
    home: FTheme(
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
            home: FTheme(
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
  });
}
