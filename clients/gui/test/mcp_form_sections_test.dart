import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_form_helpers.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_form_sections.dart';

Widget _wrapWithTheme(Widget child) {
  return MaterialApp(
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  );
}

void main() {
  group('McpKvEditorSection', () {
    testWidgets('renders stdio and http empty states and invokes onAdd', (
      tester,
    ) async {
      var addCount = 0;

      await tester.pumpWidget(
        _wrapWithTheme(
          McpKvEditorSection(
            keyPrefix: 'shell.integrations.editor',
            title: '环境变量',
            isStdio: true,
            rows: const [],
            onAdd: () => addCount += 1,
            onRemove: (_) {},
          ),
        ),
      );

      expect(find.text('环境变量'), findsOneWidget);
      expect(find.text('暂无环境变量，按需点击右上角「添加」。'), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('shell.integrations.editor.addKv')),
      );
      await tester.pumpAndSettle();
      expect(addCount, 1);

      await tester.pumpWidget(
        _wrapWithTheme(
          McpKvEditorSection(
            keyPrefix: 'shell.mcps.detail',
            title: '请求头',
            isStdio: false,
            rows: const [],
            onAdd: () {},
            onRemove: (_) {},
          ),
        ),
      );

      expect(find.text('请求头'), findsOneWidget);
      expect(find.text('暂无请求头，按需点击右上角「添加」。'), findsOneWidget);
    });

    testWidgets(
      'renders rows with keyPrefix keys, secret hints, and deferred removal',
      (tester) async {
        final rows = [
          McpKvRow(
            key: 'GITLAB_TOKEN',
            value: '',
            originalSavedKey: 'GITLAB_TOKEN',
            hint: 'glpat-***',
          ),
          McpKvRow(key: 'GITLAB_HOST', value: 'https://gitlab.example.com'),
        ];
        final clearSecrets = <String>{};
        addTearDown(() => disposeMcpKvRows(rows));

        await tester.pumpWidget(
          _wrapWithTheme(
            StatefulBuilder(
              builder: (context, setState) => McpKvEditorSection(
                keyPrefix: 'shell.mcps.detail',
                title: '环境变量',
                isStdio: true,
                rows: rows,
                onAdd: () => setState(() => rows.add(McpKvRow())),
                onRemove: (i) => setState(() {
                  removeMcpKvRowDeferred(rows, i, 'env', clearSecrets);
                }),
              ),
            ),
          ),
        );

        expect(
          find.byKey(const Key('shell.mcps.detail.kvKey.0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mcps.detail.kvVal.0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mcps.detail.kvRemove.0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mcps.detail.kvKey.1')),
          findsOneWidget,
        );
        expect(find.text('已保存 (glpat-***)，留空不变'), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.mcps.detail.kvRemove.0')));
        await tester.pumpAndSettle();

        expect(rows, hasLength(1));
        expect(rows.single.keyCtrl.text, 'GITLAB_HOST');
        expect(clearSecrets, {'env.GITLAB_TOKEN'});
        expect(
          find.byKey(const Key('shell.mcps.detail.kvKey.1')),
          findsNothing,
        );
      },
    );
  });

  group('McpAdvancedSettingsSection', () {
    testWidgets(
      'toggles disclosure, updates summary, and respects includeFieldKeys & layout options',
      (tester) async {
        final allowedCtrl = TextEditingController(text: 'glab_mr_*');
        final blockedCtrl = TextEditingController();
        final timeoutCtrl = TextEditingController(text: '30000');
        addTearDown(() {
          allowedCtrl.dispose();
          blockedCtrl.dispose();
          timeoutCtrl.dispose();
        });

        var expanded = false;
        var fieldChanges = 0;

        await tester.pumpWidget(
          _wrapWithTheme(
            StatefulBuilder(
              builder: (context, setState) => McpAdvancedSettingsSection(
                keyPrefix: 'shell.mcps.detail',
                expanded: expanded,
                onToggle: () => setState(() => expanded = !expanded),
                allowedToolsCtrl: allowedCtrl,
                blockedToolsCtrl: blockedCtrl,
                timeoutCtrl: timeoutCtrl,
                onFieldChanged: () => setState(() => fieldChanges += 1),
                wrapInSoftCard: false,
                fieldSpacing: 12,
                includeFieldKeys: true,
              ),
            ),
          ),
        );

        expect(find.text('高级设置 · 允许 1 条规则 · 超时 30s'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.mcps.detail.allowedTools')),
          findsNothing,
        );

        await tester.tap(
          find.byKey(const Key('shell.mcps.detail.advancedToggle')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.mcps.detail.allowedTools')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mcps.detail.blockedTools')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mcps.detail.timeout')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('shell.mcps.detail.blockedTools')),
          'delete_*',
        );
        await tester.pump();
        expect(fieldChanges, greaterThan(0));
        expect(find.text('高级设置 · 允许 1 条规则 · 禁用 1 条 · 超时 30s'), findsOneWidget);
      },
    );

    testWidgets(
      'supports wrapInSoftCard, timeoutWidth, and omitted field keys for editor dialog',
      (tester) async {
        final allowedCtrl = TextEditingController();
        final blockedCtrl = TextEditingController();
        final timeoutCtrl = TextEditingController(text: '30000');
        addTearDown(() {
          allowedCtrl.dispose();
          blockedCtrl.dispose();
          timeoutCtrl.dispose();
        });

        await tester.pumpWidget(
          _wrapWithTheme(
            McpAdvancedSettingsSection(
              keyPrefix: 'shell.integrations.editor',
              expanded: true,
              onToggle: () {},
              allowedToolsCtrl: allowedCtrl,
              blockedToolsCtrl: blockedCtrl,
              timeoutCtrl: timeoutCtrl,
              onFieldChanged: () {},
              wrapInSoftCard: true,
              fieldSpacing: 10,
              timeoutWidth: 180,
              includeFieldKeys: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.integrations.editor.advancedToggle')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.integrations.editor.allowedTools')),
          findsNothing,
        );
        expect(find.text('允许工具白名单'), findsOneWidget);
        expect(find.text('禁用工具黑名单'), findsOneWidget);
        expect(find.text('超时时间（毫秒）'), findsOneWidget);

        final timeoutFieldFinder = find.ancestor(
          of: find.text('超时时间（毫秒）'),
          matching: find.byType(SizedBox),
        );
        final timeoutSizedBoxes = tester
            .widgetList<SizedBox>(timeoutFieldFinder)
            .where((box) => box.width == 180);
        expect(timeoutSizedBoxes, isNotEmpty);
      },
    );
  });
}
