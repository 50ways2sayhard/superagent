import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/search/structured_search_query.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/completion_popup.dart';
import 'package:superagent_gui/core/widgets/structured_search_bar.dart';

/// WCAG relative luminance of [c] (alpha ignored).
double _luminance(Color c) {
  double channel(int v) {
    final s = v / 255.0;
    return s <= 0.03928
        ? s / 12.92
        : ((s + 0.055) / 1.055) * ((s + 0.055) / 1.055);
  }

  return 0.2126 * channel((c.r * 255).round()) +
      0.7152 * channel((c.g * 255).round()) +
      0.0722 * channel((c.b * 255).round());
}

/// WCAG contrast ratio between two opaque colors (1.0 = indistinguishable).
double _contrastRatio(Color a, Color b) {
  final la = _luminance(a);
  final lb = _luminance(b);
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  Widget wrap(Widget child, {required bool dark}) {
    final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
    return MaterialApp(
      theme: ThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        extensions: [tokens],
      ),
      home: AppTheme(
        data: dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme,
        child: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(24),
            child: Align(
              alignment: Alignment.topCenter,
              child: SizedBox(width: 420, child: child),
            ),
          ),
        ),
      ),
    );
  }

  BoxDecoration rowDecoration(WidgetTester tester, Key itemKey) {
    final containers = tester.widgetList<Container>(
      find.descendant(
        of: find.byKey(itemKey),
        matching: find.byType(Container),
      ),
    );
    return containers.first.decoration! as BoxDecoration;
  }

  group('CompletionPopupColors & CompletionPopupRow contrast', () {
    for (final dark in [true, false]) {
      final label = dark ? 'dark' : 'light';
      final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;

      testWidgets(
        '$label: selected fill, hover fill, divider, and border are distinct from elevated',
        (tester) async {
          late CompletionPopupColors colors;
          await tester.pumpWidget(
            wrap(
              Builder(
                builder: (ctx) {
                  colors = CompletionPopupColors.of(ctx);
                  return CompletionPopupSurface(
                    body: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CompletionPopupRow(
                          itemKey: const Key('row.selected'),
                          selected: true,
                          onTap: () {},
                          child: const Text('Selected'),
                        ),
                        CompletionPopupRow(
                          itemKey: const Key('row.unselected'),
                          selected: false,
                          onTap: () {},
                          child: const Text('Unselected'),
                        ),
                      ],
                    ),
                  );
                },
              ),
              dark: dark,
            ),
          );
          await tester.pumpAndSettle();

          expect(colors.surface, tokens.elevated);
          expect(
            _contrastRatio(colors.selectedFill, tokens.elevated),
            greaterThanOrEqualTo(1.12),
            reason: '$label selectedFill must stand out from elevated',
          );
          expect(
            colors.hoverFill,
            isNot(equals(tokens.elevated)),
            reason: '$label hoverFill must differ from elevated',
          );
          expect(
            colors.divider,
            isNot(equals(tokens.elevated)),
            reason: '$label divider must differ from elevated',
          );

          final selDeco = rowDecoration(tester, const Key('row.selected'));
          final unselDeco = rowDecoration(tester, const Key('row.unselected'));
          expect(selDeco.color, colors.selectedFill);
          expect((selDeco.border! as Border).top.color, tokens.borderFocus);
          expect(unselDeco.color, Colors.transparent);
          expect((unselDeco.border! as Border).top.color, Colors.transparent);
        },
      );
    }
  });

  group('StructuredSearchBar selected suggestion contrast', () {
    final schema = StructuredSearchSchema(
      qualifiers: const [
        StructuredQualifierSpec(
          key: 'status',
          label: '状态',
          description: '待你决定 / 进行中 / 空闲 / 已结束 / 已归档',
        ),
        StructuredQualifierSpec(
          key: 'source',
          label: '来源',
          description: '按触发来源筛选',
        ),
      ],
    );

    for (final dark in [true, false]) {
      final label = dark ? 'dark' : 'light';
      final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;

      testWidgets(
        '$label: highlighted suggestion row contrasts clearly against elevated popup',
        (tester) async {
          await tester.pumpWidget(
            wrap(
              StructuredSearchBar(
                query: 's',
                schema: schema,
                facets: StructuredSearchFacets.empty,
                fieldKey: const Key('test.search'),
                suggestionsKey: const Key('test.suggestions'),
                suggestionKeyPrefix: 'test.suggestion',
                onQueryChanged: (_) {},
              ),
              dark: dark,
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('test.search')));
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('test.suggestions')), findsOneWidget);
          final selDeco = rowDecoration(
            tester,
            const Key('test.suggestion.qual.status'),
          );
          final unselDeco = rowDecoration(
            tester,
            const Key('test.suggestion.qual.source'),
          );

          final ratio = _contrastRatio(selDeco.color!, tokens.elevated);
          expect(
            ratio,
            greaterThanOrEqualTo(1.12),
            reason:
                '$label StructuredSearchBar selected row must contrast with '
                'elevated, got ${ratio.toStringAsFixed(3)}',
          );
          expect((selDeco.border! as Border).top.color, tokens.borderFocus);
          expect(unselDeco.color, Colors.transparent);
        },
      );
    }
  });

  group('StructuredSearchBar bidirectional auto-scroll', () {
    final manyQualifiers = StructuredSearchSchema(
      qualifiers: [
        for (var i = 0; i < 10; i++)
          StructuredQualifierSpec(
            key: 'q$i',
            label: '条件 $i',
            description: '用于验证滚动的第 $i 项筛选条件',
          ),
      ],
    );

    testWidgets(
      'ArrowDown, ArrowUp, and wrap-around keep selected row fully visible inside popup',
      (tester) async {
        await tester.pumpWidget(
          wrap(
            StructuredSearchBar(
              query: '',
              schema: manyQualifiers,
              facets: StructuredSearchFacets.empty,
              maxPopoverHeight: 170,
              fieldKey: const Key('scroll.search'),
              suggestionsKey: const Key('scroll.suggestions'),
              suggestionKeyPrefix: 'scroll.suggestion',
              onQueryChanged: (_) {},
            ),
            dark: true,
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('scroll.search')));
        await tester.pumpAndSettle();

        final scrollableFinder = find.descendant(
          of: find.byKey(const Key('scroll.suggestions')),
          matching: find.byType(Scrollable),
        );
        expect(scrollableFinder, findsOneWidget);
        ScrollPosition scrollPos() =>
            tester.state<ScrollableState>(scrollableFinder).position;
        Rect scrollRect() => tester.getRect(scrollableFinder);

        expect(scrollPos().maxScrollExtent, greaterThan(0));
        expect(scrollPos().pixels, 0);

        // Move down past the bottom edge to index 7.
        for (var i = 0; i < 7; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pumpAndSettle();
        }
        expect(scrollPos().pixels, greaterThan(0));
        final q7Rect = tester.getRect(
          find.byKey(const Key('scroll.suggestion.qual.q7')),
        );
        expect(q7Rect.bottom, lessThanOrEqualTo(scrollRect().bottom + 0.5));
        expect(q7Rect.top, greaterThanOrEqualTo(scrollRect().top - 0.5));

        // Move back up to index 0; popup must scroll all the way back to top.
        for (var i = 7; i > 0; i--) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
          await tester.pumpAndSettle();
          final rowRect = tester.getRect(
            find.byKey(Key('scroll.suggestion.qual.q${i - 1}')),
          );
          expect(
            rowRect.top,
            greaterThanOrEqualTo(scrollRect().top - 0.5),
            reason: 'row q${i - 1} must stay visible above top edge',
          );
        }
        expect(scrollPos().pixels, 0);

        // Wrap-around: ArrowUp from 0 -> jumps to last item (q9).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(scrollPos().pixels, scrollPos().maxScrollExtent);
        final q9Rect = tester.getRect(
          find.byKey(const Key('scroll.suggestion.qual.q9')),
        );
        expect(q9Rect.bottom, lessThanOrEqualTo(scrollRect().bottom + 0.5));

        // Wrap-around: ArrowDown from last -> jumps back to first item (q0).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(scrollPos().pixels, 0);
        final q0Rect = tester.getRect(
          find.byKey(const Key('scroll.suggestion.qual.q0')),
        );
        expect(q0Rect.top, greaterThanOrEqualTo(scrollRect().top - 0.5));
      },
    );
  });
}
