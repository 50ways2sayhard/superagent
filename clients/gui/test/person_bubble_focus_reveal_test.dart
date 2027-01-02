import 'dart:ui' show PointerDeviceKind;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/copy_button.dart';
import 'package:superagent_gui/core/widgets/person_bubble_shell.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_bubble.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/router_history_card.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';

Widget _host(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    theme: ThemeData(extensions: const [AppVisualTokens.light]),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: AppTheme(
        data: systemCjkLightDesktopTheme,
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 520, child: child),
          ),
        ),
      ),
    ),
  );
}

AnimatedOpacity _findRevealOpacity(WidgetTester tester, Finder scope) {
  return tester.widget<AnimatedOpacity>(
    find.descendant(
      of: find.descendant(of: scope, matching: find.byType(HoverRevealActions)),
      matching: find.byType(AnimatedOpacity),
    ),
  );
}

void main() {
  testWidgets(
    'PersonBubbleShell reveals PersonBubbleMeta actions on keyboard focus traversal without adding an extra Tab stop and resets on blur',
    (tester) async {
      final beforeFocus = FocusNode(debugLabel: 'before');
      final afterFocus = FocusNode(debugLabel: 'after');
      addTearDown(beforeFocus.dispose);
      addTearDown(afterFocus.dispose);

      const shellKey = Key('test.personBubbleShell');
      const replyKey = Key('test.person.reply');
      const copyKey = Key('test.person.copy');

      await tester.pumpWidget(
        _host(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextButton(
                focusNode: beforeFocus,
                onPressed: () {},
                child: const Text('Before'),
              ),
              PersonBubbleShell(
                key: shellKey,
                meta: PersonBubbleMeta(
                  speaker: 'alice',
                  timeText: '12:00',
                  actions: [
                    SaIconButton(
                      key: replyKey,
                      variant: SaButtonVariant.ghost,
                      size: 28,
                      iconSize: 13,
                      semanticLabel: '回复',
                      onPressed: () {},
                      icon: const Icon(
                        LucideIcons.messageCircleReply,
                        size: 13,
                      ),
                    ),
                    const CopyButton(key: copyKey, text: 'hello world'),
                  ],
                ),
                children: const [Text('Hello world')],
              ),
              TextButton(
                focusNode: afterFocus,
                onPressed: () {},
                child: const Text('After'),
              ),
            ],
          ),
        ),
      );

      // Resting state: actions are hidden at opacity 0.0.
      expect(_findRevealOpacity(tester, find.byKey(shellKey)).opacity, 0.0);

      // Start focus before the bubble.
      beforeFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(beforeFocus.hasPrimaryFocus, isTrue);
      expect(_findRevealOpacity(tester, find.byKey(shellKey)).opacity, 0.0);

      // Single Tab moves directly to the Reply button (no extra Tab stop from
      // the Focus wrapper) and reveals actions at opacity 1.0.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(Focus.of(tester.element(find.byKey(replyKey))).hasFocus, isTrue);
      expect(_findRevealOpacity(tester, find.byKey(shellKey)).opacity, 1.0);

      // Second Tab moves to CopyButton while keeping opacity at 1.0.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(Focus.of(tester.element(find.byKey(copyKey))).hasFocus, isTrue);
      expect(_findRevealOpacity(tester, find.byKey(shellKey)).opacity, 1.0);

      // Third Tab exits the bubble to After button and restores opacity 0.0.
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      // Let any FTooltip hover/focus delay timer finish before teardown.
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(afterFocus.hasPrimaryFocus, isTrue);
      expect(_findRevealOpacity(tester, find.byKey(shellKey)).opacity, 0.0);
    },
  );

  testWidgets(
    'BubbleHoverTracker raises restOpacity 0.45 to 1.0 on descendant focus and preserves 1.0 after pointer exit while focused',
    (tester) async {
      final outsideFocus = FocusNode(debugLabel: 'outside');
      final actionFocus = FocusNode(debugLabel: 'action');
      addTearDown(outsideFocus.dispose);
      addTearDown(actionFocus.dispose);

      const trackerKey = Key('test.hoverTracker');
      const outsideKey = Key('test.outside');

      await tester.pumpWidget(
        _host(
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              BubbleHoverTracker(
                key: trackerKey,
                builder: (context, hovered) => Container(
                  padding: const EdgeInsets.all(12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Agent reply'),
                      const SizedBox(width: 12),
                      HoverRevealActions(
                        visible: hovered,
                        restOpacity: 0.45,
                        child: TextButton(
                          focusNode: actionFocus,
                          onPressed: () {},
                          child: const Text('Copy'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 40),
              TextButton(
                key: outsideKey,
                focusNode: outsideFocus,
                onPressed: () {},
                child: const Text('Outside'),
              ),
            ],
          ),
        ),
      );

      // Resting state: dimmed to 0.45.
      expect(_findRevealOpacity(tester, find.byKey(trackerKey)).opacity, 0.45);

      // Pointer hover enters bubble -> opacity 1.0.
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await tester.pump();
      await mouse.moveTo(tester.getCenter(find.byKey(trackerKey)));
      await tester.pumpAndSettle();
      expect(_findRevealOpacity(tester, find.byKey(trackerKey)).opacity, 1.0);

      // Focus descendant action while hovered -> still 1.0.
      actionFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(actionFocus.hasPrimaryFocus, isTrue);
      expect(_findRevealOpacity(tester, find.byKey(trackerKey)).opacity, 1.0);

      // Move pointer away while child remains focused -> stays 1.0.
      await mouse.moveTo(tester.getCenter(find.byKey(outsideKey)));
      await tester.pumpAndSettle();
      expect(_findRevealOpacity(tester, find.byKey(trackerKey)).opacity, 1.0);

      // Move focus outside bubble -> restores restOpacity 0.45.
      outsideFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(outsideFocus.hasPrimaryFocus, isTrue);
      expect(_findRevealOpacity(tester, find.byKey(trackerKey)).opacity, 0.45);
    },
  );

  testWidgets(
    'BubbleHoverTracker clears focus state cleanly when a focused action unmounts without pointer hover',
    (tester) async {
      final actionFocus = FocusNode(debugLabel: 'ephemeralAction');
      addTearDown(actionFocus.dispose);

      var showAction = true;
      late StateSetter setHostState;
      const trackerKey = Key('test.unmountTracker');

      await tester.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return BubbleHoverTracker(
                key: trackerKey,
                builder: (context, hovered) => HoverRevealActions(
                  visible: hovered,
                  restOpacity: 0.45,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('Persistent'),
                      if (showAction)
                        TextButton(
                          focusNode: actionFocus,
                          onPressed: () {},
                          child: const Text('Ephemeral'),
                        ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      );

      expect(_findRevealOpacity(tester, find.byKey(trackerKey)).opacity, 0.45);

      actionFocus.requestFocus();
      await tester.pumpAndSettle();
      expect(_findRevealOpacity(tester, find.byKey(trackerKey)).opacity, 1.0);

      // Unmount the focused button while unhovered.
      setHostState(() => showAction = false);
      await tester.pumpAndSettle();
      expect(_findRevealOpacity(tester, find.byKey(trackerKey)).opacity, 0.45);
    },
  );

  testWidgets(
    'HoverRevealActions uses Duration.zero when MediaQuery.disableAnimations is true',
    (tester) async {
      await tester.pumpWidget(
        _host(
          disableAnimations: true,
          const HoverRevealActions(visible: true, child: Text('Action')),
        ),
      );

      final reduced = tester.widget<AnimatedOpacity>(
        find.byType(AnimatedOpacity),
      );
      expect(reduced.duration, Duration.zero);

      await tester.pumpWidget(
        _host(
          disableAnimations: false,
          const HoverRevealActions(visible: true, child: Text('Action')),
        ),
      );

      final normal = tester.widget<AnimatedOpacity>(
        find.byType(AnimatedOpacity),
      );
      expect(normal.duration, const Duration(milliseconds: 140));
    },
  );

  testWidgets(
    'ConversationBubble and RouterHistoryCard reveal actions on descendant keyboard focus',
    (tester) async {
      final outsideFocus = FocusNode(debugLabel: 'outsideAll');
      addTearDown(outsideFocus.dispose);

      final now = DateTime.now().millisecondsSinceEpoch;
      final personItem = ConversationItemView(
        id: 101,
        speaker: 'person',
        author: 'alice',
        source: 'gui',
        text: 'Person message',
        at: now,
      );
      final agentItem = ConversationItemView(
        id: 102,
        speaker: 'router',
        author: 'SuperAgent',
        text: 'Agent message',
        at: now,
      );
      final routerItem = RouterChatEntry(
        requestId: 'req-1',
        text: 'Ask router',
        disposition: 'ticket',
        ticketId: 'T-1',
        replyPreview: 'Router reply',
        at: now,
      );

      const convPersonKey = Key('wrap.convPerson');
      const convAgentKey = Key('wrap.convAgent');
      const routerReplyKey = Key('wrap.routerReply');

      await tester.pumpWidget(
        _host(
          SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextButton(
                  focusNode: outsideFocus,
                  onPressed: () {},
                  child: const Text('Outside'),
                ),
                KeyedSubtree(
                  key: convPersonKey,
                  child: ConversationBubble(
                    item: personItem,
                    onReply: () {},
                    replyButtonKey: const Key('test.convPerson.reply'),
                  ),
                ),
                KeyedSubtree(
                  key: convAgentKey,
                  child: ConversationBubble(
                    item: agentItem,
                    onReply: () {},
                    replyButtonKey: const Key('test.convAgent.reply'),
                  ),
                ),
                KeyedSubtree(
                  key: routerReplyKey,
                  child: RouterHistoryCard(
                    item: routerItem,
                    conn: const HubConnectionState(),
                    gov: const GovernanceState(),
                    board: const TicketBoardState(
                      tickets: [
                        TicketSummary(
                          id: 'T-1',
                          shortName: 't-1',
                          title: 'Ask router',
                          phase: TicketPhase.ended,
                        ),
                      ],
                    ),
                    session: const MainSessionState(),
                    userAuthor: 'alice',
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Future<void> verifyBubble({
        required Finder scope,
        required Key actionKey,
        required double restOpacity,
      }) async {
        expect(_findRevealOpacity(tester, scope).opacity, restOpacity);

        // Request focus on the FButton.icon's FocusNode by looking up Focus.of
        // from the Icon descendant inside the button.
        final iconFinder = find.descendant(
          of: find.byKey(actionKey),
          matching: find.byType(Icon),
        );
        expect(iconFinder, findsWidgets);
        Focus.of(tester.element(iconFinder.first)).requestFocus();
        await tester.pumpAndSettle();
        expect(_findRevealOpacity(tester, scope).opacity, 1.0);

        outsideFocus.requestFocus();
        await tester.pumpAndSettle();
        // Flush any FTooltip delay timer started on focus.
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
        expect(_findRevealOpacity(tester, scope).opacity, restOpacity);
      }

      await verifyBubble(
        scope: find.byKey(convPersonKey),
        actionKey: const Key('test.convPerson.reply'),
        restOpacity: 0.0,
      );
      await verifyBubble(
        scope: find.byKey(convAgentKey),
        actionKey: const Key('test.convAgent.reply'),
        restOpacity: 0.45,
      );
      await verifyBubble(
        scope: find
            .descendant(
              of: find.byKey(routerReplyKey),
              matching: find.byType(ConversationBubble),
            )
            .last,
        actionKey: const Key('shell.routerOpenTicket.T-1'),
        restOpacity: 0.45,
      );
    },
  );
}
