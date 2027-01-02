import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/shell/ui/dock/animated_right_dock_slot.dart';

Widget _wrap(Widget child, {bool disableAnimations = false}) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const [AppVisualTokens.light],
    ),
    home: MediaQuery(
      data: MediaQueryData(
        size: const Size(1440, 900),
        disableAnimations: disableAnimations,
      ),
      child: AppTheme(
        data: systemCjkLightDesktopTheme,
        child: Scaffold(
          body: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Expanded(child: SizedBox.shrink()),
              child,
            ],
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets(
    'AnimatedRightDockSlot slides open/closed monotonically, supports mid-flight reversal, and unmounts when closed',
    (tester) async {
      final slotKey = GlobalKey();
      const childKey = Key('dock.child');
      Widget buildSlot({
        required bool open,
        double width = 320.0,
        bool wide = false,
      }) => _wrap(
        AnimatedRightDockSlot(
          key: slotKey,
          open: open,
          width: width,
          wide: wide,
          child: const SizedBox.expand(key: childKey),
        ),
      );

      // Initially closed: child is unmounted.
      await tester.pumpWidget(buildSlot(open: false));
      expect(find.byKey(childKey), findsNothing);

      // Opening slides width smoothly from 0 -> 320 (+1px hairline).
      await tester.pumpWidget(buildSlot(open: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(childKey), findsOneWidget);
      final midOpenWidth = tester.getSize(find.byKey(slotKey)).width;
      expect(midOpenWidth, greaterThan(0.0));
      expect(midOpenWidth, lessThan(321.0));

      // Reverse mid-flight to closed: width smoothly decreases without snapping.
      await tester.pumpWidget(buildSlot(open: false));
      await tester.pump();
      final reverseStart = tester.getSize(find.byKey(slotKey)).width;
      expect(reverseStart, closeTo(midOpenWidth, 2.0));

      await tester.pump(const Duration(milliseconds: 150));
      final midCloseWidth = tester.getSize(find.byKey(slotKey)).width;
      expect(midCloseWidth, lessThan(reverseStart));

      // Settle: child is unmounted cleanly.
      await tester.pumpAndSettle();
      expect(find.byKey(childKey), findsNothing);
    },
  );

  testWidgets(
    'AnimatedRightDockSlot animates wide toggle but snaps immediately on manual drag',
    (tester) async {
      final slotKey = GlobalKey();
      const childKey = Key('dock.child');
      Widget buildSlot({required double width, required bool wide}) => _wrap(
        AnimatedRightDockSlot(
          key: slotKey,
          open: true,
          width: width,
          wide: wide,
          child: const SizedBox.expand(key: childKey),
        ),
      );

      await tester.pumpWidget(buildSlot(width: 320, wide: false));
      expect(tester.getSize(find.byKey(slotKey)).width, closeTo(321.0, 0.5));

      // Wide toggle animates smoothly between 320 and 600.
      await tester.pumpWidget(buildSlot(width: 600, wide: true));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 120));
      final midWideWidth = tester.getSize(find.byKey(slotKey)).width;
      expect(midWideWidth, greaterThan(321.0));
      expect(midWideWidth, lessThan(601.0));

      await tester.pumpAndSettle();
      expect(tester.getSize(find.byKey(slotKey)).width, closeTo(601.0, 0.5));

      // Manual drag (wide unchanged) snaps immediately on next frame.
      await tester.pumpWidget(buildSlot(width: 450, wide: true));
      await tester.pump();
      expect(tester.getSize(find.byKey(slotKey)).width, closeTo(451.0, 0.5));
    },
  );

  testWidgets(
    'AnimatedRightDockSlot crossfades cleanly when reduced motion is enabled',
    (tester) async {
      final slotKey = GlobalKey();
      const childKey = Key('dock.child');
      Widget buildSlot({required bool open}) => _wrap(
        AnimatedRightDockSlot(
          key: slotKey,
          open: open,
          width: 320,
          wide: false,
          child: const SizedBox.expand(key: childKey),
        ),
        disableAnimations: true,
      );

      await tester.pumpWidget(buildSlot(open: true));
      expect(tester.getSize(find.byKey(slotKey)).width, closeTo(321.0, 0.5));

      // Closing under reduced motion keeps width fixed while crossfading opacity.
      await tester.pumpWidget(buildSlot(open: false));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 75));
      expect(find.byKey(childKey), findsOneWidget);
      expect(tester.getSize(find.byKey(slotKey)).width, closeTo(321.0, 0.5));

      await tester.pumpAndSettle();
      expect(find.byKey(childKey), findsNothing);
    },
  );
}
