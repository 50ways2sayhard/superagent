import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';

import 'support/fake_transport.dart';

const _sampleImportJson = '''
{
  "mcpServers": {
    "github": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-github"],
      "env": { "GITHUB_TOKEN": "ghp_super_secret_raw_token_999" }
    },
    "postgres-readonly": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-postgres"],
      "env": { "DATABASE_URL": "postgresql://secret_password_123@localhost/db" }
    },
    "linear-mcp": {
      "url": "https://mcp.linear.app/sse",
      "headers": { "Authorization": "Bearer lin_raw_secret_header_888" }
    }
  }
}
''';

void main() {
  Future<
    ({ConnectionBloc connBloc, GovernanceBloc govBloc, FakeTransport fake})
  >
  pumpMcpStage(
    WidgetTester tester, {
    required bool isAdmin,
    List<IntegrationView> initialIntegrations = const [],
  }) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));

    final fake =
        FakeTransport(
            user: HubUser(login: isAdmin ? 'admin' : 'member', admin: isAdmin),
          )
          ..integrationsConfigurable = true
          ..currentIntegrations = List<IntegrationView>.from(
            initialIntegrations,
          );

    final connBloc = ConnectionBloc(
      clientFactory: ({required baseUrl, required token}) => fake,
    );
    final govBloc = GovernanceBloc(connection: connBloc);
    final scrollCtrl = ScrollController();

    addTearDown(() {
      tester.binding.setSurfaceSize(null);
      scrollCtrl.dispose();
      govBloc.close();
      connBloc.close();
    });

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider.value(value: connBloc),
          BlocProvider.value(value: govBloc),
        ],
        child: MaterialApp(
          theme: ThemeData(extensions: const [AppVisualTokens.light]),
          home: FTheme(
            data: systemCjkLightDesktopTheme,
            child: ActionToastHost(
              child: Scaffold(
                body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                  builder: (context, conn) =>
                      BlocBuilder<GovernanceBloc, GovernanceState>(
                        builder: (context, gov) => McpStage(
                          conn: conn,
                          gov: gov,
                          scrollController: scrollCtrl,
                        ),
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    connBloc.add(
      const ConnectionRequested(
        hubUrl: 'http://127.0.0.1:4242',
        token: 'test-token',
      ),
    );
    await tester.pumpAndSettle();

    return (connBloc: connBloc, govBloc: govBloc, fake: fake);
  }

  testWidgets(
    'non-admin does not see Import JSON action in header or empty state',
    (tester) async {
      await pumpMcpStage(tester, isAdmin: false);

      expect(
        find.byKey(const Key('shell.mcps.importJsonButton')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.mcps.empty.importJson')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'admin previews redacted mcpServers JSON, toggles conflict mode, and commits bulk import',
    (tester) async {
      final ctx = await pumpMcpStage(
        tester,
        isAdmin: true,
        initialIntegrations: const [
          IntegrationView(
            id: 'postgres-readonly',
            kind: 'mcp',
            name: 'postgres-readonly',
            enabled: true,
            settings: {
              'transport': 'stdio',
              'command': 'old-postgres-cmd',
              'accessMode': 'read_only',
            },
          ),
        ],
      );

      // Admin sees Import JSON button in header and opens modal.
      final importBtn = find.byKey(const Key('shell.mcps.importJsonButton'));
      expect(importBtn, findsOneWidget);
      await tester.tap(importBtn);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.mcps.importJson.dialog')),
        findsOneWidget,
      );

      // Paste multi-server JSON block.
      await tester.enterText(
        find.byKey(const Key('shell.mcps.importJson.input')),
        _sampleImportJson,
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();

      // Preview renders 3 servers with transport tags, sse->http mapping, redacted key names, and conflict badge.
      expect(find.text('预览（发现 3 个服务）'), findsOneWidget);
      expect(find.text('http (来自 sse)'), findsOneWidget);
      expect(find.text('Env: GITHUB_TOKEN'), findsOneWidget);
      expect(find.text('Env: DATABASE_URL'), findsOneWidget);
      expect(find.text('Header: Authorization'), findsOneWidget);
      expect(find.text('已存在 · 将跳过'), findsOneWidget);
      expect(find.text('导入 2 个服务'), findsOneWidget);

      // Raw secret values must NEVER appear in preview widgets (only key names).
      final previewFinder = find.byKey(
        const Key('shell.mcps.importJson.previewList'),
      );
      expect(
        find.descendant(
          of: previewFinder,
          matching: find.textContaining('ghp_super_secret_raw_token_999'),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: previewFinder,
          matching: find.textContaining('lin_raw_secret_header_888'),
        ),
        findsNothing,
      );

      // Toggle to overwrite mode updates conflict badge and button count to 3.
      await tester.tap(
        find.byKey(const Key('shell.mcps.importJson.mode.overwrite')),
      );
      await tester.pumpAndSettle();
      expect(find.text('已存在 · 将覆盖'), findsOneWidget);
      expect(find.text('导入 3 个服务'), findsOneWidget);

      // Switch back to skip mode to preserve existing postgres-readonly command.
      await tester.tap(
        find.byKey(const Key('shell.mcps.importJson.mode.skip')),
      );
      await tester.pumpAndSettle();
      expect(find.text('已存在 · 将跳过'), findsOneWidget);
      expect(find.text('导入 2 个服务'), findsOneWidget);

      // Commit import.
      await tester.tap(find.byKey(const Key('shell.mcps.importJson.submit')));
      await tester.pumpAndSettle();

      // Dialog closed and newly imported servers appear in McpStage.
      expect(
        find.byKey(const Key('shell.mcps.importJson.dialog')),
        findsNothing,
      );
      expect(find.byKey(const Key('shell.mcps.row.github')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.mcps.row.linear-mcp')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.mcps.row.postgres-readonly')),
        findsOneWidget,
      );

      // Existing postgres-readonly preserved its old command under skip mode.
      final pg = ctx.fake.currentIntegrations.firstWhere(
        (i) => i.id == 'postgres-readonly',
      );
      expect(pg.settings['command'], 'old-postgres-cmd');
      expect(ctx.fake.calls, contains('integrations/import-json:commit:skip'));
    },
  );

  testWidgets('malformed JSON shows inline error and disables commit button', (
    tester,
  ) async {
    await pumpMcpStage(tester, isAdmin: true);

    // Empty state also exposes Import JSON CTA for admin.
    final emptyImportBtn = find.byKey(const Key('shell.mcps.empty.importJson'));
    expect(emptyImportBtn, findsOneWidget);
    await tester.tap(emptyImportBtn);
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('shell.mcps.importJson.input')),
      '{ "mcpServers": { bad json',
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const Key('shell.mcps.importJson.parseError')),
      findsOneWidget,
    );
    final submitButton = tester.widget<FButton>(
      find.byKey(const Key('shell.mcps.importJson.submit')),
    );
    expect(submitButton.onPress, isNull);
  });
}
