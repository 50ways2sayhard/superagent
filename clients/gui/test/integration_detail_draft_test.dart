import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';

import 'support/fake_transport.dart';

class _RecordedTestCall {
  final String? id;
  final IntegrationView? integration;
  final List<String>? clearSecrets;

  const _RecordedTestCall({this.id, this.integration, this.clearSecrets});
}

class _DraftTestTransport extends FakeTransport {
  final List<_RecordedTestCall> testCalls = [];
  Completer<IntegrationTestResultView>? pendingTestResult;

  @override
  Future<IntegrationTestResultView> testIntegration({
    String? id,
    IntegrationView? integration,
    List<String>? clearSecrets,
  }) async {
    testCalls.add(
      _RecordedTestCall(
        id: id,
        integration: integration,
        clearSecrets: clearSecrets,
      ),
    );
    final pending = pendingTestResult;
    if (pending != null) {
      pendingTestResult = null;
      return pending.future;
    }
    return super.testIntegration(
      id: id,
      integration: integration,
      clearSecrets: clearSecrets,
    );
  }
}

Future<ConnectionStorage> _createStorage() async {
  SharedPreferences.setMockInitialValues({});
  return ConnectionStorage(await SharedPreferences.getInstance());
}

Widget _wrapApp(Widget child) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: ActionToastHost(child: Scaffold(body: child)),
    ),
  );
}

Future<({ConnectionBloc conn, GovernanceBloc gov, PlansBloc plans})> _connect(
  FakeTransport fake,
) async {
  final storage = await _createStorage();
  final conn = ConnectionBloc(
    storage: storage,
    clientFactory: ({required baseUrl, required token}) => fake,
  );
  final gov = GovernanceBloc(connection: conn);
  final plans = PlansBloc(connection: conn);
  addTearDown(() async {
    await plans.close();
    await gov.close();
    await conn.close();
  });
  return (conn: conn, gov: gov, plans: plans);
}

