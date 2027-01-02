import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/ui_labels.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/executors/executor_card.dart';
import 'package:superagent_gui/features/governance/ui/executors/executor_editor_card.dart';

Widget _wrapWithTheme(Widget child) {
  return MaterialApp(
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: SizedBox(width: 720, child: child),
        ),
      ),
    ),
  );
}

void main() {
  group('FleetProfileView budget caps and env serialization', () {
    test('parses camelCase and snake_case fields and round-trips toJson', () {
      final fromCamel = FleetProfileView.fromJson({
        'id': 'claude-guarded',
        'agent': 'claude_code',
        'providerName': 'anthropic',
        'providerKind': 'approved_saas',
        'model': 'claude-sonnet-4-6',
        'satisfies': ['coder.high'],
        'capabilities': ['tools:write'],
        'maxConcurrent': 3,
        'maxCostUsd': 5.5,
        'maxTurns': 40,
        'env': {
          'ANTHROPIC_BASE_URL': kProfileEnvMask,
          'HTTPS_PROXY': kProfileEnvMask,
        },
      });

      expect(fromCamel.maxConcurrent, 3);
      expect(fromCamel.maxCostUsd, 5.5);
      expect(fromCamel.maxTurns, 40);
      expect(fromCamel.env, {
        'ANTHROPIC_BASE_URL': kProfileEnvMask,
        'HTTPS_PROXY': kProfileEnvMask,
      });

      final json = fromCamel.toJson();
      expect(json['maxConcurrent'], 3);
      expect(json['maxCostUsd'], 5.5);
      expect(json['maxTurns'], 40);
      expect(json['env'], {
        'ANTHROPIC_BASE_URL': kProfileEnvMask,
        'HTTPS_PROXY': kProfileEnvMask,
      });

      final fromSnake = FleetProfileView.fromJson({
        'id': 'codex-guarded',
        'agent': 'codex',
        'providerName': 'openai',
        'providerKind': 'approved_saas',
        'satisfies': ['coder.high'],
        'capabilities': ['tools:write'],
        'max_concurrent': 2,
        'max_cost_usd': 10,
        'max_turns': 25,
      });

      expect(fromSnake.maxConcurrent, 2);
      expect(fromSnake.maxCostUsd, 10.0);
      expect(fromSnake.maxTurns, 25);
      expect(fromSnake.env, isEmpty);
      expect(fromSnake.toJson().containsKey('env'), isFalse);
    });
  });

  group('validateExecutorForm budget caps and env rules', () {
    String? validate({
      String agent = 'claude_code',
      List<String> args = const [],
      String maxConcurrent = '',
      String maxCostUsd = '',
      String maxTurns = '',
      List<(String, String)> envEntries = const [],
    }) {
      return validateExecutorForm(
        id: 'claude-prod',
        agent: agent,
        providerName: 'anthropic',
        providerKind: 'approved_saas',
        satisfies: const ['coder.high'],
        args: args,
        existingIds: const {},
        maxConcurrentText: maxConcurrent,
        maxCostUsdText: maxCostUsd,
        maxTurnsText: maxTurns,
        envEntries: envEntries.map((e) => (key: e.$1, value: e.$2)).toList(),
      );
    }

    test('accepts valid positive caps and valid env entries', () {
      expect(
        validate(
          maxConcurrent: '3',
          maxCostUsd: '5.25',
          maxTurns: '40',
          envEntries: const [
            ('ANTHROPIC_BASE_URL', 'https://proxy.example.com'),
            ('HTTP_PROXY', 'http://127.0.0.1:8080'),
          ],
        ),
        isNull,
      );
    });

    test('rejects non-positive or malformed budget caps', () {
      expect(validate(maxConcurrent: '0'), isNotNull);
      expect(validate(maxConcurrent: '-2'), isNotNull);
      expect(validate(maxConcurrent: '1.5'), isNotNull);
      expect(validate(maxCostUsd: '0'), isNotNull);
      expect(validate(maxCostUsd: '-1.5'), isNotNull);
      expect(validate(maxCostUsd: 'abc'), isNotNull);
      expect(validate(maxTurns: '0'), isNotNull);
      expect(validate(maxTurns: '-10'), isNotNull);
      expect(validate(maxTurns: '2.5'), isNotNull);
    });

    test('gates maxCostUsd validation by agent capability', () {
      expect(agentSupportsMaxCostUsd('claude_code'), isTrue);
      expect(agentSupportsMaxCostUsd('pi'), isTrue);
      expect(agentSupportsMaxCostUsd('codex'), isFalse);

      expect(validate(agent: 'claude_code', maxCostUsd: '5.0'), isNull);
      expect(validate(agent: 'pi', maxCostUsd: '3.25'), isNull);
      expect(validate(agent: 'codex', maxCostUsd: ''), isNull);
      expect(validate(agent: 'codex', maxCostUsd: '5.0'), isNotNull);
    });

    test(
      'rejects invalid, reserved SA_*, duplicate, or keyless env entries',
      () {
        expect(validate(envEntries: const [('', 'value')]), isNotNull);
        expect(validate(envEntries: const [('123BAD', 'v')]), isNotNull);
        expect(validate(envEntries: const [('BAD-KEY', 'v')]), isNotNull);
        expect(validate(envEntries: const [('SA_TICKET', 'v')]), isNotNull);
        expect(validate(envEntries: const [('sa_dir', 'v')]), isNotNull);
        expect(
          validate(envEntries: const [('API_BASE', 'a'), ('API_BASE', 'b')]),
          isNotNull,
        );
      },
    );

    test(
      'rejects Claude Code CLI budget flag conflicts including repeated flags',
      () {
        expect(
          validate(
            agent: 'claude_code',
            maxCostUsd: '5',
            args: const ['--max-budget-usd', '10'],
          ),
          isNotNull,
        );
        expect(
          validate(
            agent: 'claude_code',
            maxCostUsd: '5',
            args: const ['--max-budget-usd', '5', '--max-budget-usd', '999'],
          ),
          isNotNull,
        );
        expect(
          validate(
            agent: 'claude_code',
            maxTurns: '20',
            args: const ['--max-turns=30'],
          ),
          isNotNull,
        );
        expect(
          validate(
            agent: 'claude_code',
            maxTurns: '20',
            args: const ['--max-turns=20', '--max-turns=99'],
          ),
          isNotNull,
        );
        // No conflict when budget cap field is empty.
        expect(
          validate(
            agent: 'claude_code',
            args: const ['--max-budget-usd', '10', '--max-turns', '30'],
          ),
          isNull,
        );
      },
    );

    test('rejects blocked loader/runtime env vars and literal mask placeholder on new or renamed keys', () {
      expect(
        validate(envEntries: const [('LD_PRELOAD', '/tmp/a.so')]),
        isNotNull,
      );
      expect(
        validate(envEntries: const [('DYLD_INSERT_LIBRARIES', '/tmp/a.dylib')]),
        isNotNull,
      );
      expect(
        validate(envEntries: const [('NODE_OPTIONS', '--inspect')]),
        isNotNull,
      );
      expect(validate(envEntries: const [('CLAUDECODE', '1')]), isNotNull);
      expect(
        validate(envEntries: const [('NEW_SECRET', kProfileEnvMask)]),
        isNotNull,
      );
      // Saved key with mask placeholder is accepted when listed in savedEnvKeys.
      expect(
        validateExecutorForm(
          id: 'claude-prod',
          agent: 'claude_code',
          providerName: 'anthropic',
          providerKind: 'approved_saas',
          satisfies: const ['coder.high'],
          existingIds: const {},
          envEntries: const [(key: 'SAVED_KEY', value: kProfileEnvMask)],
          savedEnvKeys: const {'SAVED_KEY'},
        ),
        isNull,
      );
    });
  });

  group('ExecutorEditorCard widget', () {
    testWidgets('edits budget caps and env rows and emits expected profile', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      FleetProfileView? savedProfile;

      await tester.pumpWidget(
        _wrapWithTheme(
          ExecutorEditorCard(
            gov: const GovernanceState(),
            onCancel: () {},
            onSave: (profile, _) => savedProfile = profile,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Fill profile ID and Run Limits & Guardrails fields.
      await tester.enterText(
        find.byKey(const Key('shell.executors.idField')),
        'claude-budgeted',
      );
      await tester.enterText(
        find.byKey(const Key('shell.executors.maxConcurrentField')),
        '3',
      );
      await tester.enterText(
        find.byKey(const Key('shell.executors.maxCostUsdField')),
        '7.5',
      );
      await tester.enterText(
        find.byKey(const Key('shell.executors.maxTurnsField')),
        '35',
      );
      await tester.pumpAndSettle();

      // Expand Advanced Settings to access Environment Variables.
      await tester.tap(find.byKey(const Key('shell.executors.advancedToggle')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.executors.envSection')),
        findsOneWidget,
      );

      // Add two env rows.
      await tester.tap(find.byKey(const Key('shell.executors.addEnvButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.executors.addEnvButton')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const Key('shell.executors.envKey.0')),
        'ANTHROPIC_BASE_URL',
      );
      await tester.enterText(
        find.byKey(const Key('shell.executors.envValue.0')),
        'https://gateway.internal',
      );
      await tester.enterText(
        find.byKey(const Key('shell.executors.envKey.1')),
        'TEMP_REMOVE_ME',
      );
      await tester.pumpAndSettle();

      // Value field is obscured by default; tapping reveal toggles obscureText.
      final valueFieldBefore = tester.widget<SaTextField>(
        find.byKey(const Key('shell.executors.envValue.0')),
      );
      expect(valueFieldBefore.obscureText, isTrue);

      await tester.tap(find.byKey(const Key('shell.executors.envReveal.0')));
      await tester.pumpAndSettle();

      final valueFieldAfter = tester.widget<SaTextField>(
        find.byKey(const Key('shell.executors.envValue.0')),
      );
      expect(valueFieldAfter.obscureText, isFalse);

      // Remove second row.
      await tester.tap(find.byKey(const Key('shell.executors.envRemove.1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.executors.envKey.1')), findsNothing);

      // Save profile.
      final saveButton = find.byKey(const Key('shell.executors.saveButton'));
      await tester.ensureVisible(saveButton);
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      expect(savedProfile, isNotNull);
      expect(savedProfile!.id, 'claude-budgeted');
      expect(savedProfile!.maxConcurrent, 3);
      expect(savedProfile!.maxCostUsd, 7.5);
      expect(savedProfile!.maxTurns, 35);
      expect(savedProfile!.env, {
        'ANTHROPIC_BASE_URL': 'https://gateway.internal',
      });
    });

    testWidgets('preserves masked env values when editing existing profile', (
      tester,
    ) async {
      FleetProfileView? savedProfile;
      final existing = FleetProfileView(
        id: 'claude-existing',
        agent: 'claude_code',
        providerName: 'anthropic',
        providerKind: 'approved_saas',
        satisfies: const ['coder.high'],
        capabilities: const ['tools:write'],
        maxConcurrent: 2,
        maxCostUsd: 5.0,
        maxTurns: 40,
        env: const {'CUSTOM_TOKEN': kProfileEnvMask},
      );

      await tester.pumpWidget(
        _wrapWithTheme(
          ExecutorEditorCard(
            gov: GovernanceState(profiles: [existing]),
            initialProfile: existing,
            onCancel: () {},
            onSave: (profile, _) => savedProfile = profile,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Change only maxTurns and save.
      await tester.enterText(
        find.byKey(const Key('shell.executors.maxTurnsField')),
        '50',
      );
      await tester.pumpAndSettle();

      final saveButton = find.byKey(const Key('shell.executors.saveButton'));
      await tester.ensureVisible(saveButton);
      await tester.tap(saveButton);
      await tester.pumpAndSettle();

      expect(savedProfile, isNotNull);
      expect(savedProfile!.maxTurns, 50);
      expect(savedProfile!.env, {'CUSTOM_TOKEN': kProfileEnvMask});
    });

    testWidgets(
      'keeps saved env value empty with hint, disables reveal until edited, replaces cleanly, and shows env count in header',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        FleetProfileView? savedProfile;
        final existing = FleetProfileView(
          id: 'codex-existing',
          agent: 'codex',
          providerName: 'openai',
          providerKind: 'approved_saas',
          satisfies: const ['coder.high'],
          capabilities: const ['tools:write'],
          env: const {'OPENAI_API_KEY': kProfileEnvMask},
        );

        await tester.pumpWidget(
          _wrapWithTheme(
            ExecutorEditorCard(
              gov: GovernanceState(profiles: [existing]),
              initialProfile: existing,
              onCancel: () {},
              onSave: (profile, _) => savedProfile = profile,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Codex disables cost cap field, points to maxTurns, and shows env count in header.
        final costField = tester.widget<SaTextField>(
          find.byKey(const Key('shell.executors.maxCostUsdField')),
        );
        expect(costField.enabled, isFalse);
        expect(costField.hint, 'Codex CLI 暂不支持');
        expect(find.text('Codex CLI 不上报费用，请改用「最大轮次」控制上限'), findsOneWidget);
        expect(find.textContaining('环境变量（1 项）'), findsOneWidget);

        // Expand Advanced Settings.
        await tester.tap(
          find.byKey(const Key('shell.executors.advancedToggle')),
        );
        await tester.pumpAndSettle();

        // Saved secret field must start empty with saved hint (never pre-filled with bullets).
        final valueField = tester.widget<SaTextField>(
          find.byKey(const Key('shell.executors.envValue.0')),
        );
        expect(valueField.hint, '已保存（留空保持不变）');
        expect(find.text(kProfileEnvMask), findsNothing);

        // Entering a new value replaces cleanly without prefixing bullets.
        await tester.enterText(
          find.byKey(const Key('shell.executors.envValue.0')),
          'sk-fresh-secret',
        );
        await tester.pumpAndSettle();

        final saveButton = find.byKey(const Key('shell.executors.saveButton'));
        await tester.ensureVisible(saveButton);
        await tester.tap(saveButton);
        await tester.pumpAndSettle();

        expect(savedProfile, isNotNull);
        expect(savedProfile!.env, {'OPENAI_API_KEY': 'sk-fresh-secret'});
      },
    );

    testWidgets(
      'disables maxCostUsd on codex, preserves draft when switching agents, and omits maxCostUsd on codex save',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        FleetProfileView? savedProfile;

        await tester.pumpWidget(
          _wrapWithTheme(
            ExecutorEditorCard(
              gov: const GovernanceState(),
              onCancel: () {},
              onSave: (profile, _) => savedProfile = profile,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Start on Claude Code and enter draft maxCostUsd.
        await tester.enterText(
          find.byKey(const Key('shell.executors.idField')),
          'agent-switch-test',
        );
        await tester.enterText(
          find.byKey(const Key('shell.executors.maxCostUsdField')),
          '6.25',
        );
        await tester.enterText(
          find.byKey(const Key('shell.executors.maxTurnsField')),
          '30',
        );
        await tester.pumpAndSettle();

        // Switch to Codex -> field disables, shows placeholder & helper copy.
        await tester.tap(find.byKey(const Key('shell.executors.agentSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Codex CLI').last);
        await tester.pumpAndSettle();

        final codexCostField = tester.widget<SaTextField>(
          find.byKey(const Key('shell.executors.maxCostUsdField')),
        );
        expect(codexCostField.enabled, isFalse);
        expect(codexCostField.hint, 'Codex CLI 暂不支持');
        expect(find.text('Codex CLI 不上报费用，请改用「最大轮次」控制上限'), findsOneWidget);

        // Switch back to Claude Code -> field re-enables with draft intact.
        await tester.tap(find.byKey(const Key('shell.executors.agentSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Claude Code').last);
        await tester.pumpAndSettle();

        final restoredCostField = tester.widget<SaTextField>(
          find.byKey(const Key('shell.executors.maxCostUsdField')),
        );
        expect(restoredCostField.enabled, isTrue);
        expect(restoredCostField.controller?.text, '6.25');

        // Switch to Pi -> field remains enabled with draft intact.
        await tester.tap(find.byKey(const Key('shell.executors.agentSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('pi Agent').last);
        await tester.pumpAndSettle();

        final piCostField = tester.widget<SaTextField>(
          find.byKey(const Key('shell.executors.maxCostUsdField')),
        );
        expect(piCostField.enabled, isTrue);
        expect(piCostField.controller?.text, '6.25');

        // Switch back to Codex and save -> maxCostUsd must be omitted (null).
        await tester.tap(find.byKey(const Key('shell.executors.agentSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Codex CLI').last);
        await tester.pumpAndSettle();

        final saveButton = find.byKey(const Key('shell.executors.saveButton'));
        await tester.ensureVisible(saveButton);
        await tester.tap(saveButton);
        await tester.pumpAndSettle();

        expect(savedProfile, isNotNull);
        expect(savedProfile!.agent, 'codex');
        expect(savedProfile!.maxCostUsd, isNull);
        expect(savedProfile!.maxTurns, 30);
      },
    );

    testWidgets(
      'shows legacy amber notice when editing codex profile with saved maxCostUsd and clears it on save',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        FleetProfileView? savedProfile;
        const legacyCodex = FleetProfileView(
          id: 'codex-legacy',
          agent: 'codex',
          providerName: 'openai',
          providerKind: 'approved_saas',
          satisfies: ['coder.high'],
          capabilities: ['tools:write'],
          maxCostUsd: 5.0,
          maxTurns: 40,
        );

        await tester.pumpWidget(
          _wrapWithTheme(
            ExecutorEditorCard(
              gov: const GovernanceState(profiles: [legacyCodex]),
              initialProfile: legacyCodex,
              onCancel: () {},
              onSave: (profile, _) => savedProfile = profile,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final costField = tester.widget<SaTextField>(
          find.byKey(const Key('shell.executors.maxCostUsdField')),
        );
        expect(costField.enabled, isFalse);

        final noticeFinder = find.byKey(
          const Key('shell.executors.legacyMaxCostNotice'),
        );
        expect(noticeFinder, findsOneWidget);
        expect(find.text('该配置包含历史费用上限（\$5.00），保存后将自动清除此未生效项。'), findsOneWidget);

        final saveButton = find.byKey(const Key('shell.executors.saveButton'));
        await tester.ensureVisible(saveButton);
        await tester.tap(saveButton);
        await tester.pumpAndSettle();

        expect(savedProfile, isNotNull);
        expect(savedProfile!.agent, 'codex');
        expect(savedProfile!.maxCostUsd, isNull);
        expect(savedProfile!.maxTurns, 40);
      },
    );
  });

  group('ExecutorCard widget', () {
    testWidgets(
      'displays budget cap chips and env count without leaking values',
      (tester) async {
        const secretValue = 'sk-super-secret-value-do-not-render';
        final profile = FleetProfileView(
          id: 'claude-card',
          agent: 'claude_code',
          providerName: 'anthropic',
          providerKind: 'approved_saas',
          model: 'claude-sonnet-4-6',
          satisfies: const ['coder.high'],
          capabilities: const ['tools:write'],
          maxConcurrent: 3,
          maxCostUsd: 5.0,
          maxTurns: 40,
          env: const {
            'ANTHROPIC_API_KEY': secretValue,
            'HTTPS_PROXY': 'http://proxy.local',
          },
        );

        await tester.pumpWidget(
          _wrapWithTheme(
            ExecutorCard(
              profile: profile,
              isAdmin: true,
              onEdit: () {},
              onDelete: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('最大并发：3'), findsOneWidget);
        expect(find.text('费用上限：\$5.00'), findsOneWidget);
        expect(find.text('最大轮次：40'), findsOneWidget);
        expect(find.text('环境变量：2 项'), findsOneWidget);
        expect(find.textContaining(secretValue), findsNothing);
        expect(find.textContaining('proxy.local'), findsNothing);
      },
    );

    testWidgets('preserves sub-cent precision for small maxCostUsd caps', (
      tester,
    ) async {
      final profile = FleetProfileView(
        id: 'claude-micro',
        agent: 'claude_code',
        providerName: 'anthropic',
        providerKind: 'approved_saas',
        satisfies: const ['coder.high'],
        maxCostUsd: 0.001,
      );

      await tester.pumpWidget(
        _wrapWithTheme(
          ExecutorCard(
            profile: profile,
            isAdmin: false,
            onEdit: () {},
            onDelete: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('费用上限：\$0.001'), findsOneWidget);
    });

    testWidgets(
      'renders amber unenforced warning chip for legacy codex maxCostUsd and neutral chip for pi',
      (tester) async {
        const legacyCodex = FleetProfileView(
          id: 'codex-main',
          agent: 'codex',
          providerName: 'openai',
          providerKind: 'approved_saas',
          model: 'gpt-5.2-codex',
          sandboxPolicy: 'workspace-write',
          satisfies: ['coder.high'],
          maxCostUsd: 5.0,
          maxTurns: 40,
        );
        const piProfile = FleetProfileView(
          id: 'pi-main',
          agent: 'pi',
          providerName: 'corp-llm',
          providerKind: 'private',
          satisfies: ['coder.high'],
          maxCostUsd: 3.5,
        );

        await tester.pumpWidget(
          _wrapWithTheme(
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ExecutorCard(
                  profile: legacyCodex,
                  isAdmin: true,
                  onEdit: () {},
                  onDelete: () {},
                ),
                const SizedBox(height: 12),
                ExecutorCard(
                  profile: piProfile,
                  isAdmin: true,
                  onEdit: () {},
                  onDelete: () {},
                ),
              ],
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Codex legacy cap renders as amber warning chip with explicit unenforced copy.
        final warningChipFinder = find.byKey(
          const Key('shell.executors.legacyBudgetChip.codex-main'),
        );
        expect(warningChipFinder, findsOneWidget);
        expect(find.text('费用上限：\$5.00（Codex 未生效）'), findsOneWidget);
        expect(
          find.byKey(
            const Key('shell.executors.legacyBudgetWarning.codex-main'),
          ),
          findsOneWidget,
        );
        final warningContainer = tester.widget<Container>(warningChipFinder);
        final decoration = warningContainer.decoration! as BoxDecoration;
        expect(decoration.color, AppVisualTokens.light.statusWarningSurface);
        expect(
          (decoration.border! as Border).top.color,
          AppVisualTokens.light.statusWarningBorder,
        );

        // Pi cap renders as neutral active chip with no warning badge.
        expect(find.text('费用上限：\$3.50'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.executors.legacyBudgetChip.pi-main')),
          findsNothing,
        );
      },
    );
  });
}
