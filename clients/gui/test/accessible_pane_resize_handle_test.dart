import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/accessible_pane_resize_handle.dart';
import 'package:superagent_ui/superagent_ui.dart';

void main() {
  Widget wrapHandle(
    Widget child, {
    TextDirection textDirection = TextDirection.ltr,
  }) {
    return MaterialApp(
      theme: ThemeData(
        brightness: Brightness.light,
        extensions: const [AppVisualTokens.light],
      ),
      home: Directionality(
        textDirection: textDirection,
        child: AppTheme(
          data: systemCjkLightDesktopTheme,
          child: Scaffold(
            body: Center(child: SizedBox(width: 24, height: 200, child: child)),
          ),
        ),
      ),
    );
  }

  AccessiblePaneResizeHandle buildHandle({
    double currentSize = 240,
    double minSize = 180,
    double maxSize = 360,
    double defaultSize = 240,
    AlignmentGeometry? menuAnchor,
    bool? alignEnd,
    ValueChanged<double>? onStepSize,
  }) {
    return AccessiblePaneResizeHandle(
      handleKey: const Key('test.resizeHandle'),
      menuKeyPrefix: 'test.resizeHandle',
      axis: Axis.horizontal,
      semanticLabel: '调整面板宽度',
      currentSize: currentSize,
      minSize: minSize,
      maxSize: maxSize,
      defaultSize: defaultSize,
      menuAnchor: menuAnchor,
      alignEnd: alignEnd,
      onDragDelta: (_) {},
      onKeyboardDelta: (_) {},
      onStepSize: onStepSize ?? (_) {},
      onResetSize: () {},
    );
  }

  group('AccessiblePaneResizeHandle menu alignment resolution', () {
    testWidgets(
      'resolves AlignmentDirectional against LTR and RTL textDirection',
      (tester) async {
        // LTR: centerEnd -> right edge (alignEnd: true), centerStart -> left edge (alignEnd: false).
        await tester.pumpWidget(
          wrapHandle(
            buildHandle(menuAnchor: AlignmentDirectional.centerEnd),
            textDirection: TextDirection.ltr,
          ),
        );
        expect(tester.widget<SaMenu>(find.byType(SaMenu)).alignEnd, isTrue);

        await tester.pumpWidget(
          wrapHandle(
            buildHandle(menuAnchor: AlignmentDirectional.centerStart),
            textDirection: TextDirection.ltr,
          ),
        );
        expect(tester.widget<SaMenu>(find.byType(SaMenu)).alignEnd, isFalse);

        // RTL: centerEnd resolves to physical left (alignEnd: false),
        // centerStart resolves to physical right (alignEnd: true).
        await tester.pumpWidget(
          wrapHandle(
            buildHandle(menuAnchor: AlignmentDirectional.centerEnd),
            textDirection: TextDirection.rtl,
          ),
        );
        expect(tester.widget<SaMenu>(find.byType(SaMenu)).alignEnd, isFalse);

        await tester.pumpWidget(
          wrapHandle(
            buildHandle(menuAnchor: AlignmentDirectional.centerStart),
            textDirection: TextDirection.rtl,
          ),
        );
        expect(tester.widget<SaMenu>(find.byType(SaMenu)).alignEnd, isTrue);
      },
    );

    testWidgets(
      'resolves physical Alignment and respects explicit alignEnd override',
      (tester) async {
        await tester.pumpWidget(
          wrapHandle(buildHandle(menuAnchor: Alignment.bottomRight)),
        );
        expect(tester.widget<SaMenu>(find.byType(SaMenu)).alignEnd, isTrue);

        await tester.pumpWidget(
          wrapHandle(buildHandle(menuAnchor: Alignment.topLeft)),
        );
        expect(tester.widget<SaMenu>(find.byType(SaMenu)).alignEnd, isFalse);

        await tester.pumpWidget(
          wrapHandle(
            buildHandle(
              menuAnchor: AlignmentDirectional.centerEnd,
              alignEnd: false,
            ),
          ),
        );
        expect(tester.widget<SaMenu>(find.byType(SaMenu)).alignEnd, isFalse);

        await tester.pumpWidget(wrapHandle(buildHandle()));
        expect(tester.widget<SaMenu>(find.byType(SaMenu)).alignEnd, isFalse);
      },
    );
  });

  group('AccessiblePaneResizeHandle slider boundary semantics', () {
    testWidgets(
      'omits onDecrease at minSize, omits onIncrease at maxSize, and exposes both in range',
      (tester) async {
        final semantics = tester.ensureSemantics();
        try {
          final handleFinder = find.byKey(const Key('test.resizeHandle'));

          // At minSize: decrease action and decreasedValue are omitted.
          await tester.pumpWidget(
            wrapHandle(
              buildHandle(currentSize: 180, minSize: 180, maxSize: 360),
            ),
          );
          var data = tester.getSemantics(handleFinder).getSemanticsData();
          expect(data.hasAction(SemanticsAction.decrease), isFalse);
          expect(data.hasAction(SemanticsAction.increase), isTrue);
          expect(data.decreasedValue, isEmpty);
          expect(data.increasedValue, '204px');

          // At maxSize: increase action and increasedValue are omitted.
          await tester.pumpWidget(
            wrapHandle(
              buildHandle(currentSize: 360, minSize: 180, maxSize: 360),
            ),
          );
          data = tester.getSemantics(handleFinder).getSemanticsData();
          expect(data.hasAction(SemanticsAction.increase), isFalse);
          expect(data.hasAction(SemanticsAction.decrease), isTrue);
          expect(data.increasedValue, isEmpty);
          expect(data.decreasedValue, '336px');

          // Mid-range: both actions are available and forward step deltas.
          final deltas = <double>[];
          await tester.pumpWidget(
            wrapHandle(
              buildHandle(
                currentSize: 240,
                minSize: 180,
                maxSize: 360,
                onStepSize: deltas.add,
              ),
            ),
          );
          data = tester.getSemantics(handleFinder).getSemanticsData();
          expect(data.hasAction(SemanticsAction.increase), isTrue);
          expect(data.hasAction(SemanticsAction.decrease), isTrue);
          expect(data.increasedValue, '264px');
          expect(data.decreasedValue, '216px');

          final semFinder = find.semantics.byLabel('调整面板宽度');
          tester.semantics.increase(semFinder);
          tester.semantics.decrease(semFinder);
          expect(deltas, [24.0, -24.0]);
        } finally {
          semantics.dispose();
        }
      },
    );
  });
}
