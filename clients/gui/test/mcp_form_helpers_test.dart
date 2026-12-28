import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_form_helpers.dart';

void main() {
  group('splitIntegrationList', () {
    test('splits ASCII commas, Chinese commas, and newlines with trimming', () {
      expect(splitIntegrationList(' alpha, beta，gamma\n delta ,\n， epsilon '), [
        'alpha',
        'beta',
        'gamma',
        'delta',
        'epsilon',
      ]);
    });

    test('returns empty list for blank or delimiter-only input', () {
      expect(splitIntegrationList(''), isEmpty);
      expect(splitIntegrationList(' , ， \n\n '), isEmpty);
    });
  });

  group('populateMcpKvRows', () {
    test(
      'merges envKeys, env map, and secretStatus in order without duplicates',
      () {
        const item = IntegrationView(
          id: 'gitlab',
          kind: 'mcp',
          name: 'GitLab',
          settings: {
            'envKeys': ['GITLAB_HOST', '  GITLAB_TOKEN  ', ''],
            'env': {
              'GITLAB_HOST': 'https://gitlab.example.com',
              'GITLAB_TOKEN': 'should-be-masked',
              'EXTRA_ENV': 'plain-val',
            },
          },
          secretStatus: {
            'env.GITLAB_TOKEN': IntegrationSecretStatusView(
              configured: true,
              hint: 'glpat-***',
            ),
            'env.SECRET_ONLY': IntegrationSecretStatusView(
              configured: true,
              hint: '••••',
            ),
            'headers.Authorization': IntegrationSecretStatusView(
              configured: true,
              hint: 'Bearer ***',
            ),
          },
        );

        final rows = <McpKvRow>[];
        addTearDown(() => disposeMcpKvRows(rows));

        populateMcpKvRows(rows, 'env', item);

        expect(rows.map((r) => r.keyCtrl.text).toList(), [
          'GITLAB_HOST',
          'GITLAB_TOKEN',
          'EXTRA_ENV',
          'SECRET_ONLY',
        ]);

        expect(rows[0].valueCtrl.text, 'https://gitlab.example.com');
        expect(rows[0].originalSavedKey, isNull);
        expect(rows[0].hint, isNull);

        expect(rows[1].valueCtrl.text, '');
        expect(rows[1].originalSavedKey, 'GITLAB_TOKEN');
        expect(rows[1].hint, 'glpat-***');

        expect(rows[2].valueCtrl.text, 'plain-val');
        expect(rows[2].originalSavedKey, isNull);

        expect(rows[3].valueCtrl.text, '');
        expect(rows[3].originalSavedKey, 'SECRET_ONLY');
        expect(rows[3].hint, '••••');
      },
    );

    test('populates headers using headerKeys and headers prefix', () {
      const item = IntegrationView(
        id: 'remote',
        kind: 'mcp',
        name: 'Remote',
        settings: {
          'headerKeys': ['X-Workspace'],
          'headers': {'X-Workspace': 'acme', 'X-Unconfigured': 'raw'},
        },
        secretStatus: {
          'headers.X-Unconfigured': IntegrationSecretStatusView(
            configured: false,
            hint: 'unused',
          ),
          'headers.Authorization': IntegrationSecretStatusView(
            configured: true,
            hint: 'Bearer ***',
          ),
          'env.IGNORED': IntegrationSecretStatusView(configured: true),
        },
      );

      final rows = <McpKvRow>[];
      addTearDown(() => disposeMcpKvRows(rows));

      populateMcpKvRows(rows, 'headers', item);

      expect(rows.map((r) => r.keyCtrl.text).toList(), [
        'X-Workspace',
        'X-Unconfigured',
        'Authorization',
      ]);
      expect(rows[0].valueCtrl.text, 'acme');
      expect(rows[0].originalSavedKey, isNull);
      expect(rows[1].valueCtrl.text, 'raw');
      expect(rows[1].originalSavedKey, isNull);
      expect(rows[1].hint, 'unused');
      expect(rows[2].valueCtrl.text, '');
      expect(rows[2].originalSavedKey, 'Authorization');
      expect(rows[2].hint, 'Bearer ***');
    });
  });

  group('collectMcpKv', () {
    test(
      'collects trimmed non-empty values and scopes pending clears to prefix',
      () {
        final rows = [
          McpKvRow(key: '  API_KEY ', value: '  secret123  '),
          McpKvRow(key: 'EMPTY_VAL', value: '   '),
          McpKvRow(key: '   ', value: 'orphan'),
        ];
        addTearDown(() => disposeMcpKvRows(rows));

        final pendingClears = {'env.OLD_KEY', 'headers.Authorization'};
        final result = collectMcpKv(rows, 'env', pendingClears);

        expect(result.values, {'API_KEY': 'secret123'});
        expect(result.clears, {'env.OLD_KEY'});
        expect(pendingClears, {'env.OLD_KEY', 'headers.Authorization'});
      },
    );

    test('clears renamed saved key and removes clear when overwritten with non-empty value', () {
      final rows = [
        McpKvRow(
          key: 'NEW_TOKEN',
          value: 'fresh-val',
          originalSavedKey: 'OLD_TOKEN',
        ),
        McpKvRow(key: 'REUSED_KEY', value: 'replacement'),
        McpKvRow(
          key: 'UNCHANGED_SECRET',
          value: '',
          originalSavedKey: 'UNCHANGED_SECRET',
        ),
      ];
      addTearDown(() => disposeMcpKvRows(rows));

      final result = collectMcpKv(rows, 'env', {'env.REUSED_KEY'});

      expect(result.values, {
        'NEW_TOKEN': 'fresh-val',
        'REUSED_KEY': 'replacement',
      });
      expect(result.clears, {'env.OLD_TOKEN'});
    });

    test('clears renamed saved key even when new value is empty', () {
      final rows = [
        McpKvRow(
          key: 'RENAMED_ONLY',
          value: '',
          originalSavedKey: 'ORIGINAL_KEY',
        ),
      ];
      addTearDown(() => disposeMcpKvRows(rows));

      final result = collectMcpKv(rows, 'headers', const {});

      expect(result.values, isEmpty);
      expect(result.clears, {'headers.ORIGINAL_KEY'});
    });
  });

  group('removeMcpKvRow and disposeMcpKvRows', () {
    test('removes row, records saved secret clear key, and returns row for deferred disposal', () {
      final savedRow = McpKvRow(
        key: 'TOKEN',
        value: '',
        originalSavedKey: 'TOKEN',
      );
      final plainRow = McpKvRow(key: 'HOST', value: 'localhost');
      final rows = [savedRow, plainRow];
      final clearSecrets = <String>{};

      final removedSaved = removeMcpKvRow(rows, 0, 'env', clearSecrets);
      expect(removedSaved, same(savedRow));
      expect(rows, [plainRow]);
      expect(clearSecrets, {'env.TOKEN'});
      // Row controller is still usable until caller disposes it post-frame.
      expect(removedSaved.keyCtrl.text, 'TOKEN');
      removedSaved.dispose();

      final removedPlain = removeMcpKvRow(rows, 0, 'env', clearSecrets);
      expect(removedPlain, same(plainRow));
      expect(rows, isEmpty);
      expect(clearSecrets, {'env.TOKEN'});
      removedPlain.dispose();
    });

    test('disposeMcpKvRows clears the list', () {
      final rows = [
        McpKvRow(key: 'A', value: '1'),
        McpKvRow(key: 'B', value: '2'),
      ];

      disposeMcpKvRows(rows);
      expect(rows, isEmpty);
    });
  });

  group('formatMcpAdvancedSummary', () {
    test('returns default label when all fields are empty or invalid', () {
      expect(
        formatMcpAdvancedSummary(
          allowedToolsText: '',
          blockedToolsText: ' , ',
          timeoutText: 'not-a-number',
        ),
        '高级设置',
      );
      expect(
        formatMcpAdvancedSummary(
          allowedToolsText: '',
          blockedToolsText: '',
          timeoutText: '0',
        ),
        '高级设置',
      );
    });

    test('formats allowed, blocked, and rounded timeout parts', () {
      expect(
        formatMcpAdvancedSummary(
          allowedToolsText: 'tool_a, tool_b，tool_c',
          blockedToolsText: 'bad_1\nbad_2',
          timeoutText: '30000',
        ),
        '高级设置 · 允许 3 条规则 · 禁用 2 条 · 超时 30s',
      );

      expect(
        formatMcpAdvancedSummary(
          allowedToolsText: '',
          blockedToolsText: '',
          timeoutText: '1500',
        ),
        '高级设置 · 超时 2s',
      );
    });
  });
}
