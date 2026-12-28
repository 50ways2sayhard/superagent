import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_entry_model.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';

import 'support/fake_transport.dart';

Future<
  ({
    ConnectionBloc connBloc,
    GovernanceBloc govBloc,
    ScrollController scrollController,
  })
>
_pumpIntegrationsStage(WidgetTester tester, FakeTransport fake) async {
  SharedPreferences.setMockInitialValues({});
  final storage = ConnectionStorage(await SharedPreferences.getInstance());
  final connBloc = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => fake,
    storage: storage,
  );
  final govBloc = GovernanceBloc(connection: connBloc);
  final scrollController = ScrollController();

  tester.view.physicalSize = const Size(1280, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() async {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    scrollController.dispose();
    await govBloc.close();
    await connBloc.close();
  });

  await tester.pumpWidget(
    MaterialApp(
      home: FTheme(
        data: systemCjkLightDesktopTheme,
        child: ActionToastHost(
          child: MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
            ],
            child: Scaffold(
              body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (ctx, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (ctx, gov) => PluginsStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scrollController,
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
      hubUrl: 'http://127.0.0.1:7788',
      token: 'admin-token',
    ),
  );
  await tester.pumpAndSettle();
  return (
    connBloc: connBloc,
    govBloc: govBloc,
    scrollController: scrollController,
  );
}

InstalledPluginView _mockPlugin({
  String id = 'mock-bot',
  String installMode = 'managed',
  String? authMode = 'device_code',
  bool missingPrereq = true,
  String? dir,
}) {
  return InstalledPluginView.fromJson({
    'id': id,
    'name': 'Mock Echo Bot',
    'version': '1.0.0',
    'description': 'Mock sa-plugin v1 bot',
    'sourceName': 'mockbot',
    'entry': {
      'command': 'node',
      'args': ['./index.mjs'],
    },
    'capabilities': {'channel': true, 'auth': true},
    'installMeta': {'mode': installMode, 'source': '/tmp/mock-bot'},
    'auth': {'mode': ?authMode},
    'setup': {
      'steps': [
        {
          'label': 'Prepare assets',
          'command': 'node',
          'args': ['./setup.mjs'],
        },
      ],
    },
    'prerequisiteStatus': [
      {
        'id': 'mock-cli',
        'label': 'Mock CLI',
        'kind': 'binary',
        'command': 'mock-demo-cli',
        'status': missingPrereq ? 'missing' : 'ok',
        'installCommand': 'brew install mock-demo-cli',
      },
    ],
    'dir': dir ?? '/tmp/plugins/$id',
  });
}

void main() {
  testWidgets(
    'install wizard runs preview -> confirm with runPrerequisites -> execute result',
    (tester) async {
      final fake = FakeTransport();
      fake.nextPluginPreview = {
        'plugin': {
          'id': 'mock-bot',
          'name': 'Mock Echo Bot',
          'version': '1.0.0',
          'description': 'Preview description',
          'sourceName': 'mockbot',
          'entry': {
            'command': 'node',
            'args': ['./index.mjs'],
          },
          'capabilities': {'channel': true, 'auth': true},
        },
        'source': {'kind': 'local', 'raw': '/tmp/mock-bot'},
        'mode': 'managed',
        'prerequisites': [
          {
            'id': 'mock-cli',
            'label': 'Mock CLI',
            'kind': 'binary',
            'command': 'mock-demo-cli',
            'status': 'missing',
            'minVersion': '1.0.0',
            'installCommand': 'brew install mock-demo-cli',
          },
        ],
        'missingPrerequisites': [
          {
            'id': 'mock-cli',
            'label': 'Mock CLI',
            'kind': 'binary',
            'command': 'mock-demo-cli',
            'status': 'missing',
            'minVersion': '1.0.0',
            'installCommand': 'brew install mock-demo-cli',
          },
        ],
        'setupSteps': [
          {
            'label': 'Prepare assets',
            'command': 'node',
            'args': ['./setup.mjs'],
          },
        ],
        'alreadyInstalled': false,
      };
      fake.nextPluginInstallResult = {
        'ok': true,
        'plugin': {
          'id': 'mock-bot',
          'name': 'Mock Echo Bot',
          'version': '1.0.0',
          'entry': {'command': 'node'},
        },
        'installedDir': '/tmp/plugins/mock-bot',
        'mode': 'managed',
        'installLogPath': '/tmp/plugins/mock-bot/install.log',
        'selfCheck': {'ok': true, 'summary': 'mock-bot healthy'},
        'logs': [
          {
            'label': 'Prepare assets',
            'command': 'node ./setup.mjs',
            'ok': true,
            'exitCode': 0,
            'durationMs': 42,
          },
        ],
      };

      await _pumpIntegrationsStage(tester, fake);

      await tester.tap(find.byKey(const Key('shell.plugins.moreMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.menu.install')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.plugins.installDialog')),
        findsOneWidget,
      );

      await tester.enterText(
        find.byKey(const Key('shell.plugins.install.sourceField')),
        '/tmp/mock-bot',
      );
      await tester.tap(
        find.byKey(const Key('shell.plugins.install.previewButton')),
      );
      await tester.pumpAndSettle();

      expect(fake.calls, contains('plugins/preview:/tmp/mock-bot'));
      expect(find.text('Mock Echo Bot v1.0.0'), findsOneWidget);
      expect(find.text('brew install mock-demo-cli'), findsOneWidget);
      expect(find.text('Prepare assets'), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('shell.plugins.install.runPrereqsCheckbox')),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.plugins.install.confirmButton')),
      );
      await tester.pumpAndSettle();

      expect(
        fake.calls,
        contains('plugins/install:/tmp/mock-bot:prereq=true:setup=true'),
      );
      expect(find.textContaining('自检结果：mock-bot healthy'), findsOneWidget);
    },
  );

  testWidgets('install wizard blocks incompatible plugins', (tester) async {
    final fake = FakeTransport();
    fake.nextPluginPreview = {
      'plugin': {
        'id': 'future-bot',
        'name': 'Future Bot',
        'version': '9.0.0',
        'entry': {'command': 'node'},
      },
      'source': {'kind': 'local', 'raw': '/tmp/future-bot'},
      'mode': 'managed',
      'compatibilityError': 'plugin requires Hub ">=9.0.0"',
      'prerequisites': const [],
      'missingPrerequisites': const [],
      'setupSteps': const [],
      'alreadyInstalled': false,
    };

    await _pumpIntegrationsStage(tester, fake);
    await tester.tap(find.byKey(const Key('shell.plugins.moreMenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('shell.plugins.menu.install')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('shell.plugins.install.sourceField')),
      '/tmp/future-bot',
    );
    await tester.tap(
      find.byKey(const Key('shell.plugins.install.previewButton')),
    );
    await tester.pumpAndSettle();

    expect(find.text('不兼容：plugin requires Hub ">=9.0.0"'), findsOneWidget);
    final confirmBtn = tester.widget<FButton>(
      find.byKey(const Key('shell.plugins.install.confirmButton')),
    );
    expect(confirmBtn.onPress, isNull);
  });

  testWidgets(
    'unified plugin list hides jargon, filters by search, toggles switch, and detail menu handles logs, reload, update, and 409 force-remove',
    (tester) async {
      final fake = FakeTransport();
      fake.currentInstalledPlugins = [
        _mockPlugin(id: 'mock-bot', installMode: 'managed'),
        _mockPlugin(id: 'dev-bot', installMode: 'link', missingPrereq: false),
      ];
      fake.nextPluginLogs = {
        'ok': true,
        'id': 'mock-bot',
        'logPath': '/tmp/plugins/mock-bot/install.log',
        'content': '[OK] setup finished cleanly',
        'truncated': false,
      };
      fake.nextPluginUpdateResult = {
        'ok': true,
        'plugin': {
          'id': 'mock-bot',
          'name': 'Mock Echo Bot',
          'version': '2.0.0',
          'entry': {'command': 'node'},
        },
        'installedDir': '/tmp/plugins/mock-bot',
        'mode': 'managed',
      };
      fake.nextRemovePluginError = const SuperAgentApiException(409, 'in use', {
        'activeIntegrations': ['inst-1'],
      });

      await _pumpIntegrationsStage(tester, fake);

      // Clean Paseo-style rows without internal jargon badges
      expect(find.text('已安装 · 2'), findsOneWidget);
      expect(find.text('托管'), findsNothing);
      expect(find.text('双向渠道'), findsNothing);
      expect(find.text('缺 1 项依赖'), findsOneWidget);

      // Search filters rows
      await tester.enterText(
        find.byKey(const Key('shell.plugins.search')),
        'dev-bot',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.plugins.row.dev-bot')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('shell.plugins.row.mock-bot')), findsNothing);
      await tester.enterText(find.byKey(const Key('shell.plugins.search')), '');
      await tester.pumpAndSettle();

      // Switch enables dev-bot directly
      await tester.tap(find.byKey(const Key('shell.plugins.toggle.dev-bot')));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('integrations/save:dev-bot'));

      // Link plugin detail menu hides update action
      await tester.tap(find.byKey(const Key('shell.plugins.row.dev-bot')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.plugins.detail.dev-bot')),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('shell.plugins.detail.moreMenu')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.plugins.update.dev-bot')),
        findsNothing,
      );
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.detail.back')));
      await tester.pumpAndSettle();

      // Open mock-bot detail -> menu actions
      await tester.tap(find.byKey(const Key('shell.plugins.row.mock-bot')));
      await tester.pumpAndSettle();

      // Logs dialog
      await tester.tap(find.byKey(const Key('shell.plugins.detail.moreMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.logs.mock-bot')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.plugins.logsDialog')), findsOneWidget);
      expect(find.text('[OK] setup finished cleanly'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();

      // Reload & Update
      await tester.tap(find.byKey(const Key('shell.plugins.detail.moreMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.reload.mock-bot')));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('plugins/reload:mock-bot'));

      await tester.tap(find.byKey(const Key('shell.plugins.detail.moreMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.update.mock-bot')));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('plugins/update:mock-bot'));

      // Remove triggers defensive 409 fallback when server reports active integration not in local state
      await tester.tap(find.byKey(const Key('shell.plugins.detail.moreMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.remove.mock-bot')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.plugins.remove.confirm.mock-bot')),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('inst-1'), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('shell.plugins.remove.forceConfirm.mock-bot')),
      );
      await tester.pumpAndSettle();
      expect(fake.calls, contains('plugins/remove:mock-bot:force=false'));
      expect(fake.calls, contains('plugins/remove:mock-bot:force=true'));
    },
  );

  testWidgets(
    'uninstalling a plugin with active integrations opens one pre-checked dialog and removes with force=true',
    (tester) async {
      final fake = FakeTransport();
      fake.currentInstalledPlugins = [
        _mockPlugin(id: 'mock-bot', installMode: 'link'),
      ];
      fake.currentIntegrations = [
        IntegrationView(
          id: 'inst-1',
          kind: 'plugin',
          name: 'Slack Prod',
          enabled: true,
          settings: const {
            'command': 'node',
            'args': ['/tmp/plugins/mock-bot/index.mjs'],
          },
          status: IntegrationRuntimeStatusView.fromJson({
            'state': 'ready',
            'pluginMeta': {'name': 'mock-bot', 'sourceName': 'mockbot'},
          }),
        ),
      ];

      await _pumpIntegrationsStage(tester, fake);

      await tester.tap(find.byKey(const Key('shell.plugins.row.mock-bot')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.detail.moreMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.remove.mock-bot')));
      await tester.pumpAndSettle();

      // Single confirmation dialog lists the active integration, accurate behavior copy, and link-mode note up front.
      expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
      expect(find.textContaining('Slack Prod (inst-1)'), findsOneWidget);
      expect(
        find.textContaining('强制卸载仅会删除插件文件，并保留上述启用中的集成配置。'),
        findsOneWidget,
      );
      expect(find.textContaining('强制停用并移除'), findsNothing);
      expect(find.textContaining('本地开发链接'), findsOneWidget);
      expect(find.text('强制卸载'), findsOneWidget);

      await tester.tap(
        find.byKey(const Key('shell.plugins.remove.confirm.mock-bot')),
      );
      await tester.pumpAndSettle();

      // Completed in a single pass with force=true; no second dialog.
      expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
      expect(
        fake.calls,
        isNot(contains('plugins/remove:mock-bot:force=false')),
      );
      expect(fake.calls, contains('plugins/remove:mock-bot:force=true'));
    },
  );

  testWidgets(
    'PluginDetailView setup_required, auth_required (device_code & browser_redirect manual code), and logout work end-to-end',
    (tester) async {
      final fake = FakeTransport();
      fake.currentInstalledPlugins = [_mockPlugin(id: 'mock-bot')];
      fake.nextPluginSetupResult = {
        'ok': true,
        'plugin': {
          'id': 'mock-bot',
          'name': 'Mock Echo Bot',
          'version': '1.0.0',
          'entry': {'command': 'node'},
        },
        'installedDir': '/tmp/plugins/mock-bot',
        'mode': 'managed',
      };
      fake.nextPluginLogs = {
        'ok': true,
        'id': 'mock-bot',
        'content': 'setup log entry',
        'truncated': false,
      };
      fake.currentIntegrations = [
        IntegrationView(
          id: 'setup-inst',
          kind: 'plugin',
          name: 'Setup Inst',
          enabled: true,
          settings: const {
            'command': 'node',
            'args': ['/tmp/plugins/mock-bot/index.mjs'],
          },
          status: IntegrationRuntimeStatusView.fromJson({
            'state': 'setup_required',
            'lastError': 'missing mock-demo-cli',
            'pluginMeta': {'name': 'mock-bot', 'sourceName': 'mockbot'},
            'remediation': {
              'missing': ['mock-demo-cli'],
              'installCommand': 'brew install mock-demo-cli',
            },
          }),
        ),
        IntegrationView(
          id: 'auth-inst',
          kind: 'plugin',
          name: 'Auth Device Inst',
          enabled: true,
          settings: const {'command': 'node'},
          status: IntegrationRuntimeStatusView.fromJson({
            'state': 'auth_required',
            'lastError': 'sign in required',
            'pluginMeta': {
              'name': 'device-plugin',
              'sourceName': 'devplug',
              'capabilities': {
                'auth': {
                  'modes': ['device_code'],
                },
              },
            },
          }),
        ),
        IntegrationView(
          id: 'oauth-inst',
          kind: 'plugin',
          name: 'Auth OAuth Inst',
          enabled: true,
          settings: const {'command': 'node'},
          status: IntegrationRuntimeStatusView.fromJson({
            'state': 'auth_required',
            'lastError': 'oauth required',
            'pluginMeta': {
              'name': 'oauth-plugin',
              'sourceName': 'oauthplug',
              'capabilities': {
                'auth': {
                  'modes': ['browser_redirect'],
                },
              },
            },
          }),
        ),
        IntegrationView(
          id: 'conn-inst',
          kind: 'plugin',
          name: 'Connected Vault Inst',
          enabled: true,
          settings: const {'command': 'node'},
          status: IntegrationRuntimeStatusView.fromJson({
            'state': 'connected',
            'vault': {
              'configured': true,
              'backend': 'file',
              'accountLabel': 'alice@example.com',
            },
            'pluginMeta': {'name': 'conn-plugin', 'sourceName': 'connplug'},
          }),
        ),
      ];

      await _pumpIntegrationsStage(tester, fake);

      // 1) setup_required card actions (inside detail view for mock-bot)
      await tester.tap(find.byKey(const Key('shell.plugins.row.mock-bot')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.integrations.fixSetup.setup-inst')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.plugins.setup.runPrereqs.mock-bot')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.plugins.setup.confirm.mock-bot')),
      );
      await tester.pumpAndSettle();
      expect(fake.calls, contains('plugins/setup:mock-bot:prereq=true'));

      await tester.tap(
        find.byKey(const Key('shell.integrations.viewLogs.setup-inst')),
      );
      await tester.pumpAndSettle();
      expect(find.text('setup log entry'), findsOneWidget);
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.detail.back')));
      await tester.pumpAndSettle();

      // 2) device_code auth dialog (inside detail view for auth-inst)
      fake.nextAuthBegin = {
        'ok': true,
        'integrationId': 'auth-inst',
        'sessionId': 'sess-dev-1',
        'mode': 'device_code',
        'verificationUrl': 'https://auth.example.com/device',
        'userCode': 'DEMO-1234',
        'intervalSec': 1,
      };
      fake.nextAuthPoll = {
        'ok': true,
        'integrationId': 'auth-inst',
        'sessionId': 'sess-dev-1',
        'status': 'completed',
        'message': 'device ok',
        'vault': {
          'configured': true,
          'backend': 'file',
          'accountLabel': 'alice@example.com',
        },
      };
      await tester.tap(find.byKey(const Key('shell.plugins.row.auth-inst')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.integrations.login.auth-inst')),
      );
      await tester.pumpAndSettle();
      expect(find.text('DEMO-1234'), findsOneWidget);
      expect(find.text('https://auth.example.com/device'), findsOneWidget);
      await tester.tap(find.byKey(const Key('shell.plugins.auth.pollButton')));
      await tester.pumpAndSettle();
      expect(fake.calls, contains('integrations/auth/poll:auth-inst'));
      expect(
        find.byKey(const Key('shell.plugins.auth.successBanner')),
        findsOneWidget,
      );
      expect(find.textContaining('alice@example.com'), findsWidgets);
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.detail.back')));
      await tester.pumpAndSettle();

      // 3) browser_redirect manual code fallback (inside detail view for oauth-inst)
      fake.nextAuthBegin = {
        'ok': true,
        'integrationId': 'oauth-inst',
        'sessionId': 'sess-oauth-1',
        'mode': 'browser_redirect',
        'authorizationUrl': 'https://auth.example.com/oauth',
        'redirectUri':
            'http://127.0.0.1:8787/api/v1/integrations/auth/callback',
      };
      await tester.tap(find.byKey(const Key('shell.plugins.row.oauth-inst')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.integrations.login.oauth-inst')),
      );
      await tester.pumpAndSettle();
      expect(find.text('https://auth.example.com/oauth'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('shell.plugins.auth.manualToggle')),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('shell.plugins.auth.manualCodeField')),
        'code-xyz',
      );
      await tester.tap(
        find.byKey(const Key('shell.plugins.auth.manualCompleteButton')),
      );
      await tester.pumpAndSettle();
      expect(
        fake.calls,
        contains('integrations/auth/complete:oauth-inst:code-xyz'),
      );
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.detail.back')));
      await tester.pumpAndSettle();

      // 4) Auth label in list + logout in detail view
      expect(find.textContaining('alice@example.com'), findsOneWidget);
      await tester.tap(find.byKey(const Key('shell.plugins.row.conn-inst')));
      await tester.pumpAndSettle();
      expect(find.text('已登录 · alice@example.com'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('shell.integrations.logout.conn-inst')),
      );
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.integrations.logout.confirm.conn-inst')),
      );
      await tester.pumpAndSettle();
      expect(fake.calls, contains('integrations/auth/logout:conn-inst'));
    },
  );

  testWidgets(
    'PluginDetailView displays external_cli connected detail instead of unauthorized',
    (tester) async {
      final fake = FakeTransport();
      fake.currentInstalledPlugins = [
        _mockPlugin(
          id: 'gitlab',
          installMode: 'managed',
          authMode: 'external_cli',
          missingPrereq: false,
        ),
      ];
      fake.currentIntegrations = [
        IntegrationView(
          id: 'gitlab',
          kind: 'plugin',
          name: 'GitLab',
          enabled: true,
          settings: const {
            'command': 'node',
            'config': {'authMode': 'glab', 'host': 'gitlab.example.com'},
          },
          status: IntegrationRuntimeStatusView.fromJson({
            'state': 'connected',
            'detail': '本机 glab 已登录 · @alice',
            'pluginMeta': {
              'name': 'gitlab',
              'sourceName': 'gitlab',
              'capabilities': {
                'auth': {
                  'modes': ['external_cli'],
                },
              },
            },
          }),
        ),
      ];

      await _pumpIntegrationsStage(tester, fake);
      await tester.tap(find.byKey(const Key('shell.plugins.row.gitlab')));
      await tester.pumpAndSettle();

      expect(find.text('本机 glab 已登录 · @alice'), findsOneWidget);
      expect(find.text('尚未授权'), findsNothing);
      expect(find.text('重新授权'), findsOneWidget);
    },
  );

  group('plugin matching pre-check and unified pairing', () {
    test('does not match sibling directory prefixes in args or command', () {
      final slack = _mockPlugin(id: 'slack', dir: '/plugins/slack');
      final slackTrailing = _mockPlugin(id: 'slack', dir: '/plugins/slack/');
      final slackWin = _mockPlugin(id: 'slack', dir: r'C:\plugins\slack');
      final slackWinTrailing = _mockPlugin(
        id: 'slack',
        dir: r'C:\plugins\slack\',
      );

      final siblingArgs = IntegrationView(
        id: 'inst-v2-args',
        kind: 'plugin',
        name: 'Slack V2 Args',
        enabled: true,
        settings: const {
          'command': 'node',
          'args': ['/plugins/slack-v2/index.mjs'],
        },
      );
      final siblingCmd = IntegrationView(
        id: 'inst-v2-cmd',
        kind: 'plugin',
        name: 'Slack V2 Cmd',
        enabled: true,
        settings: const {'command': '/plugins/slack-v2/bin/slack'},
      );
      final siblingWin = IntegrationView(
        id: 'inst-v2-win',
        kind: 'plugin',
        name: 'Slack V2 Win',
        enabled: true,
        settings: const {'command': r'C:\plugins\slack-v2\bin.exe'},
      );
      final realPosix = IntegrationView(
        id: 'inst-real',
        kind: 'plugin',
        name: 'Slack Real',
        enabled: true,
        settings: const {
          'command': 'node',
          'args': ['/plugins/slack/index.mjs'],
        },
      );
      final realWin = IntegrationView(
        id: 'inst-real-win',
        kind: 'plugin',
        name: 'Slack Real Win',
        enabled: true,
        settings: const {'command': r'C:\plugins\slack\bin.exe'},
      );

      expect(
        findActiveIntegrationsForPlugin([
          siblingArgs,
          siblingCmd,
          realPosix,
        ], slack),
        ['Slack Real (inst-real)'],
      );
      expect(
        findActiveIntegrationsForPlugin([
          siblingArgs,
          siblingCmd,
          realPosix,
        ], slackTrailing),
        ['Slack Real (inst-real)'],
      );
      expect(findActiveIntegrationsForPlugin([siblingWin, realWin], slackWin), [
        'Slack Real Win (inst-real-win)',
      ]);
      expect(
        findActiveIntegrationsForPlugin([
          siblingWin,
          realWin,
        ], slackWinTrailing),
        ['Slack Real Win (inst-real-win)'],
      );

      final entries = buildUnifiedPluginEntries([slack], [siblingArgs]);
      expect(entries.length, 2);
      expect(entries.first.id, 'slack');
      expect(entries.first.config, isNull);
      expect(entries.last.id, 'inst-v2-args');
    });

    test(
      'matches command-only plugins and exact plugin directory equality',
      () {
        final plugin = _mockPlugin(id: 'slack', dir: '/plugins/slack');
        final cmdSubpath = IntegrationView(
          id: 'cmd-only-1',
          kind: 'plugin',
          name: 'Slack Binary',
          enabled: true,
          settings: const {'command': '/plugins/slack/bin/slack-plugin'},
        );
        final cmdExact = IntegrationView(
          id: 'cmd-only-2',
          kind: 'plugin',
          name: 'Slack Exact',
          enabled: true,
          settings: const {'command': '/plugins/slack'},
        );

        expect(
          findActiveIntegrationsForPlugin([cmdSubpath, cmdExact], plugin),
          ['Slack Binary (cmd-only-1)', 'Slack Exact (cmd-only-2)'],
        );

        final entries = buildUnifiedPluginEntries([plugin], [cmdSubpath]);
        expect(entries.length, 1);
        expect(entries.single.config?.id, 'cmd-only-1');
      },
    );

    test('matches pluginMeta.name case-insensitively with trimming and ignores disabled integrations', () {
      final plugin = _mockPlugin(id: 'Mock-Bot', dir: '/plugins/mock-bot');
      final activeMixedCase = IntegrationView(
        id: 'custom-inst-1',
        kind: 'plugin',
        name: 'Mixed Case Active',
        enabled: true,
        settings: const {'command': 'node'},
        status: IntegrationRuntimeStatusView.fromJson({
          'state': 'ready',
          'pluginMeta': {'name': '  mock-bot  ', 'sourceName': 'mockbot'},
        }),
      );
      final disabledMatching = IntegrationView(
        id: 'custom-inst-2',
        kind: 'plugin',
        name: 'Disabled Match',
        enabled: false,
        settings: const {
          'command': 'node',
          'args': ['/plugins/mock-bot/index.mjs'],
        },
        status: IntegrationRuntimeStatusView.fromJson({
          'state': 'stopped',
          'pluginMeta': {'name': 'MOCK-BOT', 'sourceName': 'mockbot'},
        }),
      );

      expect(
        findActiveIntegrationsForPlugin([
          activeMixedCase,
          disabledMatching,
        ], plugin),
        ['Mixed Case Active (custom-inst-1)'],
      );

      // Disabled matching integration is still paired in unified list.
      final entries = buildUnifiedPluginEntries([plugin], [disabledMatching]);
      expect(entries.length, 1);
      expect(entries.single.config?.id, 'custom-inst-2');
    });

    test('handles empty plugin dir and missing or non-string settings.command without throwing', () {
      final emptyDirPlugin = _mockPlugin(id: 'empty-dir', dir: '');
      final validDirPlugin = _mockPlugin(
        id: 'valid-dir',
        dir: '/plugins/valid',
      );
      final missingCmd = IntegrationView(
        id: 'inst-missing-cmd',
        kind: 'plugin',
        name: 'Missing Cmd',
        enabled: true,
        settings: const {},
      );
      final nonStringCmd = IntegrationView(
        id: 'inst-int-cmd',
        kind: 'plugin',
        name: 'Non String Cmd',
        enabled: true,
        settings: const {'command': 12345, 'args': null},
      );

      expect(
        findActiveIntegrationsForPlugin([
          missingCmd,
          nonStringCmd,
        ], emptyDirPlugin),
        isEmpty,
      );
      expect(
        findActiveIntegrationsForPlugin([
          missingCmd,
          nonStringCmd,
        ], validDirPlugin),
        isEmpty,
      );
    });
  });

  testWidgets(
    'uninstalling /plugins/slack does not falsely trigger force pre-check for /plugins/slack-v2',
    (tester) async {
      final fake = FakeTransport();
      fake.currentInstalledPlugins = [
        _mockPlugin(id: 'slack', dir: '/plugins/slack'),
      ];
      fake.currentIntegrations = [
        IntegrationView(
          id: 'slack-v2-inst',
          kind: 'plugin',
          name: 'Slack V2',
          enabled: true,
          settings: const {
            'command': 'node',
            'args': ['/plugins/slack-v2/index.mjs'],
          },
        ),
      ];

      await _pumpIntegrationsStage(tester, fake);

      await tester.tap(find.byKey(const Key('shell.plugins.row.slack')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.detail.moreMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.plugins.remove.slack')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
      expect(find.text('确认卸载该插件？'), findsOneWidget);
      expect(find.textContaining('Slack V2'), findsNothing);
      expect(find.text('强制卸载'), findsNothing);

      await tester.tap(
        find.byKey(const Key('shell.plugins.remove.confirm.slack')),
      );
      await tester.pumpAndSettle();

      expect(fake.calls, contains('plugins/remove:slack:force=false'));
      expect(fake.calls, isNot(contains('plugins/remove:slack:force=true')));
    },
  );
}
