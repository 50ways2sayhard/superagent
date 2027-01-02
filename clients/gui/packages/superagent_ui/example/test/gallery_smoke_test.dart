import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:superagent_ui_example/main.dart';

void main() {
  testWidgets('renders all gallery sections in dark/light and desktop/mobile', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(const SuperAgentUiGalleryApp());
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('尚无待审计划'), findsOneWidget);

    // Switch through every section.
    for (final label in <String>[
      '设计令牌与动效',
      '基础底座控件',
      '业务原子控件',
      '核心业务控件',
      '表单与浮层反馈',
      '通用工具原子',
      'Markdown 排版',
    ]) {
      await tester.tap(find.text(label).first);
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.takeException(), isNull);
    }

    // Toggle light mode and reduced motion.
    await tester.tap(find.text('浅色模式'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('深色模式'), findsOneWidget);

    await tester.tap(find.text('Motion: Full'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Motion: Reduced'), findsOneWidget);

    // Toggle sidebar collapse under reduced motion.
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is SaIcon && w.kind == SaIconKind.chevronsLeft,
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    // Compact mobile viewport (no horizontal overflow).
    tester.view.physicalSize = const Size(390, 844);
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.takeException(), isNull);
  });
}
