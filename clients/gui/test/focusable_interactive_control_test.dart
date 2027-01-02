import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/conversation_scroll_to_bottom_button.dart';
import 'package:superagent_gui/core/widgets/editorial_card_primitives.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
import 'package:superagent_gui/core/widgets/layout_primitives.dart';
import 'package:superagent_gui/features/conversation/ui/telegram_widgets.dart';

Widget _wrapTestApp(
  Widget child, {
  Brightness brightness = Brightness.light,
  bool disableAnimations = false,
}) {
  final isDark = brightness == Brightness.dark;
  final theme = ThemeData(
    brightness: brightness,
    extensions: [isDark ? AppVisualTokens.dark : AppVisualTokens.light],
  );
  final fTheme = isDark
      ? systemCjkDarkDesktopTheme
      : systemCjkLightDesktopTheme;
  Widget body = MaterialApp(
    theme: theme,
    home: AppTheme(
      data: fTheme,
      child: Scaffold(body: Center(child: child)),
    ),
  );
  if (disableAnimations) {
    body = MediaQuery(
      data: const MediaQueryData(disableAnimations: true),
      child: body,
    );
  }
  return body;
}

DecoratedBox? _findForegroundFocusRing(WidgetTester tester, Finder scope) {
  final decoratedBoxes = tester.widgetList<DecoratedBox>(
    find.descendant(of: scope, matching: find.byType(DecoratedBox)),
  );
  for (final box in decoratedBoxes) {
    if (box.position == DecorationPosition.foreground) {
      return box;
    }
  }
  return null;
}

