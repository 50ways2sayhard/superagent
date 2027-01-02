import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/animated_disclosure.dart';
import 'package:superagent_gui/core/widgets/markdown_message_body.dart';
import 'package:superagent_gui/features/conversation/ui/cards/question_context_block.dart';
import 'package:superagent_gui/features/conversation/ui/chat_scroll_coordinator.dart';
import 'package:superagent_gui/features/conversation/ui/child_report_receipt_tile.dart';
import 'package:superagent_gui/features/conversation/ui/lazy_conversation_list.dart';

Widget _host(
  Widget child, {
  bool disableAnimations = false,
  TextDirection textDirection = TextDirection.ltr,
}) {
  return MaterialApp(
    theme: ThemeData(extensions: const [AppVisualTokens.light]),
    home: MediaQuery(
      data: MediaQueryData(disableAnimations: disableAnimations),
      child: AppTheme(
        data: systemCjkLightDesktopTheme,
        child: Directionality(
          textDirection: textDirection,
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(width: 400, child: child),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'AnimatedDisclosure mounts lazily, animates monotonically, reverses mid-flight, avoids rebuilds & Containers, and honors reduced motion',
    (tester) async {
      var expanded = false;
      var buildCount = 0;
      late StateSetter setHostState;
      const clipKey = Key('disclosure.clip');
      const bodyKey = Key('disclosure.body');

      await tester.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return AnimatedDisclosure(
                clipKey: clipKey,
                expanded: expanded,
                builder: (_) {
                  buildCount++;
                  return const SizedBox(key: bodyKey, width: 200, height: 120);
                },
              );
            },
          ),
        ),
      );

      // Collapsed initial mount: no animation, lazy builder never called, zero Containers.
      expect(buildCount, 0);
      expect(find.byKey(bodyKey), findsNothing);
      expect(find.byKey(clipKey), findsNothing);
      expect(find.byType(Container), findsNothing);

      // Expand (0 -> 1).
      setHostState(() => expanded = true);
      await tester.pump();
      expect(buildCount, 1);
      final bodyElement = tester.element(find.byKey(bodyKey));
      expect(
        find.descendant(
          of: find.byKey(clipKey),
          matching: find.byType(Container),
        ),
        findsNothing,
      );

      var prevHeight = tester.getRect(find.byKey(clipKey)).height;
      expect(prevHeight, closeTo(0.0, 0.5));
      var sawMidExpand = false;
      for (var ms = 16; ms <= 300; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        final h = tester.getRect(find.byKey(clipKey)).height;
        expect(h, greaterThanOrEqualTo(prevHeight - 0.001));
        expect(
          identical(tester.element(find.byKey(bodyKey)), bodyElement),
          isTrue,
        );
        if (h > 5 && h < 115) sawMidExpand = true;
        prevHeight = h;
      }
      expect(sawMidExpand, isTrue);
      expect(prevHeight, closeTo(120.0, 0.5));
      // Child builder is not re-invoked on animation ticks.
      expect(buildCount, 1);

      // Collapse (1 -> 0).
      setHostState(() => expanded = false);
      await tester.pump();
      prevHeight = tester.getRect(find.byKey(clipKey)).height;
      expect(prevHeight, closeTo(120.0, 0.5));
      var sawMidCollapse = false;
      for (var ms = 16; ms <= 300; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        if (find.byKey(clipKey).evaluate().isEmpty) break;
        final h = tester.getRect(find.byKey(clipKey)).height;
        expect(h, lessThanOrEqualTo(prevHeight + 0.001));
        if (h > 5 && h < 115) sawMidCollapse = true;
        prevHeight = h;
      }
      expect(sawMidCollapse, isTrue);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(bodyKey), findsNothing);
      expect(find.byKey(clipKey), findsNothing);

      // Mid-flight reversal (expand 48ms, then reverse back to closed).
      setHostState(() => expanded = true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      final midHeight = tester.getRect(find.byKey(clipKey)).height;
      expect(midHeight, greaterThan(5.0));
      expect(midHeight, lessThan(115.0));

      setHostState(() => expanded = false);
      await tester.pump();
      prevHeight = tester.getRect(find.byKey(clipKey)).height;
      expect(prevHeight, closeTo(midHeight, 0.5));
      for (var ms = 16; ms <= 300; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        if (find.byKey(clipKey).evaluate().isEmpty) break;
        final h = tester.getRect(find.byKey(clipKey)).height;
        expect(h, lessThanOrEqualTo(prevHeight + 0.001));
        prevHeight = h;
      }
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(bodyKey), findsNothing);
    },
  );

  testWidgets(
    'AnimatedDisclosure fades over 150ms without sliding under reduced motion',
    (tester) async {
      var expanded = true;
      late StateSetter setHostState;
      const clipKey = Key('disclosure.rm.clip');

      await tester.pumpWidget(
        _host(
          disableAnimations: true,
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return AnimatedDisclosure(
                clipKey: clipKey,
                expanded: expanded,
                child: const SizedBox(width: 200, height: 100),
              );
            },
          ),
        ),
      );
      expect(tester.getRect(find.byKey(clipKey)).height, closeTo(100.0, 0.5));

      setHostState(() => expanded = false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(clipKey), findsOneWidget);
      expect(tester.getRect(find.byKey(clipKey)).height, closeTo(100.0, 0.5));
      final midOpacity = tester
          .widget<Opacity>(
            find.descendant(
              of: find.byKey(clipKey),
              matching: find.byType(Opacity),
            ),
          )
          .opacity;
      expect(midOpacity, greaterThan(0.0));
      expect(midOpacity, lessThan(1.0));

      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(clipKey), findsNothing);
    },
  );

  testWidgets(
    'AnimatedDisclosureChevron rotates for LTR, RTL, and downToUp, reverses mid-flight, and snaps under reduced motion',
    (tester) async {
      double angleOf(Key key) {
        final transform = tester
            .widgetList<Transform>(
              find.descendant(
                of: find.byKey(key),
                matching: find.byType(Transform),
              ),
            )
            .first;
        return math.atan2(
          transform.transform.entry(1, 0),
          transform.transform.entry(0, 0),
        );
      }

      var expanded = false;
      late StateSetter setHostState;
      const ltrKey = Key('chev.ltr');
      const downUpKey = Key('chev.downUp');

      await tester.pumpWidget(
        _host(
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return Row(
                children: [
                  AnimatedDisclosureChevron(key: ltrKey, expanded: expanded),
                  AnimatedDisclosureChevron(
                    key: downUpKey,
                    expanded: expanded,
                    style: DisclosureChevronStyle.downToUp,
                  ),
                ],
              );
            },
          ),
        ),
      );

      expect(angleOf(ltrKey), closeTo(0.0, 0.01));
      expect(angleOf(downUpKey), closeTo(0.0, 0.01));

      setHostState(() => expanded = true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      final midLtr = angleOf(ltrKey);
      expect(midLtr, greaterThan(0.05));
      expect(midLtr, lessThan(math.pi * 0.5 - 0.05));

      // Reverse mid-flight.
      setHostState(() => expanded = false);
      await tester.pump();
      expect(angleOf(ltrKey), closeTo(midLtr, 0.02));
      await tester.pumpAndSettle();
      expect(angleOf(ltrKey), closeTo(0.0, 0.01));

      // Expand to completion.
      setHostState(() => expanded = true);
      await tester.pumpAndSettle();
      expect(angleOf(ltrKey), closeTo(math.pi * 0.5, 0.01));
      expect(angleOf(downUpKey), closeTo(math.pi, 0.01));

      // RTL rightToDown rotates pi -> pi/2.
      var rtlExpanded = false;
      const rtlKey = Key('chev.rtl');
      await tester.pumpWidget(
        _host(
          textDirection: TextDirection.rtl,
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return AnimatedDisclosureChevron(
                key: rtlKey,
                expanded: rtlExpanded,
              );
            },
          ),
        ),
      );
      expect(angleOf(rtlKey), closeTo(math.pi, 0.01));
      setHostState(() => rtlExpanded = true);
      await tester.pumpAndSettle();
      expect(angleOf(rtlKey), closeTo(math.pi * 0.5, 0.01));

      // Reduced motion snaps immediately.
      var rmExpanded = false;
      const rmKey = Key('chev.rm');
      await tester.pumpWidget(
        _host(
          disableAnimations: true,
          StatefulBuilder(
            builder: (context, setState) {
              setHostState = setState;
              return AnimatedDisclosureChevron(
                key: rmKey,
                expanded: rmExpanded,
              );
            },
          ),
        ),
      );
      setHostState(() => rmExpanded = true);
      await tester.pump();
      expect(angleOf(rmKey), closeTo(math.pi * 0.5, 0.01));
    },
  );

  testWidgets(
    'QuestionContextBlock pending tall card animates height without hiding toggle or remounting MarkdownMessageBody',
    (tester) async {
      final longMarkdown = List.generate(
        24,
        (i) => 'Line ${i + 1}: background context detail for verification.',
      ).join('\n\n');

      await tester.pumpWidget(
        _host(
          SingleChildScrollView(
            child: QuestionContextBlock(
              questionId: 'Q-anim-ctx',
              contextMarkdown: longMarkdown,
              settled: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final toggle = find.byKey(
        const Key('shell.questionCard.contextToggle.Q-anim-ctx'),
      );
      final container = find.byKey(
        const Key('shell.questionCard.context.Q-anim-ctx'),
      );
      final mdFinder = find.byType(MarkdownMessageBody);

      expect(toggle, findsOneWidget);
      expect(mdFinder, findsOneWidget);
      final mdElement = tester.element(mdFinder);
      final collapsedHeight = tester.getRect(container).height;

      await tester.tap(toggle);
      await tester.pump();
      var prevHeight = tester.getRect(container).height;
      expect(prevHeight, closeTo(collapsedHeight, 1.0));
      var sawIntermediate = false;
      for (var ms = 16; ms <= 300; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        final h = tester.getRect(container).height;
        expect(h, greaterThanOrEqualTo(prevHeight - 0.5));
        expect(toggle, findsOneWidget);
        expect(identical(tester.element(mdFinder), mdElement), isTrue);
        if (h > collapsedHeight + 10.0) sawIntermediate = true;
        prevHeight = h;
      }
      expect(sawIntermediate, isTrue);
      final expandedHeight = tester.getRect(container).height;
      expect(expandedHeight, greaterThan(collapsedHeight + 80.0));

      // Collapse back smoothly.
      await tester.ensureVisible(toggle);
      await tester.pumpAndSettle();
      await tester.tap(toggle);
      await tester.pump();
      prevHeight = tester.getRect(container).height;
      expect(prevHeight, closeTo(expandedHeight, 1.0));
      for (var ms = 16; ms <= 300; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        final h = tester.getRect(container).height;
        expect(h, lessThanOrEqualTo(prevHeight + 0.5));
        expect(toggle, findsOneWidget);
        expect(identical(tester.element(mdFinder), mdElement), isTrue);
        prevHeight = h;
      }
      expect(tester.getRect(container).height, closeTo(collapsedHeight, 1.0));
    },
  );

  testWidgets(
    'QuestionContextBlock inside reverse LazyConversationList keeps top anchored and expands downward',
    (tester) async {
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      ChatPaginationAnchor? anchor = const ChatPaginationAnchor(
        anchorSortKey: 12,
      );
      final longMarkdown = List.generate(
        24,
        (i) => 'Line ${i + 1}: background context detail for verification.',
      ).join('\n\n');

      await tester.pumpWidget(
        _host(
          SizedBox(
            height: 600,
            child: LazyConversationList<int>(
              listKey: const Key('test.reverseList.question'),
              slotId: 'test.question',
              scrollController: scrollController,
              onUserScroll: (_) => false,
              items: List.generate(13, (i) => i),
              sortKeyOf: (i) => i,
              itemBuilder: (context, item, _) {
                if (item == 12) {
                  return QuestionContextBlock(
                    questionId: 'Q-rev-ctx',
                    contextMarkdown: longMarkdown,
                    settled: false,
                  );
                }
                return SizedBox(height: 80, child: Text('Spacer $item'));
              },
              topHeader: const SizedBox.shrink(),
              hasMore: false,
              loadingMore: false,
              canTriggerLoadMore: () => false,
              readAnchor: () => anchor,
              writeAnchor: (next) => anchor = next,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final container = find.byKey(
        const Key('shell.questionCard.context.Q-rev-ctx'),
      );
      final toggle = find.byKey(
        const Key('shell.questionCard.contextToggle.Q-rev-ctx'),
      );
      final initialTop = tester.getRect(container).top;
      expect(initialTop, greaterThan(0.0));
      expect(initialTop, lessThan(400.0));

      // Expand: top stays pinned while bottom moves downward.
      await tester.tap(toggle);
      await tester.pump();
      var prevBottom = tester.getRect(container).bottom;
      for (var ms = 16; ms <= 300; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        final rect = tester.getRect(container);
        expect(
          rect.top,
          closeTo(initialTop, 1.5),
          reason: 'Top drifted at ${ms}ms ($initialTop -> ${rect.top})',
        );
        expect(
          rect.bottom,
          greaterThanOrEqualTo(prevBottom - 0.5),
          reason:
              'Bottom moved upward at ${ms}ms ($prevBottom -> ${rect.bottom})',
        );
        prevBottom = rect.bottom;
      }
      expect(tester.getRect(container).top, closeTo(initialTop, 1.5));
      expect(scrollController.offset, greaterThan(100.0));

      // Collapse from bottom after scrolling down past the card's top:
      // collapsed card lands cleanly inside the viewport.
      scrollController.jumpTo(0.0);
      await tester.pumpAndSettle();
      expect(tester.getRect(container).top, lessThan(0.0));
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      final collapsedRect = tester.getRect(container);
      expect(collapsedRect.top, greaterThanOrEqualTo(0.0));
      expect(collapsedRect.bottom, lessThanOrEqualTo(600.0));
    },
  );

  testWidgets(
    'AnimatedDisclosure inside reverse LazyConversationList keeps header top pinned during expand and collapse',
    (tester) async {
      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      ChatPaginationAnchor? anchor = const ChatPaginationAnchor(
        anchorSortKey: 12,
      );
      var expanded = false;
      late StateSetter setHostState;
      const headerKey = Key('rev.disclosure.header');
      const bodyKey = Key('rev.disclosure.body');

      await tester.pumpWidget(
        _host(
          SizedBox(
            height: 600,
            child: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return LazyConversationList<int>(
                  listKey: const Key('test.reverseList.disclosure'),
                  slotId: 'test.disclosure',
                  scrollController: scrollController,
                  onUserScroll: (_) => false,
                  items: List.generate(13, (i) => i),
                  sortKeyOf: (i) => i,
                  itemBuilder: (context, item, _) {
                    if (item == 12) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const SizedBox(
                            key: headerKey,
                            height: 40,
                            child: Text('Header'),
                          ),
                          AnimatedDisclosure(
                            expanded: expanded,
                            builder: (_) => const SizedBox(
                              key: bodyKey,
                              height: 260,
                              child: Text('Body'),
                            ),
                          ),
                        ],
                      );
                    }
                    return SizedBox(height: 80, child: Text('Spacer $item'));
                  },
                  topHeader: const SizedBox.shrink(),
                  hasMore: false,
                  loadingMore: false,
                  canTriggerLoadMore: () => false,
                  readAnchor: () => anchor,
                  writeAnchor: (next) => anchor = next,
                );
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final initialHeaderTop = tester.getRect(find.byKey(headerKey)).top;
      expect(initialHeaderTop, greaterThan(200.0));

      // Expand: header stays pinned, body unfolds downward.
      setHostState(() => expanded = true);
      await tester.pump();
      for (var ms = 16; ms <= 300; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          tester.getRect(find.byKey(headerKey)).top,
          closeTo(initialHeaderTop, 1.5),
          reason: 'Header drifted during expand at ${ms}ms',
        );
      }

      // Collapse while header is visible: header stays pinned.
      expect(
        tester.getRect(find.byKey(headerKey)).top,
        greaterThanOrEqualTo(0.0),
      );
      setHostState(() => expanded = false);
      await tester.pump();
      for (var ms = 16; ms <= 300; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          tester.getRect(find.byKey(headerKey)).top,
          closeTo(initialHeaderTop, 1.5),
          reason: 'Header drifted during collapse at ${ms}ms',
        );
      }
      await tester.pumpAndSettle();
      expect(find.byKey(bodyKey), findsNothing);
      expect(
        tester.getRect(find.byKey(headerKey)).top,
        closeTo(initialHeaderTop, 1.5),
      );
    },
  );

  testWidgets(
    'ChildReportReceiptTile inside reverse LazyConversationList expands downward in both forward and reverse slivers',
    (tester) async {
      final reportText = List.generate(
        18,
        (i) => 'Line ${i + 1}: child report verification output paragraph.',
      ).join('\n\n');
      final reportItem = ConversationItemView(
        id: 12,
        speaker: 'role',
        author: 'Orchestrator',
        role: 'Orchestrator',
        origin: ConversationOrigin.childReport,
        originMeta: const ConversationOriginMeta(
          stepKey: 's3w',
          summary: 'S3w PASS',
        ),
        status: 'ready',
        text: reportText,
        at: DateTime.now().millisecondsSinceEpoch,
      );

      // Part A: forward sliver (anchorSortKey == 12).
      final forwardCtrl = ScrollController();
      addTearDown(forwardCtrl.dispose);
      ChatPaginationAnchor? forwardAnchor = const ChatPaginationAnchor(
        anchorSortKey: 12,
      );

      await tester.pumpWidget(
        _host(
          SizedBox(
            height: 600,
            child: LazyConversationList<int>(
              listKey: const Key('test.reverseList.childReport.forward'),
              slotId: 'test.childReport.forward',
              scrollController: forwardCtrl,
              onUserScroll: (_) => false,
              items: List.generate(17, (i) => i),
              sortKeyOf: (i) => i,
              itemBuilder: (context, item, _) {
                if (item == 12) {
                  return ChildReportReceiptTile(item: reportItem);
                }
                return SizedBox(height: 80, child: Text('Spacer $item'));
              },
              topHeader: const SizedBox.shrink(),
              hasMore: false,
              loadingMore: false,
              canTriggerLoadMore: () => false,
              readAnchor: () => forwardAnchor,
              writeAnchor: (next) => forwardAnchor = next,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Scroll so the receipt sits mid-viewport, like the reported screenshot.
      forwardCtrl.jumpTo(-150.0);
      await tester.pumpAndSettle();

      final toggle = find.byKey(
        const Key('shell.conversation.childReport.toggle.12'),
      );
      final tile = find.byKey(const Key('shell.conversation.childReport.12'));
      final body = find.byKey(
        const Key('shell.conversation.childReport.body.12'),
      );
      final initialTop = tester.getRect(toggle).top;
      expect(initialTop, greaterThan(50.0));
      expect(initialTop, lessThan(450.0));

      await tester.tap(toggle);
      await tester.pump();
      var prevBottom = tester.getRect(tile).bottom;
      for (var ms = 16; ms <= 300; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        final toggleRect = tester.getRect(toggle);
        final tileRect = tester.getRect(tile);
        expect(
          toggleRect.top,
          closeTo(initialTop, 1.5),
          reason: 'Forward sliver toggle top drifted at ${ms}ms',
        );
        expect(
          tileRect.bottom,
          greaterThanOrEqualTo(prevBottom - 0.5),
          reason: 'Forward sliver tile bottom moved upward at ${ms}ms',
        );
        prevBottom = tileRect.bottom;
      }
      expect(tester.getRect(toggle).top, closeTo(initialTop, 1.5));
      expect(body, findsOneWidget);

      // Collapse while header is visible: top stays pinned until body unmounts.
      await tester.tap(toggle);
      await tester.pump();
      for (var ms = 16; ms <= 300; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        if (body.evaluate().isEmpty) break;
        expect(
          tester.getRect(toggle).top,
          closeTo(initialTop, 1.5),
          reason:
              'Forward sliver toggle top drifted during collapse at ${ms}ms',
        );
      }
      await tester.pumpAndSettle();
      expect(body, findsNothing);
      expect(tester.getRect(toggle).top, closeTo(initialTop, 1.5));

      // Part B: reverse sliver (anchorSortKey: 11, item 12 in newerItems).
      final reverseCtrl = ScrollController();
      addTearDown(reverseCtrl.dispose);
      ChatPaginationAnchor? reverseAnchor = const ChatPaginationAnchor(
        anchorSortKey: 11,
      );

      await tester.pumpWidget(
        _host(
          SizedBox(
            height: 600,
            child: LazyConversationList<int>(
              key: const ValueKey('rev-part-b'),
              listKey: const Key('test.reverseList.childReport.reverse'),
              slotId: 'test.childReport.reverse',
              scrollController: reverseCtrl,
              onUserScroll: (_) => false,
              items: List.generate(13, (i) => i),
              sortKeyOf: (i) => i,
              itemBuilder: (context, item, _) {
                if (item == 12) {
                  return ChildReportReceiptTile(item: reportItem);
                }
                return SizedBox(height: 80, child: Text('Spacer $item'));
              },
              topHeader: const SizedBox.shrink(),
              hasMore: false,
              loadingMore: false,
              canTriggerLoadMore: () => false,
              readAnchor: () => reverseAnchor,
              writeAnchor: (next) => reverseAnchor = next,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      reverseCtrl.jumpTo(reverseCtrl.position.minScrollExtent);
      await tester.pumpAndSettle();
      final revInitialTop = tester.getRect(toggle).top;
      await tester.tap(toggle);
      await tester.pump();
      prevBottom = tester.getRect(tile).bottom;
      for (var ms = 16; ms <= 300; ms += 16) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          tester.getRect(toggle).top,
          closeTo(revInitialTop, 1.5),
          reason: 'Reverse sliver toggle top drifted at ${ms}ms',
        );
        expect(
          tester.getRect(tile).bottom,
          greaterThanOrEqualTo(prevBottom - 0.5),
          reason: 'Reverse sliver tile bottom moved upward at ${ms}ms',
        );
        prevBottom = tester.getRect(tile).bottom;
      }
      expect(body, findsOneWidget);
    },
  );
}
