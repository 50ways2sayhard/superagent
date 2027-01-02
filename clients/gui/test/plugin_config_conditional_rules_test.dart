import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_detail_view.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_entry_model.dart';

InstalledPluginView _githubManifestWithConditionalRules() {
  return InstalledPluginView.fromJson({
    'id': 'github',
    'name': 'GitHub',
    'version': '1.0.0',
    'description': '监听仓库 PR 与 Issue 变更、回复评论，支持 gh 登录态、授权登录与 Webhook。',
    'sourceName': 'github',
    'entry': {
      'command': 'node',
      'args': ['./index.mjs'],
    },
    'capabilities': {'channel': true, 'notices': true, 'auth': true},
    'auth': {'mode': 'device_code'},
    'configSchema': [
      {
        'key': 'authMode',
        'label': '鉴权方式',
        'type': 'enum',
        'defaultValue': 'gh',
        'section': 'basic',
        'options': [
          {'value': 'gh', 'label': '本机 gh CLI 登录态'},
          {'value': 'device_code', 'label': 'GitHub Device Flow (Vault)'},
          {'value': 'token', 'label': 'Personal Access Token'},
          {'value': 'webhook_only', 'label': '仅被动 Webhook'},
        ],
      },
      {
        'key': 'repos',
        'label': '监听仓库（可选）',
        'type': 'string_list',
        'placeholder': 'owner/repo, owner/*',
        'section': 'basic',
      },
      {
        'key': 'oauthClientId',
        'label': 'OAuth App Client ID',
        'type': 'string',
        'placeholder': '输入 OAuth App Client ID',
        'section': 'advanced',
        'visibleWhen': {
          'authMode': {'equals': 'device_code'},
        },
        'requiredWhen': {
          'authMode': {'equals': 'device_code'},
        },
      },
      {
        'key': 'oauthScope',
        'label': 'OAuth Scope',
        'type': 'string',
        'defaultValue': 'repo read:user',
        'section': 'advanced',
        'visibleWhen': {
          'authMode': {'equals': 'device_code'},
        },
      },
      {
        'key': 'token',
        'label': 'Personal Access Token',
        'type': 'secret',
        'placeholder': '输入 Personal Access Token',
        'section': 'advanced',
        'visibleWhen': {
          'authMode': {'equals': 'token'},
        },
        'requiredWhen': {
          'authMode': {'equals': 'token'},
        },
      },
      {
        'key': 'webhookSecret',
        'label': 'Webhook 验签密钥',
        'type': 'secret',
        'placeholder': '校验 X-Hub-Signature-256',
        'section': 'advanced',
        'requiredWhen': {
          'authMode': {'equals': 'webhook_only'},
          'allowUnauthenticated': {'notEquals': true},
        },
      },
      {
        'key': 'allowUnauthenticated',
        'label': '允许未验签 Webhook（不推荐）',
        'type': 'boolean',
        'defaultValue': false,
        'section': 'advanced',
        'visibleWhen': {
          'authMode': {'equals': 'webhook_only'},
        },
      },
      {
        'key': 'ghBinary',
        'label': 'gh 路径',
        'type': 'string',
        'defaultValue': 'gh',
        'section': 'advanced',
        'visibleWhen': {
          'authMode': {'equals': 'gh'},
        },
      },
    ],
    'dir': '/tmp/plugins/github',
  });
}

Future<
  ({
    List<(IntegrationView, List<String>)> savedCalls,
    ScrollController scrollController,
  })
