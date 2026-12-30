import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_material_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/completion_popup.dart';
import 'package:superagent_gui/core/widgets/editorial_card_primitives.dart';
import 'package:superagent_gui/core/widgets/modal_overlay_shell.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/dialogs/quick_search_overlay.dart';
import 'package:superagent_gui/features/shell/ui/dock/animated_right_dock_slot.dart';
import 'package:superagent_gui/features/shell/ui/dock/right_dock_pane.dart';
import 'package:superagent_gui/features/shell/ui/settings/settings_stage.dart';

Widget _wrapWithTheme({required bool dark, required Widget child}) {
  final fTheme = dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme;
  return MaterialApp(
    theme: buildAppMaterialTheme(fTheme),
    home: FTheme(
      data: fTheme,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  group(
    'buildSystemCjkTheme derives FColors directly from AppVisualTokens',
    () {
      for (final entry in <(String, bool, AppVisualTokens)>[
        ('light', false, AppVisualTokens.light),
        ('dark', true, AppVisualTokens.dark),
      ]) {
        final (label, dark, tokens) = entry;
        test('[$label] FColors matches AppVisualTokens.$label', () {
          final theme = buildSystemCjkTheme(dark: dark);
          final colors = theme.colors;

          expect(colors.background, tokens.canvas);
          expect(colors.foreground, tokens.textPrimary);
          expect(colors.secondary, tokens.userBubble);
          expect(colors.mutedForeground, tokens.textSecondary);
          expect(colors.border, tokens.borderSubtle);
          expect(colors.card, tokens.card);
          expect(colors.primary, tokens.actionBg);
          expect(colors.primaryForeground, tokens.actionFg);

          expect(
            theme.switchStyle.trackColor.resolve(const {}),
            tokens.borderFocus,
          );
          expect(
            theme.switchStyle.trackColor.resolve({FSwitchVariant.disabled}),
            tokens.actionDisabledBg,
          );
          expect(
            theme.switchStyle.trackColor.resolve({FSwitchVariant.selected}),
            tokens.statusSuccess,
          );
          expect(
            theme.switchStyle.trackColor.resolve({
              FSwitchVariant.selected,
              FSwitchVariant.disabled,
            }),
            AppVisualTokens.disabledOf(tokens.statusSuccess),
          );
          expect(
            theme.switchStyle.thumbColor.resolve(const {}),
            tokens.actionFg,
          );
        });
      }
    },
  );

  group(
    'buildMonoTextStyle preserves overrides, base styles, and CJK fallbacks',
    () {
      test(
        'uses custom fontFamilyOverride ahead of default and CJK fallbacks',
        () {
          final style = buildMonoTextStyle(
            fontFamilyOverride: 'Maple Mono',
            fontSize: 12,
            platform: TargetPlatform.macOS,
            isWeb: false,
          );
          expect(style.fontFamily, 'Maple Mono');
          expect(style.fontSize, 12);
          expect(style.fontFamilyFallback, contains('SF Mono'));
          for (final cjk in systemCjkFontFamilyFallback) {
            expect(style.fontFamilyFallback, contains(cjk));
          }
        },
      );

      test('preserves base TextStyle properties when base is supplied', () {
        const base = TextStyle(
          fontSize: 11.5,
          height: 1.4,
          letterSpacing: 0.3,
          leadingDistribution: TextLeadingDistribution.even,
        );
        final style = buildMonoTextStyle(
          base: base,
          fontWeight: FontWeight.w600,
          platform: TargetPlatform.linux,
          isWeb: false,
        );
        expect(style.fontFamily, 'JetBrains Mono');
        expect(style.fontSize, 11.5);
        expect(style.height, 1.4);
        expect(style.letterSpacing, 0.3);
        expect(style.fontWeight, FontWeight.w600);
        expect(style.leadingDistribution, TextLeadingDistribution.even);
        expect(style.fontFamilyFallback, contains('Noto Sans CJK SC'));
      });
    },
  );

  group('Light and dark tonal surface & elevation tokens', () {
    for (final entry in <(String, bool, AppVisualTokens)>[
      ('light', false, AppVisualTokens.light),
      ('dark', true, AppVisualTokens.dark),
    ]) {
      final (label, dark, tokens) = entry;

      testWidgets('[$label] RightDockPane tab bar paints tokens.panel', (
        tester,
      ) async {
        final connectionBloc = ConnectionBloc();
        final layoutCubit = ShellLayoutCubit();
        final dockCubit = RightDockCubit(connection: connectionBloc);
        addTearDown(() async {
          await dockCubit.close();
          await layoutCubit.close();
          await connectionBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connectionBloc),
              BlocProvider.value(value: layoutCubit),
              BlocProvider.value(value: dockCubit),
            ],
            child: _wrapWithTheme(
              dark: dark,
              child: const SizedBox(
                width: 360,
                height: 600,
                child: RightDockPane(sizeClass: WindowSizeClass.expanded),
              ),
            ),
          ),
        );

        final tabBar = tester.widget<Container>(
          find.byKey(const Key('shell.rightDock.tabBar')),
        );
        final decoration = tabBar.decoration! as BoxDecoration;
        expect(decoration.color, tokens.panel);
      });

      testWidgets('[$label] AnimatedRightDockSlot paints tokens.panel', (
        tester,
      ) async {
        await tester.pumpWidget(
          _wrapWithTheme(
            dark: dark,
            child: const SizedBox(
              width: 400,
              height: 600,
              child: AnimatedRightDockSlot(
                open: true,
                width: 340,
                wide: false,
                child: SizedBox.expand(),
              ),
            ),
          ),
        );

        final slotContainer = tester
            .widgetList<Container>(
              find.descendant(
                of: find.byType(AnimatedRightDockSlot),
                matching: find.byType(Container),
              ),
            )
            .first;
        final decoration = slotContainer.decoration! as BoxDecoration;
        expect(decoration.color, tokens.panel);
      });

      testWidgets(
        '[$label] Desktop SettingsStage navigation sidebar paints tokens.sidebar',
        (tester) async {
          final scrollController = ScrollController();
          addTearDown(scrollController.dispose);
          await tester.pumpWidget(
            _wrapWithTheme(
              dark: dark,
              child: SizedBox(
                width: 1100,
                height: 700,
                child: SettingsStage(
                  layout: const ShellLayoutState(
                    section: NavSection.appearance,
                  ),
                  conn: const HubConnectionState(),
                  gov: const GovernanceState(),
                  sizeClass: WindowSizeClass.expanded,
                  scrollControllerFor: (_) => scrollController,
                  onStartChatWithProject: (_) {},
                ),
              ),
            ),
          );

          final navContainer = tester.widget<Container>(
            find
                .descendant(
                  of: find.byKey(const Key('shell.settingsStage')),
                  matching: find.byWidgetPredicate(
                    (w) =>
                        w is Container &&
                        w.constraints?.maxWidth == 240 &&
                        w.decoration is BoxDecoration,
                  ),
                )
                .first,
          );
          final decoration = navContainer.decoration! as BoxDecoration;
          expect(decoration.color, tokens.sidebar);
        },
      );

      testWidgets(
        '[$label] QuickSearchOverlay uses CompletionPopupColors on tokens.elevated with accessible selection contrast',
        (tester) async {
          await tester.pumpWidget(
            _wrapWithTheme(
              dark: dark,
              child: QuickSearchOverlay(
                onDismiss: () {},
                onSelectTicket: (_) {},
                onSelectPlan: (_) {},
                onSelectDeliverable: (_) {},
                onApplyToWorkSearch: (_) {},
              ),
            ),
          );

          final cardFinder = find.byKey(const Key('shell.quickSearch.overlay'));
          final card = tester.widget<Container>(cardFinder);
          final cardCtx = tester.element(cardFinder);
          final popupColors = CompletionPopupColors.of(cardCtx);
          final decoration = card.decoration! as BoxDecoration;
          expect(decoration.color, popupColors.surface);
          expect((decoration.border! as Border).top.color, popupColors.border);
          expect(decoration.boxShadow, tokens.popoverShadow);

          // Verify selected row uses CompletionPopupColors.selectedFill & selectedBorder
          // rather than raw tokens.active / tokens.hairline (which blend on dark elevated).
          final selectedRowContainer = tester
              .widgetList<Container>(
                find.descendant(
                  of: find.byKey(const Key('shell.quickSearch.resultsScroll')),
                  matching: find.byType(Container),
                ),
              )
              .firstWhere((c) {
                final d = c.decoration;
                return d is BoxDecoration &&
                    d.color == popupColors.selectedFill;
              });
          final rowDecoration =
              selectedRowContainer.decoration! as BoxDecoration;
          expect(rowDecoration.color, popupColors.selectedFill);
          expect(
            (rowDecoration.border! as Border).top.color,
            popupColors.selectedBorder,
          );
          if (dark) {
            expect(rowDecoration.color, isNot(tokens.active));
          }
        },
      );

      testWidgets(
        '[$label] ModalOverlayShell default scrim uses tokens.scrim',
        (tester) async {
          await tester.pumpWidget(
            _wrapWithTheme(
              dark: dark,
              child: ModalOverlayShell(
                active: true,
                debugLabel: 'test.scrim',
                scrimKey: const Key('test.scrim'),
                onDismiss: () {},
                overlayBuilder: (context, wrapFocusTrap) =>
                    wrapFocusTrap(const SizedBox(width: 100, height: 100)),
                child: const SizedBox.expand(),
              ),
            ),
          );

          final scrimBox = tester.widget<ColoredBox>(
            find.descendant(
              of: find.byKey(const Key('test.scrim')),
              matching: find.byType(ColoredBox),
            ),
          );
          expect(scrimBox.color, tokens.scrim);
        },
      );

      testWidgets(
        '[$label] EditorialReceiptSurface uses AppVisualTokens surface and dangerBorder',
        (tester) async {
          await tester.pumpWidget(
            _wrapWithTheme(
              dark: dark,
              child: const EditorialReceiptSurface(
                danger: true,
                child: Text('Danger card'),
              ),
            ),
          );

          final decorated = tester.widget<DecoratedBox>(
            find
                .descendant(
                  of: find.byType(EditorialReceiptSurface),
                  matching: find.byType(DecoratedBox),
                )
                .first,
          );
          final decoration = decorated.decoration as BoxDecoration;
          expect(decoration.color, tokens.dangerSurface);
          expect((decoration.border! as Border).top.color, tokens.dangerBorder);
        },
      );
    }
  });
}
