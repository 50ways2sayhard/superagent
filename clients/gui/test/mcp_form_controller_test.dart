import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_form_controller.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_form_helpers.dart';

void main() {
  group('McpFormController defaults and hydration', () {
    test('initializes with expected defaults', () {
      final controller = McpFormController();
      addTearDown(controller.dispose);

      expect(controller.nameCtrl.text, isEmpty);
      expect(controller.commandCtrl.text, isEmpty);
      expect(controller.argsCtrl.text, isEmpty);
      expect(controller.urlCtrl.text, isEmpty);
      expect(controller.allowedToolsCtrl.text, isEmpty);
      expect(controller.blockedToolsCtrl.text, isEmpty);
      expect(controller.timeoutCtrl.text, '30000');
      expect(controller.envRows, isEmpty);
      expect(controller.headerRows, isEmpty);
      expect(controller.clearSecrets, isEmpty);
      expect(controller.transport, 'stdio');
      expect(controller.accessMode, 'read_only');
      expect(controller.advancedOpen, isFalse);
      expect(controller.isStdio, isTrue);
      expect(controller.activeKvRows, same(controller.envRows));
      expect(controller.activeKvPrefix, 'env');
      expect(controller.activeKvTitle, '环境变量');
    });

    test('loadFromIntegration hydrates all fields, KV rows, and resets prior state', () {
      final controller = McpFormController();
      addTearDown(controller.dispose);

      controller.envRows.add(McpKvRow(key: 'STALE', value: 'old'));
      controller.headerRows.add(McpKvRow(key: 'X-Old', value: '1'));
      controller.clearSecrets.add('env.OLD_SECRET');

      const item = IntegrationView(
        id: 'gitlab',
        kind: 'mcp',
        name: 'GitLab MCP',
        settings: {
          'transport': 'stdio',
          'accessMode': 'read_write',
          'command': '/opt/homebrew/bin/glab',
          'args': ['mcp', 'serve', '--dir=/tmp/my repo'],
          'url': 'https://mcp.example.com/sse',
          'allowedTools': ['glab_mr_*', 'glab_issue_list'],
          'blockedTools': ['delete_*'],
          'timeoutMs': 45000,
          'env': {'GITLAB_HOST': 'https://gitlab.example.com'},
          'headers': {'X-Client': 'superagent'},
        },
        secretStatus: {
          'env.GITLAB_TOKEN': IntegrationSecretStatusView(
            configured: true,
            hint: 'glpat-***',
          ),
          'headers.Authorization': IntegrationSecretStatusView(
            configured: true,
            hint: 'Bearer ***',
          ),
        },
      );

      controller.loadFromIntegration(item);

      expect(controller.nameCtrl.text, 'GitLab MCP');
      expect(controller.transport, 'stdio');
      expect(controller.accessMode, 'read_write');
      expect(controller.commandCtrl.text, '/opt/homebrew/bin/glab');
      expect(controller.argsCtrl.text, 'mcp serve "--dir=/tmp/my repo"');
      expect(controller.urlCtrl.text, 'https://mcp.example.com/sse');
      expect(controller.allowedToolsCtrl.text, 'glab_mr_*, glab_issue_list');
      expect(controller.blockedToolsCtrl.text, 'delete_*');
      expect(controller.timeoutCtrl.text, '45000');
      expect(controller.clearSecrets, isEmpty);

      expect(controller.envRows.map((r) => r.keyCtrl.text).toList(), [
        'GITLAB_HOST',
        'GITLAB_TOKEN',
      ]);
      expect(
        controller.envRows[0].valueCtrl.text,
        'https://gitlab.example.com',
      );
      expect(controller.envRows[1].valueCtrl.text, '');
      expect(controller.envRows[1].originalSavedKey, 'GITLAB_TOKEN');
      expect(controller.envRows[1].hint, 'glpat-***');

      expect(controller.headerRows.map((r) => r.keyCtrl.text).toList(), [
        'X-Client',
        'Authorization',
      ]);
      expect(controller.headerRows[1].originalSavedKey, 'Authorization');
    });

    test(
      'loadFromIntegration falls back to 30000 when timeoutMs is missing',
      () {
        final controller = McpFormController();
        addTearDown(controller.dispose);

        controller.timeoutCtrl.text = '12000';
        controller.loadFromIntegration(
          const IntegrationView(
            id: 'remote',
            kind: 'mcp',
            name: 'Remote',
            settings: {
              'transport': 'http',
              'url': 'https://mcp.example.com/mcp',
            },
          ),
        );

        expect(controller.transport, 'http');
        expect(controller.isStdio, isFalse);
        expect(controller.activeKvRows, same(controller.headerRows));
        expect(controller.activeKvPrefix, 'headers');
        expect(controller.activeKvTitle, '请求头');
        expect(controller.timeoutCtrl.text, '30000');
      },
    );
  });

  group('McpFormController validateAndBuildSettings', () {
    test('rejects empty or whitespace-only display name', () {
      final controller = McpFormController();
      addTearDown(controller.dispose);

      controller.nameCtrl.text = '   ';
      controller.commandCtrl.text = 'npx';

      final result = controller.validateAndBuildSettings();
      expect(result.isValid, isFalse);
      expect(result.error, '请填写显示名称');
    });

    test('rejects empty command for stdio transport', () {
      final controller = McpFormController();
      addTearDown(controller.dispose);

      controller.nameCtrl.text = 'Local MCP';
      controller.transport = 'stdio';
      controller.commandCtrl.text = '   ';

      final result = controller.validateAndBuildSettings();
      expect(result.isValid, isFalse);
      expect(result.error, '请填写启动命令');
    });

    test('rejects invalid URL prefix for http transport', () {
      final controller = McpFormController();
      addTearDown(controller.dispose);

      controller.nameCtrl.text = 'Remote MCP';
      controller.transport = 'http';

      for (final invalid in ['', 'mcp.example.com', 'ftp://mcp.example.com']) {
        controller.urlCtrl.text = invalid;
        final result = controller.validateAndBuildSettings();
        expect(result.isValid, isFalse);
        expect(result.error, '服务地址须以 http:// 或 https:// 开头');
      }
    });

    test(
      'builds valid stdio settings with args, tools, env, and sorted clears',
      () {
        final controller = McpFormController();
        addTearDown(controller.dispose);

        controller.nameCtrl.text = '  GitLab MCP  ';
        controller.transport = 'stdio';
        controller.accessMode = 'read_write';
        controller.commandCtrl.text = '  /usr/local/bin/glab  ';
        controller.argsCtrl.text = 'mcp serve "--flag=a b"';
        controller.allowedToolsCtrl.text = 'glab_mr_*， glab_issue_*';
        controller.blockedToolsCtrl.text = 'delete_*\nforce_*';
        controller.timeoutCtrl.text = '60000';
        controller.envRows.addAll([
          McpKvRow(key: 'GITLAB_HOST', value: 'https://gitlab.example.com'),
          McpKvRow(
            key: 'NEW_TOKEN',
            value: 'tok_123',
            originalSavedKey: 'OLD_TOKEN',
          ),
        ]);
        controller.clearSecrets.addAll([
          'env.Z_REMOVED',
          'env.A_REMOVED',
          'headers.Authorization',
        ]);

        final result = controller.validateAndBuildSettings();
        expect(result.isValid, isTrue);
        expect(result.error, isNull);
        expect(result.name, 'GitLab MCP');
        expect(result.settings, {
          'transport': 'stdio',
          'accessMode': 'read_write',
          'allowedTools': ['glab_mr_*', 'glab_issue_*'],
          'blockedTools': ['delete_*', 'force_*'],
          'timeoutMs': 60000,
          'command': '/usr/local/bin/glab',
          'args': ['mcp', 'serve', '--flag=a b'],
          'env': {
            'GITLAB_HOST': 'https://gitlab.example.com',
            'NEW_TOKEN': 'tok_123',
          },
        });
        expect(result.clearSecrets, [
          'env.A_REMOVED',
          'env.OLD_TOKEN',
          'env.Z_REMOVED',
        ]);
      },
    );

    test('builds valid http settings for both http:// and https:// URLs', () {
      final controller = McpFormController();
      addTearDown(controller.dispose);

      controller.nameCtrl.text = 'Remote MCP';
      controller.transport = 'http';
      controller.urlCtrl.text = '  http://127.0.0.1:8080/mcp  ';
      controller.headerRows.add(
        McpKvRow(key: 'Authorization', value: 'Bearer token'),
      );
      controller.clearSecrets.addAll([
        'headers.X-Old-B',
        'headers.X-Old-A',
        'env.IGNORED',
      ]);

      final httpRes = controller.validateAndBuildSettings();
      expect(httpRes.isValid, isTrue);
      expect(httpRes.settings, {
        'transport': 'http',
        'accessMode': 'read_only',
        'timeoutMs': 30000,
        'url': 'http://127.0.0.1:8080/mcp',
        'headers': {'Authorization': 'Bearer token'},
      });
      expect(httpRes.clearSecrets, ['headers.X-Old-A', 'headers.X-Old-B']);

      controller.urlCtrl.text = 'https://mcp.example.com/mcp';
      final httpsRes = controller.validateAndBuildSettings();
      expect(httpsRes.isValid, isTrue);
      expect(httpsRes.settings!['url'], 'https://mcp.example.com/mcp');
    });

    test('enforces timeoutMs inclusive bounds [1000, 300000]', () {
      final controller = McpFormController();
      addTearDown(controller.dispose);

      controller.nameCtrl.text = 'Timeout Test';
      controller.commandCtrl.text = 'node';

      for (final empty in ['', '   ']) {
        controller.timeoutCtrl.text = empty;
        final res = controller.validateAndBuildSettings();
        expect(res.isValid, isTrue, reason: 'timeout="$empty"');
        expect(
          res.settings!.containsKey('timeoutMs'),
          isFalse,
          reason: 'empty timeout should be omitted',
        );
      }

      for (final invalid in ['999', '0', '-1000', '300001', 'abc']) {
        controller.timeoutCtrl.text = invalid;
        final res = controller.validateAndBuildSettings();
        expect(res.isValid, isFalse, reason: 'timeout=$invalid should fail');
        expect(res.error, '超时时间须为 1000–300000 之间的整数（毫秒）');
      }

      for (final included in [1000, 30000, 300000]) {
        controller.timeoutCtrl.text = '$included';
        final res = controller.validateAndBuildSettings();
        expect(res.isValid, isTrue, reason: 'timeout=$included');
        expect(res.settings!['timeoutMs'], included);
      }
    });
  });

  group('McpFormController KV mutations and snapshots', () {
    testWidgets(
      'addKvRow and removeKvRow update rows and clearSecrets safely',
      (tester) async {
        final controller = McpFormController();
        addTearDown(controller.dispose);

        controller.loadFromIntegration(
          const IntegrationView(
            id: 'gitlab',
            kind: 'mcp',
            name: 'GitLab',
            settings: {'transport': 'stdio', 'command': 'glab'},
            secretStatus: {
              'env.GITLAB_TOKEN': IntegrationSecretStatusView(
                configured: true,
                hint: 'glpat-***',
              ),
            },
          ),
        );

        final initial = controller.snapshot();
        expect(controller.envRows, hasLength(1));

        controller.addKvRow(controller.envRows);
        expect(controller.envRows, hasLength(2));
        expect(controller.snapshot(), isNot(equals(initial)));

        controller.removeKvRow(controller.envRows, 0, 'env');
        expect(controller.envRows, hasLength(1));
        expect(controller.clearSecrets, {'env.GITLAB_TOKEN'});

        // Flush post-frame callback that disposes the removed row controllers.
        await tester.pump();

        final result = controller.validateAndBuildSettings();
        expect(result.isValid, isTrue);
        expect(result.clearSecrets, ['env.GITLAB_TOKEN']);
      },
    );

    test(
      'snapshot equality detects edits and ignores whitespace-only padding',
      () {
        final controller = McpFormController();
        addTearDown(controller.dispose);

        controller.nameCtrl.text = 'GitLab';
        controller.commandCtrl.text = 'glab';
        final baseline = controller.snapshot();

        controller.nameCtrl.text = '  GitLab  ';
        expect(controller.snapshot(), equals(baseline));

        controller.nameCtrl.text = 'GitLab Edited';
        expect(controller.snapshot(), isNot(equals(baseline)));
      },
    );
  });
}