>
_pumpPluginDetail(
  WidgetTester tester, {
  required InstalledPluginView manifest,
  IntegrationView? config,
}) async {
  final savedCalls = <(IntegrationView, List<String>)>[];
  final scrollController = ScrollController();

  tester.view.physicalSize = const Size(1280, 1200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    scrollController.dispose();
  });

  await tester.pumpWidget(
    MaterialApp(
      home: AppTheme(
        data: systemCjkLightDesktopTheme,
        child: ActionToastHost(
          child: Scaffold(
            body: PluginDetailView(
              entry: PluginListEntry(
                id: manifest.id,
                manifest: manifest,
                config: config,
              ),
              isAdmin: true,
              isBusy: false,
              scrollController: scrollController,
              watches: const [],
              onBack: () {},
              onToggleEnabled: (_) {},
              onTest: () {},
              onRemove: () {},
              onLogin: () {},
              onLogout: () {},
              onRecheck: () {},
              onSave: (integration, clearSecrets) {
                savedCalls.add((integration, clearSecrets));
              },
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (savedCalls: savedCalls, scrollController: scrollController);
}

Future<void> _selectAuthMode(WidgetTester tester, String optionLabel) async {
  await tester.tap(
    find.byKey(const Key('shell.integrations.editor.schema.authMode')),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(optionLabel).last);
  await tester.pumpAndSettle();
}

void main() {
  group('PluginConfigFieldPredicateView deserialization and matching', () {
    test('parses equals, notEquals/not, in, notIn, and shorthand forms', () {
      final field = PluginConfigFieldView.fromJson({
        'key': 'webhookSecret',
        'label': 'Webhook 验签密钥',
        'type': 'secret',
        'section': 'advanced',
        'visibleWhen': {
          'authMode': ['webhook_only', 'token'],
        },
        'requiredWhen': {
          'authMode': {'equals': 'webhook_only'},
          'allowUnauthenticated': {'not': true},
        },
      });

      expect(field.isVisibleFor({'authMode': 'webhook_only'}), isTrue);
      expect(field.isVisibleFor({'authMode': 'token'}), isTrue);
      expect(field.isVisibleFor({'authMode': 'gh'}), isFalse);

      expect(
        field.isRequiredFor({
          'authMode': 'webhook_only',
          'allowUnauthenticated': false,
        }),
        isTrue,
      );
      expect(
        field.isRequiredFor({
          'authMode': 'webhook_only',
          'allowUnauthenticated': true,
        }),
        isFalse,
      );
      expect(
        field.isRequiredFor({
          'authMode': 'token',
          'allowUnauthenticated': false,
        }),
        isFalse,
      );

      final notInField = PluginConfigFieldView.fromJson({
        'key': 'customHeader',
        'label': 'Custom Header',
        'type': 'string',
        'visibleWhen': {
          'authMode': {
            'notIn': ['webhook_only'],
          },
        },
      });
      expect(notInField.isVisibleFor({'authMode': 'gh'}), isTrue);
      expect(notInField.isVisibleFor({'authMode': 'webhook_only'}), isFalse);
    });

    test(
      'backward compatibility when visibleWhen/requiredWhen are omitted',
      () {
        final field = PluginConfigFieldView.fromJson({
          'key': 'repo',
          'label': '仓库',
          'type': 'string',
          'required': true,
        });
        expect(field.visibleWhen, isNull);
        expect(field.requiredWhen, isNull);
        expect(field.isVisibleFor(const {}), isTrue);
        expect(field.isRequiredFor(const {}), isTrue);
      },
    );

    test('rejects unknown operators, non-finite numbers, and malformed predicate entries', () {
      // Unknown operator alone or mixed with a valid operator must be rejected (no silent drop).
      expect(
        PluginConfigFieldConditionView.tryFromJson({'regex': '.*'}),
        isNull,
      );
      expect(
        PluginConfigFieldConditionView.tryFromJson({
          'equals': 'token',
          'unknownOp': true,
        }),
        isNull,
      );
      // Conflicting not and notEquals must be rejected.
      expect(
        PluginConfigFieldConditionView.tryFromJson({
          'not': 'a',
          'notEquals': 'b',
        }),
        isNull,
      );
      // Non-finite numbers (NaN / Infinity) must be rejected as scalars and inside lists.
      expect(PluginConfigFieldConditionView.tryFromJson(double.nan), isNull);
      expect(
        PluginConfigFieldConditionView.tryFromJson(double.infinity),
        isNull,
      );
      expect(
        PluginConfigFieldConditionView.tryFromJson({
          'equals': double.negativeInfinity,
        }),
        isNull,
      );
      expect(
        PluginConfigFieldConditionView.tryFromJson({
          'in': [1, double.nan],
        }),
        isNull,
      );
      // Predicate must reject the whole object if any entry is invalid (no partial fail-open).
      expect(
        PluginConfigFieldPredicateView.tryFromJson({
          'authMode': 'token',
          'extra': {'unknownOp': 1},
        }),
        isNull,
      );
    });
  });

  group(
    'PluginDetailView conditional visibility, promotion, and validation',
    () {
      testWidgets(
        'switching authMode to token promotes Personal Access Token directly under authMode, validates on save, and clears stale error when switching back to gh',
        (tester) async {
          final manifest = _githubManifestWithConditionalRules();
          final ctx = await _pumpPluginDetail(tester, manifest: manifest);

          // Initially authMode=gh: token and oauthClientId are hidden.
          expect(
            find.byKey(const Key('shell.integrations.editor.schema.token')),
            findsNothing,
          );
          expect(
            find.byKey(
              const Key('shell.integrations.editor.schema.oauthClientId'),
            ),
            findsNothing,
          );

          // Switch authMode to Personal Access Token.
          await _selectAuthMode(tester, 'Personal Access Token');

          // token is promoted inline directly below authMode and above repos with '*' label.
          expect(
            find.byKey(const Key('shell.plugins.detail.promoted.token')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('shell.integrations.editor.schema.token')),
            findsOneWidget,
          );
          expect(find.text('Personal Access Token *'), findsOneWidget);
          expect(
            find.byKey(
              const Key('shell.integrations.editor.schema.oauthClientId'),
            ),
            findsNothing,
          );

          final authY = tester
              .getTopLeft(
                find.byKey(
                  const Key('shell.integrations.editor.schema.authMode'),
                ),
              )
              .dy;
          final tokenY = tester
              .getTopLeft(
                find.byKey(const Key('shell.plugins.detail.promoted.token')),
              )
              .dy;
          final reposY = tester
              .getTopLeft(
                find.byKey(const Key('shell.integrations.editor.schema.repos')),
              )
              .dy;
          expect(tokenY, greaterThan(authY));
          expect(tokenY, lessThan(reposY));

          // Clicking Save with empty token blocks submission with inline error.
          await tester.tap(find.byKey(const Key('shell.plugins.detail.save')));
          await tester.pumpAndSettle();
          expect(find.text('请填写必填项：Personal Access Token'), findsOneWidget);
          expect(ctx.savedCalls, isEmpty);

          // Switching back to gh hides token and clears the stale validation error.
          await _selectAuthMode(tester, '本机 gh CLI 登录态');
          expect(
            find.byKey(const Key('shell.integrations.editor.schema.token')),
            findsNothing,
          );
          expect(find.text('请填写必填项：Personal Access Token'), findsNothing);
        },
      );

      testWidgets(
        'device_code promotes oauthClientId as required, hides token/ghBinary, and blocks save until filled',
        (tester) async {
          final manifest = _githubManifestWithConditionalRules();
          final ctx = await _pumpPluginDetail(tester, manifest: manifest);

          await _selectAuthMode(tester, 'GitHub Device Flow (Vault)');

          expect(
            find.byKey(
              const Key('shell.plugins.detail.promoted.oauthClientId'),
            ),
            findsOneWidget,
          );
          expect(find.text('OAuth App Client ID *'), findsOneWidget);
          expect(
            find.byKey(const Key('shell.integrations.editor.schema.token')),
            findsNothing,
          );

          // Expand advanced settings: oauthScope visible, ghBinary hidden.
          await tester.tap(
            find.byKey(const Key('shell.plugins.detail.advancedToggle')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(
              const Key('shell.integrations.editor.schema.oauthScope'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('shell.integrations.editor.schema.ghBinary')),
            findsNothing,
          );

          // Empty oauthClientId blocks save.
          await tester.tap(find.byKey(const Key('shell.plugins.detail.save')));
          await tester.pumpAndSettle();
          expect(find.text('请填写必填项：OAuth App Client ID'), findsOneWidget);
          expect(ctx.savedCalls, isEmpty);

          // Entering oauthClientId allows save.
          await tester.enterText(
            find.byKey(
              const Key('shell.integrations.editor.schema.oauthClientId'),
            ),
            'Iv1.abcdef123456',
          );
          await tester.tap(find.byKey(const Key('shell.plugins.detail.save')));
          await tester.pumpAndSettle();
          expect(ctx.savedCalls, hasLength(1));
          final savedConfig =
              ctx.savedCalls.single.$1.settings['config']
                  as Map<String, dynamic>;
          expect(savedConfig['authMode'], 'device_code');
          expect(savedConfig['oauthClientId'], 'Iv1.abcdef123456');
        },
      );

      testWidgets(
        'webhook_only promotes webhookSecret unless allowUnauthenticated is enabled, and honors already configured secretStatus',
        (tester) async {
          final manifest = _githubManifestWithConditionalRules();
          final ctx = await _pumpPluginDetail(tester, manifest: manifest);

          await _selectAuthMode(tester, '仅被动 Webhook');

          expect(
            find.byKey(
              const Key('shell.plugins.detail.promoted.webhookSecret'),
            ),
            findsOneWidget,
          );
          expect(find.text('Webhook 验签密钥 *'), findsOneWidget);

          // Save blocked when webhookSecret is empty and allowUnauthenticated is false.
          await tester.tap(find.byKey(const Key('shell.plugins.detail.save')));
          await tester.pumpAndSettle();
          expect(find.text('请填写必填项：Webhook 验签密钥'), findsOneWidget);
          expect(ctx.savedCalls, isEmpty);

          // Expand advanced settings and enable allowUnauthenticated.
          await tester.tap(
            find.byKey(const Key('shell.plugins.detail.advancedToggle')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(
              const Key(
                'shell.integrations.editor.schema.allowUnauthenticated',
              ),
            ),
          );
          await tester.pumpAndSettle();

          // webhookSecret is no longer promoted as required, and save succeeds.
          expect(
            find.byKey(
              const Key('shell.plugins.detail.promoted.webhookSecret'),
            ),
            findsNothing,
          );
          await tester.tap(find.byKey(const Key('shell.plugins.detail.save')));
          await tester.pumpAndSettle();
          expect(ctx.savedCalls, hasLength(1));
        },
      );

      testWidgets(
        'honors existing secretStatus for required secret and preserves hidden field values in prevConfig on mode switch',
        (tester) async {
          final manifest = _githubManifestWithConditionalRules();
          final existingConfig = IntegrationView(
            id: 'github',
            kind: 'plugin',
            name: 'GitHub',
            enabled: true,
            settings: const {
              'command': 'node',
              'args': ['./index.mjs'],
              'config': {
                'authMode': 'device_code',
                'oauthClientId': 'Iv1.saved-client-id',
              },
            },
            secretStatus: const {
              'secrets.token': IntegrationSecretStatusView(
                configured: true,
                hint: 'ghp_****1234',
              ),
            },
          );
          final ctx = await _pumpPluginDetail(
            tester,
            manifest: manifest,
            config: existingConfig,
          );

          // Switch from device_code to token: token is already configured in secretStatus.
          await _selectAuthMode(tester, 'Personal Access Token');
          expect(
            find.byKey(const Key('shell.plugins.detail.promoted.token')),
            findsOneWidget,
          );

          // Save succeeds without re-entering token, and preserves hidden oauthClientId!
          await tester.tap(find.byKey(const Key('shell.plugins.detail.save')));
          await tester.pumpAndSettle();
          expect(ctx.savedCalls, hasLength(1));
          final savedConfig =
              ctx.savedCalls.single.$1.settings['config']
                  as Map<String, dynamic>;
          expect(savedConfig['authMode'], 'token');
          expect(savedConfig['oauthClientId'], 'Iv1.saved-client-id');
        },
      );
    },
  );
}
