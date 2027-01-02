import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_material_theme.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/editorial_card_primitives.dart';
import 'package:superagent_gui/core/widgets/focusable_interactive_control.dart';
import 'package:superagent_gui/features/tickets/ui/shared/ticket_list_tile.dart';

Widget _wrapThemed({required AppThemeData appTheme, required Widget child}) {
  return MaterialApp(
    theme: buildAppMaterialTheme(appTheme),
    home: AppTheme(
      data: appTheme,
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

void _expectForegroundFocusRing(
  WidgetTester tester, {
  required Finder controlFinder,
  required Color expectedColor,
}) {
  final decoratedBoxes = tester.widgetList<DecoratedBox>(
    find.descendant(of: controlFinder, matching: find.byType(DecoratedBox)),
  );
  final hasForegroundFocusRing = decoratedBoxes.any((box) {
    if (box.position != DecorationPosition.foreground) return false;
    final decoration = box.decoration;
    if (decoration is! BoxDecoration) return false;
    final border = decoration.border;
    if (border is! Border) return false;
    return border.top.color == expectedColor &&
        border.top.width == 2 &&
        border.top.strokeAlign == BorderSide.strokeAlignInside;
  });
  expect(
    hasForegroundFocusRing,
    isTrue,
    reason:
        'Expected a 2px foreground inner focus ring with color $expectedColor.',
  );
}

TicketSummary _sampleTicket() {
  return TicketSummary.fromJson(const {
    'id': 'tkt_focus_1',
    'title': 'Keyboard focus audit',
    'phase': 'running',
    'createdAt': 1700000000000,
    'updatedAt': 1700000000000,
  });
}

void main() {
  setUp(() {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
  });

  tearDown(() {
    FocusManager.instance.highlightStrategy = FocusHighlightStrategy.automatic;
  });

  final themeEntries =
      <({String name, AppThemeData appTheme, AppVisualTokens tokens})>[
        (
          name: 'light',
          appTheme: systemCjkLightDesktopTheme,
          tokens: AppVisualTokens.light,
        ),
        (
          name: 'dark',
          appTheme: systemCjkDarkDesktopTheme,
          tokens: AppVisualTokens.dark,
        ),
      ];

  group('Migrated FocusableInteractiveControl keyboard focus rings', () {
    testWidgets(
      'EditorialGhostAction renders 2px foreground borderFocus ring on Tab in light and dark modes',
      (tester) async {
        for (final entry in themeEntries) {
          var tapped = false;
          await tester.pumpWidget(
            _wrapThemed(
              appTheme: entry.appTheme,
              child: EditorialGhostAction(
                key: const Key('test.ghostAction'),
                label: '恢复提醒',
                onTap: () => tapped = true,
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pumpAndSettle();

          final control = find.descendant(
            of: find.byKey(const Key('test.ghostAction')),
            matching: find.byType(FocusableInteractiveControl),
          );
          expect(control, findsOneWidget);
          _expectForegroundFocusRing(
            tester,
            controlFinder: control,
            expectedColor: entry.tokens.borderFocus,
          );

          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
          expect(tapped, isTrue, reason: '[${entry.name}] Enter activates');
        }
      },
    );

    testWidgets(
      'TicketListTile compact and card variants render 2px foreground focus ring and keep nested actions reachable',
      (tester) async {
        final ticket = _sampleTicket();
        for (final density in TicketTileDensity.values) {
          for (final entry in themeEntries) {
            var archived = false;
            var unsnoozed = false;
            await tester.pumpWidget(
              _wrapThemed(
                appTheme: entry.appTheme,
                child: SizedBox(
                  width: 320,
                  child: TicketListTile(
                    ticket: ticket,
                    density: density,
                    selected: false,
                    onTap: () {},
                    onArchive: density == TicketTileDensity.full
                        ? () => archived = true
                        : null,
                    onUnsnooze: density == TicketTileDensity.compact
                        ? () => unsnoozed = true
                        : null,
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();

            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pumpAndSettle();

            final tileFinder = find.byKey(
              const Key('shell.ticketTile.tkt_focus_1'),
            );
            expect(tileFinder, findsOneWidget);
            expect(
              tester
                  .widget<FocusableInteractiveControl>(tileFinder)
                  .excludeSemantics,
              isFalse,
            );
            _expectForegroundFocusRing(
              tester,
              controlFinder: tileFinder,
              expectedColor: entry.tokens.borderFocus,
            );

            if (density == TicketTileDensity.compact) {
              await tester.tap(
                find.byKey(const Key('shell.ticketTile.unsnooze.tkt_focus_1')),
              );
              await tester.pumpAndSettle();
              expect(unsnoozed, isTrue);
            } else {
              await tester.tap(
                find.byKey(const Key('shell.ticketTile.archive.tkt_focus_1')),
              );
              await tester.pumpAndSettle();
              expect(archived, isTrue);
            }
          }
        }
      },
    );
  });
}