void main() {
  group('FocusableInteractiveControl', () {
    testWidgets(
      'supports Tab focus traversal, Enter/Space activation, and skips disabled controls',
      (tester) async {
        var firstTaps = 0;
        var disabledTaps = 0;
        var secondTaps = 0;

        await tester.pumpWidget(
          _wrapTestApp(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FocusableInteractiveControl(
                  key: const Key('control.first'),
                  onTap: () => firstTaps++,
                  child: const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text('First'),
                  ),
                ),
                FocusableInteractiveControl(
                  key: const Key('control.disabled'),
                  enabled: false,
                  onTap: () => disabledTaps++,
                  child: const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text('Disabled'),
                  ),
                ),
                FocusableInteractiveControl(
                  key: const Key('control.second'),
                  onTap: () => secondTaps++,
                  child: const Padding(
                    padding: EdgeInsets.all(8),
                    child: Text('Second'),
                  ),
                ),
              ],
            ),
          ),
        );

        // Tab to first control and activate with Enter.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(firstTaps, 1);
        expect(disabledTaps, 0);
        expect(secondTaps, 0);

        // Activate first control again with Space.
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(firstTaps, 2);

        // Next Tab skips disabled control and moves directly to second.
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(disabledTaps, 0);
        expect(secondTaps, 1);

        // Tapping disabled control does nothing.
        await tester.tap(find.byKey(const Key('control.disabled')));
        await tester.pump();
        expect(disabledTaps, 0);
      },
    );

    for (final brightness in [Brightness.light, Brightness.dark]) {
      testWidgets(
        'paints 2px inner AppVisualTokens.borderFocus ring without layout shift ($brightness)',
        (tester) async {
          final expectedTokens = brightness == Brightness.dark
              ? AppVisualTokens.dark
              : AppVisualTokens.light;
          const key = Key('control.ring');
          final radius = BorderRadius.circular(10);

          await tester.pumpWidget(
            _wrapTestApp(
              brightness: brightness,
              FocusableInteractiveControl(
                key: key,
                borderRadius: radius,
                onTap: () {},
                child: const SizedBox(
                  width: 120,
                  height: 36,
                  child: Center(child: Text('Action')),
                ),
              ),
            ),
          );

          final sizeBefore = tester.getSize(find.byKey(key));
          expect(_findForegroundFocusRing(tester, find.byKey(key)), isNull);

          // Focus via keyboard Tab -> enters traditional highlight mode.
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();

          final sizeAfter = tester.getSize(find.byKey(key));
          expect(sizeAfter, sizeBefore);

          final ring = _findForegroundFocusRing(tester, find.byKey(key));
          expect(ring, isNotNull);
          final decoration = ring!.decoration as BoxDecoration;
          expect(decoration.borderRadius, radius);
          expect(decoration.shape, BoxShape.rectangle);
          final border = decoration.border! as Border;
          expect(border.top.color, expectedTokens.borderFocus);
          expect(border.top.width, 2.0);
          expect(border.top.strokeAlign, BorderSide.strokeAlignInside);
        },
      );
    }

    testWidgets('supports circular focus ring shape', (tester) async {
      const key = Key('control.circle');
      await tester.pumpWidget(
        _wrapTestApp(
          FocusableInteractiveControl(
            key: key,
            shape: BoxShape.circle,
            onTap: () {},
            child: const SizedBox(width: 32, height: 32),
          ),
        ),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();

      final ring = _findForegroundFocusRing(tester, find.byKey(key));
      expect(ring, isNotNull);
      final decoration = ring!.decoration as BoxDecoration;
      expect(decoration.shape, BoxShape.circle);
      expect(decoration.borderRadius, isNull);
    });

    testWidgets(
      'tracks pointer hover via MouseRegion regardless of highlight mode',
      (tester) async {
        final hoverHistory = <bool>[];
        bool? builderHovered;

        await tester.pumpWidget(
          _wrapTestApp(
            FocusableInteractiveControl(
              key: const Key('control.hover'),
              onHoverChanged: hoverHistory.add,
              onTap: () {},
              builder: (context, hovered, focused) {
                builderHovered = hovered;
                return SizedBox(
                  width: 80,
                  height: 32,
                  child: Center(child: Text(hovered ? 'Hovered' : 'Idle')),
                );
              },
            ),
          ),
        );

        expect(builderHovered, isFalse);
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        addTearDown(mouse.removePointer);
        await mouse.addPointer(location: Offset.zero);
        await tester.pump();

        await mouse.moveTo(
          tester.getCenter(find.byKey(const Key('control.hover'))),
        );
        await tester.pump();
        expect(hoverHistory, [true]);
        expect(builderHovered, isTrue);

        await mouse.moveTo(Offset.zero);
        await tester.pump();
        expect(hoverHistory, [true, false]);
        expect(builderHovered, isFalse);
      },
    );

    testWidgets(
      'exposes Semantics role, label, enabled, selected, expanded, and onTap',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapTestApp(
              FocusableInteractiveControl(
                key: const Key('control.semantics'),
                semanticLabel: 'Toggle section',
                selected: true,
                expanded: true,
                onTap: () {},
                child: const Text('Ignored inner text'),
              ),
            ),
          );

          final node = tester.getSemantics(
            find.byKey(const Key('control.semantics')),
          );
          final data = node.getSemanticsData();
          expect(data.label, 'Toggle section');
          expect(data.flagsCollection.isButton, isTrue);
          expect(data.flagsCollection.isSelected, Tristate.isTrue);
          expect(data.flagsCollection.isExpanded, Tristate.isTrue);
          expect(data.flagsCollection.isEnabled, Tristate.isTrue);
          expect(data.hasAction(SemanticsAction.tap), isTrue);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'respects MediaQuery disableAnimations for transitionDuration',
      (tester) async {
        late Duration reducedDuration;
        late Duration normalDuration;

        await tester.pumpWidget(
          _wrapTestApp(
            disableAnimations: true,
            Builder(
              builder: (context) {
                reducedDuration =
                    FocusableInteractiveControl.transitionDuration(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(reducedDuration, Duration.zero);

        await tester.pumpWidget(
          _wrapTestApp(
            disableAnimations: false,
            Builder(
              builder: (context) {
                normalDuration = FocusableInteractiveControl.transitionDuration(
                  context,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        );
        expect(normalDuration, const Duration(milliseconds: 140));
      },
    );

    testWidgets(
      'sibling interactive controls focus independently without duplicate callbacks',
      (tester) async {
        var primaryCount = 0;
        var clearCount = 0;

        await tester.pumpWidget(
          _wrapTestApp(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FocusableInteractiveControl(
                  key: const Key('pill.primary'),
                  onTap: () => primaryCount++,
                  child: const Padding(
                    padding: EdgeInsets.all(6),
                    child: Text('Project A'),
                  ),
                ),
                FocusableInteractiveControl(
                  key: const Key('pill.clear'),
                  semanticLabel: 'Clear project scope',
                  onTap: () => clearCount++,
                  child: const Padding(
                    padding: EdgeInsets.all(6),
                    child: Icon(Icons.close, size: 12),
                  ),
                ),
              ],
            ),
          ),
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(primaryCount, 1);
        expect(clearCount, 0);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(primaryCount, 1);
        expect(clearCount, 1);
      },
    );

    testWidgets(
      'enforces 24x24px minimum target size by default, centers compact children, and captures corner taps',
      (tester) async {
        var taps = 0;
        await tester.pumpWidget(
          _wrapTestApp(
            FocusableInteractiveControl(
              key: const Key('control.minTarget.default'),
              semanticLabel: 'Compact action',
              onTap: () => taps++,
              child: const SizedBox(
                key: Key('control.minTarget.inner'),
                width: 12,
                height: 12,
              ),
            ),
          ),
        );

        final outerRect = tester.getRect(
          find.byKey(const Key('control.minTarget.default')),
        );
        final innerRect = tester.getRect(
          find.byKey(const Key('control.minTarget.inner')),
        );
        expect(outerRect.width, AppVisualTokens.minTargetSize);
        expect(outerRect.height, AppVisualTokens.minTargetSize);
        expect(innerRect.center, outerRect.center);

        // Tap inside the outer 24x24 hit area but outside the 12x12 visual child.
        await tester.tapAt(outerRect.topLeft + const Offset(2, 2));
        await tester.pump();
        expect(taps, 1);
      },
    );

    testWidgets(
      'supports enforceMinTargetSize opt-out and custom targetAlignment',
      (tester) async {
        await tester.pumpWidget(
          _wrapTestApp(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                FocusableInteractiveControl(
                  key: const Key('control.minTarget.optOut'),
                  enforceMinTargetSize: false,
                  onTap: () {},
                  child: const SizedBox(width: 14, height: 14),
                ),
                const SizedBox(width: 8),
                FocusableInteractiveControl(
                  key: const Key('control.minTarget.aligned'),
                  targetAlignment: Alignment.centerLeft,
                  onTap: () {},
                  child: const SizedBox(
                    key: Key('control.minTarget.alignedInner'),
                    width: 12,
                    height: 12,
                  ),
                ),
              ],
            ),
          ),
        );

        expect(
          tester.getSize(find.byKey(const Key('control.minTarget.optOut'))),
          const Size(14, 14),
        );

        final alignedOuter = tester.getRect(
          find.byKey(const Key('control.minTarget.aligned')),
        );
        final alignedInner = tester.getRect(
          find.byKey(const Key('control.minTarget.alignedInner')),
        );
        expect(alignedOuter.width, AppVisualTokens.minTargetSize);
        expect(alignedOuter.height, AppVisualTokens.minTargetSize);
        expect(alignedInner.left, alignedOuter.left);
        expect(alignedInner.center.dy, alignedOuter.center.dy);
      },
    );

    testWidgets(
      'preserves full stretched width inside CrossAxisAlignment.stretch columns',
      (tester) async {
        await tester.pumpWidget(
          _wrapTestApp(
            SizedBox(
              width: 240,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  FocusableInteractiveControl(
                    key: const Key('control.stretched'),
                    onTap: () {},
                    child: Container(
                      key: const Key('control.stretched.inner'),
                      height: 16,
                      alignment: Alignment.centerLeft,
                      child: const Text('Full width row'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

        final outerSize = tester.getSize(
          find.byKey(const Key('control.stretched')),
        );
        final innerSize = tester.getSize(
          find.byKey(const Key('control.stretched.inner')),
        );
        expect(outerSize.width, 240.0);
        expect(outerSize.height, AppVisualTokens.minTargetSize);
        expect(innerSize.width, 240.0);
        expect(innerSize.height, 16.0);
      },
    );
  });

  group('Migrated shared primitives keyboard accessibility', () {
    testWidgets(
      'SegmentedPillControl supports Tab focus, Enter/Space selection, focus ring, and Semantics',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          var selected = 'a';

          await tester.pumpWidget(
            _wrapTestApp(
              StatefulBuilder(
                builder: (context, setState) => SegmentedPillControl<String>(
                  selected: selected,
                  onSelected: (v) => setState(() => selected = v),
                  items: const [
                    SegmentedPillItem(
                      value: 'a',
                      label: 'Kanban',
                      key: Key('seg.a'),
                    ),
                    SegmentedPillItem(
                      value: 'b',
                      label: 'List',
                      key: Key('seg.b'),
                    ),
                  ],
                ),
              ),
            ),
          );

          // Tab to first option -> focus ring visible.
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(
            _findForegroundFocusRing(tester, find.byKey(const Key('seg.a'))),
            isNotNull,
          );

          // Tab to second option and select via Space.
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(
            _findForegroundFocusRing(tester, find.byKey(const Key('seg.b'))),
            isNotNull,
          );
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pump();
          expect(selected, 'b');

          final nodeB = tester.getSemantics(find.byKey(const Key('seg.b')));
          expect(
            nodeB.getSemanticsData().flagsCollection.isSelected,
            Tristate.isTrue,
          );
          expect(nodeB.getSemanticsData().flagsCollection.isButton, isTrue);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'UnderlineFilterTab, ConversationScrollToBottomButton, and TelegramReplyQuote support keyboard activation',
      (tester) async {
        var tabCount = 0;
        var scrollBottomCount = 0;
        var quoteCount = 0;

        await tester.pumpWidget(
          _wrapTestApp(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                UnderlineFilterTab(
                  key: const Key('prim.tab'),
                  label: 'Details',
                  selected: true,
                  onTap: () => tabCount++,
                ),
                const SizedBox(height: 8),
                ConversationScrollToBottomButton(
                  key: const Key('prim.scrollBottom'),
                  unread: true,
                  onTap: () => scrollBottomCount++,
                ),
                const SizedBox(height: 8),
                TelegramReplyQuote(
                  quoteKey: const Key('prim.quote'),
                  author: 'Alice',
                  preview: 'Quoted message',
                  onTap: () => quoteCount++,
                ),
              ],
            ),
          ),
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.space);
        await tester.pump();
        expect(tabCount, 1);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(scrollBottomCount, 1);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(quoteCount, 1);
      },
    );

    testWidgets(
      'FocusableInteractiveControl forwards onTapUp and vertical drag callbacks while honoring enabled',
      (tester) async {
        Offset? lastTapLocal;
        var dragStarts = 0;
        var dragDeltaY = 0.0;
        var dragEnds = 0;

        await tester.pumpWidget(
          _wrapTestApp(
            Center(
              child: FocusableInteractiveControl(
                key: const Key('track.control'),
                button: false,
                semanticLabel: '轨道控件',
                onTap: null,
                onTapUp: (details) => lastTapLocal = details.localPosition,
                onVerticalDragStart: (_) => dragStarts++,
                onVerticalDragUpdate: (details) =>
                    dragDeltaY += details.delta.dy,
                onVerticalDragEnd: (_) => dragEnds++,
                child: const SizedBox(width: 24, height: 120),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final finder = find.byKey(const Key('track.control'));
        final rect = tester.getRect(finder);
        expect(rect.width, greaterThanOrEqualTo(AppVisualTokens.minTargetSize));

        await tester.tapAt(Offset(rect.center.dx, rect.top + 16));
        await tester.pump();
        expect(lastTapLocal, isNotNull);
        expect(lastTapLocal!.dy, closeTo(16.0, 1.0));

        await tester.drag(finder, const Offset(0, -40));
        await tester.pump();
        expect(dragStarts, 1);
        expect(dragDeltaY, lessThan(-10.0));
        expect(dragEnds, 1);
      },
    );
  });

  group('EditorialGhostAction', () {
    testWidgets(
      'exposes button semantics, keyboard focus ring, and Enter/Space activation',
      (tester) async {
        final handle = tester.ensureSemantics();
        var taps = 0;
        try {
          await tester.pumpWidget(
            _wrapTestApp(
              EditorialGhostAction(
                key: const Key('ghost.action'),
                icon: LucideIcons.quote,
                label: '引用',
                onTap: () => taps++,
              ),
            ),
          );
          await tester.pumpAndSettle();

          final finder = find.byKey(const Key('ghost.action'));
          final node = tester.getSemantics(finder);
          expect(node.flagsCollection.isButton, isTrue);
          expect(node.label, '引用');
          expect(
            node.getSemanticsData().hasAction(SemanticsAction.tap),
            isTrue,
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
          expect(_findForegroundFocusRing(tester, finder), isNotNull);

          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pump();
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
          await tester.pump();
          expect(taps, 2);
        } finally {
          handle.dispose();
        }
      },
    );

    testWidgets(
      'condensed icon-only EditorialGhostAction uses semanticLabel or falls back to tooltip',
      (tester) async {
        final handle = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _wrapTestApp(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  EditorialGhostAction(
                    key: const Key('ghost.explicit'),
                    icon: LucideIcons.quote,
                    label: '',
                    semanticLabel: '引用到主会话输入框',
                    tooltip: '引用提示',
                    compact: true,
                    onTap: () {},
                  ),
                  const SizedBox(width: 8),
                  EditorialGhostAction(
                    key: const Key('ghost.tooltipFallback'),
                    icon: LucideIcons.quote,
                    label: '',
                    tooltip: '引用到主会话输入框',
                    compact: true,
                    onTap: () {},
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();

          final explicitNode = tester.getSemantics(
            find.byKey(const Key('ghost.explicit')),
          );
          expect(explicitNode.flagsCollection.isButton, isTrue);
          expect(explicitNode.label, '引用到主会话输入框');

          final fallbackNode = tester.getSemantics(
            find.byKey(const Key('ghost.tooltipFallback')),
          );
          expect(fallbackNode.flagsCollection.isButton, isTrue);
          expect(fallbackNode.label, '引用到主会话输入框');
        } finally {
          handle.dispose();
        }
      },
    );

    test('asserts when semanticLabel, label, and tooltip are all empty', () {
      expect(
        () => EditorialGhostAction(
          icon: LucideIcons.quote,
          label: '',
          onTap: () {},
        ),
        throwsAssertionError,
      );
    });
  });

  group('Static accessibility guardrails', () {
    const allowedGestureDetectorFiles = <String>{
      'lib/core/widgets/accessible_pane_resize_handle.dart',
      'lib/core/widgets/focusable_interactive_control.dart',
      'lib/core/platform/macos_window_chrome.dart',
      // Non-focusable 24x24 pointer hit-area expansion around SaCheckbox in
      // _ChangedFileTile so SaCheckbox stays the sole focus and semantics node.
      'lib/features/git_diff/ui/git_diff_tab.dart',
      'lib/features/shell/ui/dock/right_dock_pane.dart',
      'lib/features/shell/ui/lobe_shell_view.dart',
    };

    const allowedFocusableActionDetectorFiles = <String>{
      // Shared accessible horizontal/vertical pane splitter with custom Arrow
      // resize shortcuts, drag gestures, and single-pointer SaMenu.
      'lib/core/widgets/accessible_pane_resize_handle.dart',
      'lib/core/widgets/focusable_interactive_control.dart',
      'lib/features/shell/ui/lobe_shell_view.dart',
    };

    test('forbids bare interactive GestureDetector tap controls outside allowlist', () {
      final libDir = Directory('lib');
      final violations = <String>[];

      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final normalized = entity.path.replaceAll('\\', '/');
        if (allowedGestureDetectorFiles.contains(normalized)) continue;
        final source = entity.readAsStringSync();
        if (source.contains('GestureDetector(')) {
          violations.add(normalized);
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Use FocusableInteractiveControl instead of bare GestureDetector for tap controls: $violations',
      );
    });

    test('consolidates all FocusableActionDetector usage into FocusableInteractiveControl', () {
      final libDir = Directory('lib');
      final violations = <String>[];

      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final normalized = entity.path.replaceAll('\\', '/');
        if (allowedFocusableActionDetectorFiles.contains(normalized)) continue;
        final source = entity.readAsStringSync();
        if (source.contains('FocusableActionDetector(')) {
          violations.add(normalized);
        }
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Use FocusableInteractiveControl instead of duplicating FocusableActionDetector: $violations',
      );
    });
    const allowedShowFocusRingFalseFiles = <String>{
      // Explicitly paints a 2px tokens.borderFocus foregroundDecoration when focused.
      'lib/features/shell/ui/sidebar/left_sidebar_pane.dart',
      // Scrim backdrop wrapped in ExcludeFocus and ExcludeSemantics.
      'lib/core/widgets/modal_overlay_shell.dart',
    };

    List<String> findShowFocusRingFalseViolations(
      String source,
      String normalizedPath,
    ) {
      if (allowedShowFocusRingFalseFiles.contains(normalizedPath)) {
        return const [];
      }
      final pattern = RegExp(r'\bshowFocusRing\s*:\s*false\b');
      final violations = <String>[];
      final lines = source.split('\n');
      for (var i = 0; i < lines.length; i++) {
        final trimmed = lines[i].trimLeft();
        if (trimmed.startsWith('//')) continue;
        if (pattern.hasMatch(lines[i])) {
          violations.add('$normalizedPath:${i + 1}');
        }
      }
      return violations;
    }

    test('forbids showFocusRing: false outside allowlist (WCAG 2.2 SC 2.4.7)', () {
      final libDir = Directory('lib');
      final violations = <String>[];

      for (final entity in libDir.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final normalized = entity.path.replaceAll('\\', '/');
        violations.addAll(
          findShowFocusRingFalseViolations(
            entity.readAsStringSync(),
            normalized,
          ),
        );
      }

      expect(
        violations,
        isEmpty,
        reason:
            'Do not suppress FocusableInteractiveControl focus ring with showFocusRing: false unless an explicit 2px borderFocus indicator or ExcludeFocus wrapper is audited and allowlisted: $violations',
      );

      // Verify the guardrail catches regressions outside the allowlist.
      expect(
        findShowFocusRingFalseViolations(
          'FocusableInteractiveControl(onTap: () {}, showFocusRing: false, child: const Text("x"))',
          'lib/features/example/widget.dart',
        ),
        ['lib/features/example/widget.dart:1'],
      );
    });
  });
}
