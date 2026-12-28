import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';
import 'package:superagent_gui/features/shell/ui/center/composer_mentions.dart';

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
  const gov = GovernanceState(
    roles: [
      RoleView(
        name: 'Reviewer',
        collaboration: 'review',
        prompt: '你是资深 AI 代码审查专家。',
        providerName: 'anthropic',
        providerKind: 'approved_saas',
        modelId: 'm1',
      ),
      RoleView(
        name: 'Developer',
        collaboration: 'solo',
        prompt: '扮演 IT 专家。',
        providerName: 'anthropic',
        providerKind: 'approved_saas',
        modelId: 'm1',
      ),
    ],
  );

  Widget wrap(Widget child, {required bool dark}) {
    final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
    return MaterialApp(
      theme: ThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        extensions: [tokens],
      ),
      home: FTheme(
        data: dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme,
        child: Scaffold(
          body: Center(child: SizedBox(width: 640, child: child)),
        ),
      ),
    );
  }

  Widget popup({required int selectedIndex}) {
    final candidates = [for (final r in gov.roles) ComposerMentionItem.role(r)];
    final controller = ScrollController();
    return ComposerMentionPopup(
      conn: const HubConnectionState(),
      gov: gov,
      candidates: candidates,
      query: '',
      selectedIndex: selectedIndex,
      searchingFiles: false,
      scrollController: controller,
      itemKeyFor: (suffix) => GlobalKey(debugLabel: 'mention:$suffix'),
      onSelect: (_) {},
    );
  }

  /// Resolves the row container's background for [keySuffix].
  Color rowFill(WidgetTester tester, String keySuffix) {
    // The row's own Container is the outermost one under the option key;
    // `RoleAvatar` nests another Container inside it.
    final containers = tester.widgetList<Container>(
      find.descendant(
        of: find.byKey(Key('shell.composer.mentionOption.$keySuffix')),
        matching: find.byType(Container),
      ),
    );
    final decoration = containers.first.decoration! as BoxDecoration;
    return decoration.color!;
  }

  group('ComposerMentionPopup selected row contrast', () {
    for (final dark in [true, false]) {
      final label = dark ? 'dark' : 'light';

      testWidgets('$label: selected row stands out from the popup surface', (
        tester,
      ) async {
        addTearDown(() {});
        await tester.pumpWidget(wrap(popup(selectedIndex: 0), dark: dark));
        await tester.pumpAndSettle();

        final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
        final selected = rowFill(tester, 'role.Reviewer');
        final unselected = rowFill(tester, 'role.Developer');

        expect(unselected, Colors.transparent);
        expect(
          selected,
          isNot(Colors.transparent),
          reason: 'the selected row must carry its own fill',
        );

        final ratio = _contrastRatio(selected, tokens.elevated);
        // A 1.0 ratio means the fill is invisible against the popup.
        expect(
          ratio,
          greaterThanOrEqualTo(1.12),
          reason:
              '$label selected row fill must be visibly distinct from the '
              'popup surface (elevated), got ratio ${ratio.toStringAsFixed(3)}',
        );
      });
    }
  });
}