void main() {
  group('McpStage & McpDetailView unsaved draft testing', () {
    testWidgets(
      'tests clean saved config with id only, dirty draft with integration and clearSecrets, validates invalid drafts, and clears callout on edit',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _DraftTestTransport()
          ..currentIntegrations = [
            const IntegrationView(
              id: 'gitlab-mcp',
              kind: 'mcp',
              name: 'GitLab MCP',
              enabled: true,
              settings: {
                'transport': 'http',
                'accessMode': 'read_only',
                'url': 'https://mcp.gitlab.example.com/mcp',
                'headers': {'X-Workspace': 'prod'},
              },
              secretStatus: {
                'headers.Authorization': IntegrationSecretStatusView(
                  configured: true,
                  hint: '••••7890',
                ),
              },
            ),
          ]
          ..nextIntegrationTestResult = const IntegrationTestResultView(
            ok: true,
            summary: '连接成功，发现 14 个可用工具',
          );

        final blocs = await _connect(fake);
        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
            ],
            child: _wrapApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => McpStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scrollCtrl,
                      ),
                    ),
              ),
            ),
          ),
        );

        blocs.conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.mcps.row.gitlab-mcp')));
        await tester.pumpAndSettle();

        // 1. Clean form: tests saved configuration with id only.
        final testBtn = find.byKey(const Key('shell.mcps.detail.testButton'));
        await tester.ensureVisible(testBtn);
        await tester.tap(testBtn);
        await tester.pumpAndSettle();

        expect(fake.testCalls, hasLength(1));
        expect(fake.testCalls.last.id, 'gitlab-mcp');
        expect(fake.testCalls.last.integration, isNull);
        expect(fake.testCalls.last.clearSecrets, isNull);
        expect(
          find.byKey(const Key('shell.mcps.detail.testResult')),
          findsOneWidget,
        );
        expect(find.textContaining('已保存配置测试通过'), findsOneWidget);

        // 2. Editing URL clears the previous test result callout immediately.
        final urlField = find.byKey(const Key('shell.mcps.detail.url'));
        await tester.ensureVisible(urlField);
        await tester.enterText(
          urlField,
          'https://mcp-v2.gitlab.example.com/mcp',
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.mcps.detail.testResult')),
          findsNothing,
        );

        // Remove the saved Authorization secret header row (row 0 or 1).
        // Populate puts saved secret keys first or after plain keys; remove the
        // row whose key is 'Authorization'.
        final kvKey0 = find.byKey(const Key('shell.mcps.detail.kvKey.0'));
        final removeIndex =
            tester
                    .widget<EditableText>(
                      find.descendant(
                        of: kvKey0,
                        matching: find.byType(EditableText),
                      ),
                    )
                    .controller
                    .text ==
                'Authorization'
            ? 0
            : 1;
        final removeBtn = find.byKey(
          Key('shell.mcps.detail.kvRemove.$removeIndex'),
        );
        await tester.ensureVisible(removeBtn);
        await tester.tap(removeBtn);
        await tester.pumpAndSettle();

        // 3. Dirty form: tests unsaved draft with id, integration, clearSecrets.
        await tester.ensureVisible(testBtn);
        await tester.tap(testBtn);
        await tester.pumpAndSettle();

        expect(fake.testCalls, hasLength(2));
        expect(fake.testCalls.last.id, 'gitlab-mcp');
        expect(fake.testCalls.last.integration, isNotNull);
        expect(
          fake.testCalls.last.integration!.settings['url'],
          'https://mcp-v2.gitlab.example.com/mcp',
        );
        expect(fake.testCalls.last.clearSecrets, ['headers.Authorization']);
        expect(
          fake.calls.where((c) => c.startsWith('integrations/save:')),
          isEmpty,
        );
        expect(
          find.byKey(const Key('shell.mcps.detail.testResult')),
          findsOneWidget,
        );
        expect(find.textContaining('当前草稿测试通过'), findsOneWidget);
        expect(find.textContaining('尚未保存'), findsOneWidget);

        // 4. Overflow menu 测试连接 also dispatches the unsaved draft.
        fake.nextIntegrationTestResult = const IntegrationTestResultView(
          ok: false,
          summary: '连接失败：ECONNREFUSED',
        );
        final moreMenu = find.byKey(const Key('shell.mcps.detail.moreMenu'));
        await tester.ensureVisible(moreMenu);
        await tester.tap(moreMenu);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.mcps.detail.test')));
        await tester.pumpAndSettle();

        expect(fake.testCalls, hasLength(3));
        expect(fake.testCalls.last.id, 'gitlab-mcp');
        expect(
          fake.testCalls.last.integration?.settings['url'],
          'https://mcp-v2.gitlab.example.com/mcp',
        );
        expect(find.textContaining('当前草稿测试失败'), findsOneWidget);

        // 5. Invalid URL shows inline _formError and does NOT call the Hub.
        await tester.ensureVisible(urlField);
        await tester.enterText(urlField, 'not-a-valid-url');
        await tester.pump();
        expect(
          find.byKey(const Key('shell.mcps.detail.testResult')),
          findsNothing,
        );

        await tester.ensureVisible(testBtn);
        await tester.tap(testBtn);
        await tester.pumpAndSettle();

        expect(fake.testCalls, hasLength(3));
        expect(
          find.byKey(const Key('shell.mcps.detail.formError')),
          findsOneWidget,
        );
        expect(find.textContaining('http://'), findsOneWidget);

        // 6. Valid URL + out-of-range timeoutMs shows inline _formError and does NOT call Hub.
        await tester.ensureVisible(urlField);
        await tester.enterText(
          urlField,
          'https://mcp-v2.gitlab.example.com/mcp',
        );
        await tester.pump();
        final advToggle = find.byKey(
          const Key('shell.mcps.detail.advancedToggle'),
        );
        await tester.ensureVisible(advToggle);
        await tester.tap(advToggle);
        await tester.pumpAndSettle();
        final timeoutField = find.byKey(const Key('shell.mcps.detail.timeout'));
        await tester.ensureVisible(timeoutField);
        await tester.enterText(timeoutField, '500');
        await tester.pump();

        await tester.ensureVisible(testBtn);
        await tester.tap(testBtn);
        await tester.pumpAndSettle();

        expect(fake.testCalls, hasLength(3));
        expect(
          find.byKey(const Key('shell.mcps.detail.formError')),
          findsOneWidget,
        );
        expect(find.textContaining('1000–300000'), findsOneWidget);
      },
    );
  });

  group('PluginsStage & PluginDetailView unsaved draft testing', () {
    testWidgets(
      'tests clean saved plugin with id only, dirty draft with secret clearing, validates required fields, and clears callout on edit',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _DraftTestTransport()
          ..currentInstalledPlugins = [
            const InstalledPluginView(
              id: 'acme-plugin',
              name: 'Acme Plugin',
              version: '1.0.0',
              command: 'node',
              args: ['index.js'],
              configSchema: [
                PluginConfigFieldView(
                  key: 'workspace',
                  label: 'Workspace',
                  type: 'string',
                  requiredField: true,
                ),
                PluginConfigFieldView(
                  key: 'apiToken',
                  label: 'API Token',
                  type: 'secret',
                ),
              ],
            ),
          ]
          ..currentIntegrations = [
            const IntegrationView(
              id: 'acme-plugin',
              kind: 'plugin',
              name: 'Acme Plugin',
              enabled: true,
              settings: {
                'command': 'node',
                'args': ['index.js'],
                'config': {'workspace': 'alpha'},
              },
              secretStatus: {
                'secrets.apiToken': IntegrationSecretStatusView(
                  configured: true,
                  hint: '••••abcd',
                ),
              },
            ),
          ]
          ..nextIntegrationTestResult = const IntegrationTestResultView(
            ok: true,
            summary: 'Plugin health check ok',
          );

        final blocs = await _connect(fake);
        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
              BlocProvider.value(value: blocs.plans),
            ],
            child: _wrapApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => PluginsStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scrollCtrl,
                      ),
                    ),
              ),
            ),
          ),
        );

        blocs.conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.plugins.row.acme-plugin')),
        );
        await tester.pumpAndSettle();

        // 1. Clean configured plugin: dispatches saved id only.
        final testBtn = find.byKey(
          const Key('shell.plugins.detail.testButton'),
        );
        await tester.ensureVisible(testBtn);
        await tester.tap(testBtn);
        await tester.pumpAndSettle();

        expect(fake.testCalls, hasLength(1));
        expect(fake.testCalls.last.id, 'acme-plugin');
        expect(fake.testCalls.last.integration, isNull);
        expect(fake.testCalls.last.clearSecrets, isNull);
        expect(find.textContaining('已保存配置测试通过'), findsOneWidget);

        // 2. Edit workspace field and check clear saved secret -> callout clears.
        final workspaceField = find.byKey(
          const Key('shell.integrations.editor.schema.workspace'),
        );
        await tester.ensureVisible(workspaceField);
        await tester.enterText(workspaceField, 'beta');
        await tester.pump();
        expect(
          find.byKey(const Key('shell.plugins.detail.testResult')),
          findsNothing,
        );

        final clearSecretLabel = find.text('清除已保存的 API Token');
        await tester.ensureVisible(clearSecretLabel);
        await tester.tap(clearSecretLabel);
        await tester.pumpAndSettle();

        // 3. Test dirty draft -> dispatches id, integration, clearSecrets.
        await tester.ensureVisible(testBtn);
        await tester.tap(testBtn);
        await tester.pumpAndSettle();

        expect(fake.testCalls, hasLength(2));
        expect(fake.testCalls.last.id, 'acme-plugin');
        expect(fake.testCalls.last.integration, isNotNull);
        expect(fake.testCalls.last.integration!.settings['config'], {
          'workspace': 'beta',
        });
        expect(fake.testCalls.last.clearSecrets, ['secrets.apiToken']);
        expect(
          fake.calls.where((c) => c.startsWith('integrations/save:')),
          isEmpty,
        );
        expect(find.textContaining('当前草稿测试通过'), findsOneWidget);
        expect(find.textContaining('尚未保存'), findsOneWidget);

        // 4. Clearing required field shows inline _formError without calling Hub.
        await tester.ensureVisible(workspaceField);
        await tester.enterText(workspaceField, '');
        await tester.pump();
        expect(
          find.byKey(const Key('shell.plugins.detail.testResult')),
          findsNothing,
        );

        await tester.ensureVisible(testBtn);
        await tester.tap(testBtn);
        await tester.pumpAndSettle();

        expect(fake.testCalls, hasLength(2));
        expect(
          find.byKey(const Key('shell.plugins.detail.formError')),
          findsOneWidget,
        );
        expect(find.text('请填写必填项：Workspace'), findsOneWidget);
      },
    );

    testWidgets(
      'unconfigured installed plugin displays 测试连接, validates required fields, and tests draft with id: null',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _DraftTestTransport()
          ..currentInstalledPlugins = [
            const InstalledPluginView(
              id: 'fresh-plugin',
              name: 'Fresh Plugin',
              version: '0.1.0',
              command: 'node',
              args: ['plugin.js'],
              configSchema: [
                PluginConfigFieldView(
                  key: 'endpoint',
                  label: 'Endpoint URL',
                  type: 'string',
                  requiredField: true,
                ),
              ],
            ),
          ]
          ..currentIntegrations = const [];

        final blocs = await _connect(fake);
        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
              BlocProvider.value(value: blocs.plans),
            ],
            child: _wrapApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => PluginsStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scrollCtrl,
                      ),
                    ),
              ),
            ),
          ),
        );

        blocs.conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.plugins.row.fresh-plugin')),
        );
        await tester.pumpAndSettle();

        // 测试连接 is visible even when config == null.
        final testBtn = find.byKey(
          const Key('shell.plugins.detail.testButton'),
        );
        expect(testBtn, findsOneWidget);

        // Missing required field blocks request and shows inline error.
        await tester.ensureVisible(testBtn);
        await tester.tap(testBtn);
        await tester.pumpAndSettle();
        expect(fake.testCalls, isEmpty);
        expect(
          find.byKey(const Key('shell.plugins.detail.formError')),
          findsOneWidget,
        );

        // Fill required field and test draft with id: null.
        final endpointField = find.byKey(
          const Key('shell.integrations.editor.schema.endpoint'),
        );
        await tester.ensureVisible(endpointField);
        await tester.enterText(endpointField, 'https://hooks.example.com');
        await tester.pump();

        final completer = Completer<IntegrationTestResultView>();
        fake.pendingTestResult = completer;

        await tester.ensureVisible(testBtn);
        await tester.tap(testBtn);
        await tester.pump();

        // Shows testing state while in-flight for unconfigured plugin.
        expect(find.text('测试中…'), findsOneWidget);
        expect(fake.testCalls, hasLength(1));
        expect(fake.testCalls.last.id, isNull);
        expect(fake.testCalls.last.integration, isNotNull);
        expect(fake.testCalls.last.integration!.id, 'fresh-plugin');
        expect(fake.testCalls.last.integration!.settings['config'], {
          'endpoint': 'https://hooks.example.com',
        });

        completer.complete(
          const IntegrationTestResultView(ok: true, summary: 'Draft connected'),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.plugins.detail.testResult')),
          findsOneWidget,
        );
        expect(find.textContaining('当前草稿测试通过'), findsOneWidget);
      },
    );
  });
}
