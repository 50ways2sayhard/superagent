import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/widgets/uniform_selection_area.dart';
import 'package:superagent_gui/core/widgets/quote_intent_scope.dart';
import 'package:superagent_gui/core/models/composer_reply_target.dart';

import 'support/gestures.dart';

void _noopQuote(String selectedText, {ComposerReplyTarget? target}) {}

void main() {
  // macOS right-click selects the word under the cursor before showing the
  // toolbar, which gives a deterministic non-empty selection in tests. The
  // override must be restored via addTearDown (flutter_test verifies debug
  // vars before group tearDowns run).
  // Note: the override must be reset before the test body ends —
  // flutter_test verifies debug vars before addTearDown callbacks run.
  void useMacOsSelection() {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
  }

  testWidgets('quote button appears in the context menu and reports the '
      'normalized selection', (tester) async {
    useMacOsSelection();
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final quoted = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuoteIntentScope(
            handleQuote: (text, {target}) => quoted.add(text),
            child: const Center(
              child: SizedBox(
                width: 400,
                child: UniformSelectionArea(
                  child: Text('hello world quote me please'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await rightClickOn(
      tester,
      tester.getCenter(find.text('hello world quote me please')),
    );
    await tester.pumpAndSettle();

    expect(find.text('引用'), findsOneWidget);

    await tester.tap(find.text('引用'));
    await tester.pumpAndSettle();

    expect(quoted, hasLength(1));
    expect(quoted.single, isNotEmpty);
    expect(quoted.single, isNot(contains('\n')));
    // The toolbar is dismissed after quoting.
    expect(find.text('引用'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('no quote button when QuoteIntentScope is absent', (
    tester,
  ) async {
    useMacOsSelection();
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: UniformSelectionArea(
                child: Text('hello world quote me please'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await rightClickOn(
      tester,
      tester.getCenter(find.text('hello world quote me please')),
    );
    await tester.pumpAndSettle();

    expect(find.text('引用'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('quote bubble appears after a drag selection ends and quoting '
      'reports the selection', (tester) async {
    useMacOsSelection();
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final quoted = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuoteIntentScope(
            handleQuote: (text, {target}) => quoted.add(text),
            child: const Center(
              child: SizedBox(
                width: 400,
                child: UniformSelectionArea(
                  child: Text('hello world quote me please'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final center = tester.getCenter(find.text('hello world quote me please'));
    final gesture = await tester.startGesture(
      center - const Offset(75, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(center + const Offset(60, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump();

    expect(find.text('引用'), findsOneWidget);

    await tester.tap(find.text('引用'));
    await tester.pump();
    await tester.pump();

    expect(quoted, hasLength(1));
    expect(quoted.single, contains("quote"));
    expect(find.text('引用'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('no quote bubble after a drag selection when QuoteIntentScope '
      'is absent', (tester) async {
    useMacOsSelection();
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: UniformSelectionArea(
                child: Text('hello world quote me please'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final center = tester.getCenter(find.text('hello world quote me please'));
    final gesture = await tester.startGesture(
      center - const Offset(75, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(center + const Offset(60, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump();

    expect(find.text('引用'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'quote reports the structured reply target from QuoteSourceScope',
    (tester) async {
      useMacOsSelection();
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const target = ComposerReplyTarget(
        conversationId: 42,
        ticketId: 'T-1',
        author: 'coder',
        preview: 'hello world quote me please',
        defaultFork: false,
        isFork: false,
      );
      final quoted = <String>[];
      ComposerReplyTarget? seenTarget;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: QuoteIntentScope(
              handleQuote: (text, {target}) {
                quoted.add(text);
                seenTarget = target;
              },
              child: const Center(
                child: SizedBox(
                  width: 400,
                  child: QuoteSourceScope(
                    target: target,
                    child: UniformSelectionArea(
                      child: Text('hello world quote me please'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await rightClickOn(
        tester,
        tester.getCenter(find.text('hello world quote me please')),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('引用').first);
      await tester.pumpAndSettle();

      expect(quoted, hasLength(1));
      expect(seenTarget, equals(target));
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('chip survives transient empty selection reports but is removed '
      'once the selection stays collapsed', (tester) async {
    useMacOsSelection();
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuoteIntentScope(
            handleQuote: (text, {target}) {},
            child: const Center(
              child: SizedBox(
                width: 400,
                child: UniformSelectionArea(
                  child: Text('hello world quote me please'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final center = tester.getCenter(find.text('hello world quote me please'));
    final gesture = await tester.startGesture(
      center - const Offset(75, 0),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(center + const Offset(60, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump();
    expect(find.text('引用'), findsOneWidget);

    // Simulate the transient empty-selection noise rebuilds produce: the
    // registrar reports nothing selected for a moment even though the user
    // has not collapsed the selection.
    final state = tester.state(find.byType(UniformSelectionArea)) as dynamic;
    final registrar = state.debugRegistrar as UniformSelectionRegistrar;
    registrar.debugSimulateTransientEmpty = true;
    registrar.notifyNow();
    await tester.pump();
    // The noise passes before the frame-based re-evaluation runs.
    registrar.debugSimulateTransientEmpty = false;
    await tester.pump();
    await tester.pump();
    expect(
      find.text('引用'),
      findsOneWidget,
      reason: 'transient empty reports must not kill the chip',
    );

    // A genuinely collapsed selection (empty across consecutive frames)
    // still removes the chip.
    registrar.debugSimulateTransientEmpty = true;
    registrar.notifyNow();
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(find.text('引用'), findsNothing);
    registrar.debugSimulateTransientEmpty = false;
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the copy menu item copies the newline-joined multi-line '
      'selection verbatim', (tester) async {
    // Windows right-click keeps an active selection the click lands on,
    // unlike macOS which re-selects the clicked word and would collapse the
    // multi-line drag selection before the menu opens.
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );

    const line1 = 'alpha bravo charlie delta echo';
    const line2 = 'foxtrot golf hotel india juliet';
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: QuoteIntentScope(
            handleQuote: _noopQuote,
            child: Center(
              child: SizedBox(
                width: 400,
                child: UniformSelectionArea(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(line1, key: Key('copyTest.line1')),
                      Text(line2, key: Key('copyTest.line2')),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Same glyph-box trick as the file-browser drag test: quarter points
    // inside a glyph box snap the caret to deterministic sides of the
    // character regardless of test-font metrics. Drag from just before
    // line1[6] ('bravo') to just after line2[7] — the space following
    // 'foxtrot', kept in the expectation below on purpose: verbatim copy
    // must preserve it, proving the copy path skips quote normalization.
    Offset charPoint(Finder finder, int charIndex, double fraction) {
      // The keyed Text widget's first render descendant is the mouse-cursor
      // MouseRegion wrapper; the paragraph lives on the inner RichText.
      final richText = find.descendant(
        of: finder,
        matching: find.byType(RichText),
      );
      expect(richText, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(richText);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: charIndex, extentOffset: charIndex + 1),
      );
      expect(boxes, isNotEmpty);
      final box = boxes.first;
      return paragraph.localToGlobal(
        Offset(
          box.left + (box.right - box.left) * fraction,
          (box.top + box.bottom) / 2,
        ),
      );
    }

    final line1Finder = find.byKey(const Key('copyTest.line1'));
    final line2Finder = find.byKey(const Key('copyTest.line2'));
    final gesture = await tester.startGesture(
      charPoint(line1Finder, 6, 0.25),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(charPoint(line2Finder, 7, 0.75));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump();

    // Right-click inside the active selection: Windows keeps the selection
    // and opens the toolbar. The point sits inside the selected fragment of
    // line 1 (character 10 is between the drag edges).
    await rightClickOn(tester, charPoint(line1Finder, 10, 0.5));
    await tester.pumpAndSettle();

    expect(find.text('Copy'), findsOneWidget);
    await tester.tap(find.text('Copy'));
    await tester.pumpAndSettle();

    // Verbatim copy: newline-joined across the two visual lines, no quote
    // normalization (the trailing space after 'foxtrot' survives), no glue
    // concatenation.
    expect(copied, 'bravo charlie delta echo\nfoxtrot ');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('side-by-side leaves on one visual line are joined without a '
      'newline', (tester) async {
    useMacOsSelection();
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final quoted = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: QuoteIntentScope(
            handleQuote: (text, {target}) => quoted.add(text),
            child: const Center(
              child: SizedBox(
                width: 400,
                child: UniformSelectionArea(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('abcdefgh', key: Key('inlineTest.left')),
                      Text('ijklmnop', key: Key('inlineTest.right')),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Offset charPoint(Finder finder, int charIndex, double fraction) {
      final richText = find.descendant(
        of: finder,
        matching: find.byType(RichText),
      );
      expect(richText, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(richText);
      final boxes = paragraph.getBoxesForSelection(
        TextSelection(baseOffset: charIndex, extentOffset: charIndex + 1),
      );
      expect(boxes, isNotEmpty);
      final box = boxes.first;
      return paragraph.localToGlobal(
        Offset(
          box.left + (box.right - box.left) * fraction,
          (box.top + box.bottom) / 2,
        ),
      );
    }

    // Drag from just before left[2] ('c') to just after right[3] ('l'): the
    // two leaves sit on one visual line, so the join must NOT insert a
    // newline between them — their vertical centers coincide.
    final leftFinder = find.byKey(const Key('inlineTest.left'));
    final rightFinder = find.byKey(const Key('inlineTest.right'));
    final gesture = await tester.startGesture(
      charPoint(leftFinder, 2, 0.25),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.moveTo(charPoint(rightFinder, 3, 0.75));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump();

    expect(find.text('引用'), findsOneWidget);
    await tester.tap(find.text('引用'));
    await tester.pump();
    await tester.pump();

    expect(quoted, hasLength(1));
    expect(quoted.single, 'cdefghijkl');
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('selection highlight paints in the foreground so opaque content '
      'backgrounds cannot cover it', (tester) async {
    // Markdown code blocks (and inline-code spans) paint their own opaque
    // backgrounds inside the selectable subtree. A background painter is
    // invisible wherever those cover it — the uniform highlight must be a
    // CustomPaint foregroundPainter so it composites over them. Regression
    // pin for the missing selection highlight in code blocks.
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              child: UniformSelectionArea(child: Text('some selectable text')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final paintFinder = find.descendant(
      of: find.byType(UniformSelectionArea),
      matching: find.byType(CustomPaint),
    );
    expect(paintFinder, findsWidgets);
    final paints = tester
        .widgetList<CustomPaint>(paintFinder)
        .where((paint) => paint.key != null);
    expect(paints, hasLength(1));
    final paint = paints.single;
    expect(paint.foregroundPainter, isA<UniformSelectionPainter>());
    final painter = paint.foregroundPainter! as UniformSelectionPainter;
    expect(painter.color, const Color(0x59539AF8));
    expect(paint.painter, isNull);
  });

  testWidgets(
    'keyboard Ctrl+C copies multi-line selection with newlines even without QuoteIntentScope',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      const line1 = 'alpha bravo charlie delta echo';
      const line2 = 'foxtrot golf hotel india juliet';
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 400,
                child: UniformSelectionArea(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(line1, key: Key('kbdCopy.line1')),
                      Text(line2, key: Key('kbdCopy.line2')),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      Offset charPoint(Finder finder, int charIndex, double fraction) {
        final richText = find.descendant(
          of: finder,
          matching: find.byType(RichText),
        );
        final paragraph = tester.renderObject<RenderParagraph>(richText);
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: charIndex, extentOffset: charIndex + 1),
        );
        final box = boxes.first;
        return paragraph.localToGlobal(
          Offset(
            box.left + (box.right - box.left) * fraction,
            (box.top + box.bottom) / 2,
          ),
        );
      }

      final line1Finder = find.byKey(const Key('kbdCopy.line1'));
      final line2Finder = find.byKey(const Key('kbdCopy.line2'));
      final gesture = await tester.startGesture(
        charPoint(line1Finder, 6, 0.25),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveTo(charPoint(line2Finder, 7, 0.75));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(copied, 'bravo charlie delta echo\nfoxtrot ');
    },
  );

  testWidgets(
    'selectedPlainText orders virtualized ListView rows visually after scrolling up',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final scrollController = ScrollController();
      addTearDown(scrollController.dispose);
      final quoted = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: QuoteIntentScope(
              handleQuote: (text, {target}) => quoted.add(text),
              child: Center(
                child: SizedBox(
                  width: 400,
                  height: 200,
                  child: UniformSelectionArea(
                    child: Builder(
                      builder: (context) {
                        final registrar = SelectionContainer.maybeOf(context);
                        return ListView.builder(
                          controller: scrollController,
                          scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                          itemCount: 60,
                          itemBuilder: (context, index) {
                            final row = SizedBox(
                              height: 24,
                              child: Text(
                                'row-${index.toString().padLeft(2, '0')} payload text',
                                key: ValueKey<String>('virt.row.$index'),
                              ),
                            );
                            return registrar == null
                                ? row
                                : SelectionRegistrarScope(
                                    registrar: registrar,
                                    child: row,
                                  );
                          },
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Jump to bottom first so later rows (52..59) mount before earlier rows.
      scrollController.jumpTo(scrollController.position.maxScrollExtent);
      await tester.pumpAndSettle();

      // Scroll up by 3 rows so rows 49..51 mount AFTER rows 52..56.
      scrollController.jumpTo(scrollController.position.maxScrollExtent - 72);
      await tester.pumpAndSettle();

      final upperRow = find.byKey(const ValueKey<String>('virt.row.50'));
      final lowerRow = find.byKey(const ValueKey<String>('virt.row.53'));
      expect(upperRow, findsOneWidget);
      expect(lowerRow, findsOneWidget);

      final upperRect = tester.getRect(upperRow);
      final lowerRect = tester.getRect(lowerRow);
      final gesture = await tester.startGesture(
        Offset(upperRect.left + 2, upperRect.center.dy),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await gesture.moveTo(Offset(lowerRect.right - 2, lowerRect.center.dy));
      await tester.pump();
      await gesture.up();
      await tester.pump();
      await tester.pump();

      // Keyboard Ctrl+C must preserve visual top-to-bottom order and newlines.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(
        copied,
        'row-50 payload text\n'
        'row-51 payload text\n'
        'row-52 payload text\n'
        'row-53 payload text',
      );

      // Right-click quote must also preserve visual top-to-bottom order.
      await rightClickOn(tester, upperRect.center);
      await tester.pumpAndSettle();
      expect(find.text('引用'), findsOneWidget);
      await tester.tap(find.text('引用'));
      await tester.pumpAndSettle();

      expect(quoted, [
        'row-50 payload text\n'
            'row-51 payload text\n'
            'row-52 payload text\n'
            'row-53 payload text',
      ]);
    },
  );

  testWidgets(
    'CopySelectionTextIntent passes through when selection is empty or focus is in a nested EditableText',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      final textController = TextEditingController(text: 'editable field text');
      addTearDown(textController.dispose);
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 400,
                child: UniformSelectionArea(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('outer static text'),
                      TextField(
                        key: const Key('nested.textField'),
                        controller: textController,
                        focusNode: focusNode,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // With empty selection and no EditableText focused, Ctrl+C is disabled
      // and must not write to the clipboard.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(copied, isNull);

      // Focus the nested TextField, select text inside it, and press Ctrl+C:
      // UniformSelectionArea must defer to EditableText's default copy action.
      focusNode.requestFocus();
      await tester.pumpAndSettle();
      textController.selection = const TextSelection(
        baseOffset: 0,
        extentOffset: 8,
      );
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(copied, 'editable');
    },
  );

  group('normalizeQuotedSelection', () {
    test('trims per-line trailing whitespace and outer blank lines', () {
      expect(normalizeQuotedSelection('\n\n  hello  \n\n'), 'hello');
    });

    test('collapses 3+ newlines to a single blank line', () {
      expect(normalizeQuotedSelection('a\n\n\n\nb'), 'a\n\nb');
    });

    test('preserves multi-line content order', () {
      expect(normalizeQuotedSelection('a\nb\nc'), 'a\nb\nc');
    });

    test('empty input stays empty', () {
      expect(normalizeQuotedSelection('   \n\n  '), '');
    });
  });
}
