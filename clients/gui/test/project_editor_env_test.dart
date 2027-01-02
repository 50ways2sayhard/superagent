import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/projects/project_editor_card.dart';
import 'package:superagent_gui/features/governance/ui/shared/governance_unsaved_guard.dart';
import 'package:superagent_ui/superagent_ui.dart';

import 'support/fake_transport.dart';

void main() {
  group('ProjectView env serialization', () {
    test('fromJson and toJson round-trip env map', () {
      final project = ProjectView.fromJson({
        'id': 'prj_1234567890ab',
        'name': 'billing-api',
        'kind': 'local',
        'path': '~/repos/billing-api',
        'env': {
          'STRIPE_SECRET_KEY': kProfileEnvMask,
          'STAGING_API_URL': 'https://staging.billing.internal',
        },
      });
      expect(project.env, {
        'STRIPE_SECRET_KEY': kProfileEnvMask,
        'STAGING_API_URL': 'https://staging.billing.internal',
      });
      expect(project.toJson()['env'], {
        'STRIPE_SECRET_KEY': kProfileEnvMask,
        'STAGING_API_URL': 'https://staging.billing.internal',
      });
    });

    test('toJson omits env when empty', () {
      const project = ProjectView(
        name: 'plain',
        kind: 'local',
        path: '/tmp/plain',
      );
      expect(project.toJson().containsKey('env'), isFalse);
    });
  });

  group('ProjectEditorCard Environment Variables', () {
    Future<
      ({GovernanceEditorDirtyRegistry dirtyRegistry, List<ProjectView> saved})
    >
    pumpEditor(WidgetTester tester, {ProjectView? initialProject}) async {
      final fake = FakeTransport();
      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final govBloc = GovernanceBloc(connection: connBloc);
      final dirtyRegistry = GovernanceEditorDirtyRegistry();
      final saved = <ProjectView>[];

      tester.view.physicalSize = const Size(900, 1100);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        govBloc.close();
        connBloc.close();
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(extensions: const [AppVisualTokens.light]),
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: ActionToastHost(
              child: GovernanceEditorGuardScope(
                registry: dirtyRegistry,
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: SingleChildScrollView(
                      padding: const EdgeInsets.all(16),
                      child: BlocBuilder<ConnectionBloc, HubConnectionState>(
                        builder: (_, conn) =>
                            BlocBuilder<GovernanceBloc, GovernanceState>(
                              builder: (_, gov) => ProjectEditorCard(
                                conn: conn,
                                gov: gov,
                                initialProject: initialProject,
                                onCancel: () {},
                                onSave: (project, _) => saved.add(project),
                              ),
                            ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (dirtyRegistry: dirtyRegistry, saved: saved);
    }

    testWidgets(
      'displays masked saved secrets with Replace action and preserves them on unrelated field save',
      (tester) async {
        final ctx = await pumpEditor(
          tester,
          initialProject: const ProjectView(
            id: 'prj_billing',
            name: 'billing-api',
            kind: 'local',
            path: '~/repos/billing-api',
            env: {
              'STRIPE_SECRET_KEY': kProfileEnvMask,
              'STAGING_API_URL': kProfileEnvMask,
            },
          ),
        );

        expect(
          find.byKey(const Key('shell.projects.envSection')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.projects.envMasked.0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.projects.envReplace.0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.projects.envMasked.1')),
          findsOneWidget,
        );
        // Saved masked rows must lock key editing to prevent accidental secret clearing.
        final savedKeyField = tester.widget<SaTextField>(
          find.byKey(const Key('shell.projects.envKey.0')),
        );
        expect(savedKeyField.enabled, isFalse);
        expect(ctx.dirtyRegistry.isDirty, isFalse);

        // Edit unrelated description field and save.
        await tester.enterText(
          find.byKey(const Key('shell.projects.descriptionField')),
          'Updated billing service',
        );
        await tester.pump();
        expect(ctx.dirtyRegistry.isDirty, isTrue);

        await tester.ensureVisible(
          find.byKey(const Key('shell.projects.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.projects.saveButton')));
        await tester.pump();

        expect(ctx.saved, hasLength(1));
        expect(ctx.saved.single.description, 'Updated billing service');
        expect(ctx.saved.single.env, {
          'STRIPE_SECRET_KEY': kProfileEnvMask,
          'STAGING_API_URL': kProfileEnvMask,
        });
      },
    );

    testWidgets('supports add, replace, delete, and tracks dirty state', (
      tester,
    ) async {
      final ctx = await pumpEditor(
        tester,
        initialProject: const ProjectView(
          id: 'prj_billing',
          name: 'billing-api',
          kind: 'local',
          path: '~/repos/billing-api',
          env: {
            'STRIPE_SECRET_KEY': kProfileEnvMask,
            'REMOVE_ME': kProfileEnvMask,
          },
        ),
      );
      expect(ctx.dirtyRegistry.isDirty, isFalse);

      // Replace first masked secret -> value field defaults to obscured.
      await tester.tap(find.byKey(const Key('shell.projects.envReplace.0')));
      await tester.pump();
      expect(find.byKey(const Key('shell.projects.envMasked.0')), findsNothing);
      expect(
        find.byKey(const Key('shell.projects.envValue.0')),
        findsOneWidget,
      );
      expect(
        tester
            .widget<SaTextField>(
              find.byKey(const Key('shell.projects.envValue.0')),
            )
            .obscureText,
        isTrue,
      );
      expect(ctx.dirtyRegistry.isDirty, isTrue);

      await tester.enterText(
        find.byKey(const Key('shell.projects.envValue.0')),
        'sk_live_rotated',
      );
      await tester.pump();

      // Remove second row.
      await tester.tap(find.byKey(const Key('shell.projects.envRemove.1')));
      await tester.pumpAndSettle();

      // Add a new variable row -> value field defaults to obscured.
      await tester.tap(find.byKey(const Key('shell.projects.addEnvButton')));
      await tester.pump();
      expect(
        tester
            .widget<SaTextField>(
              find.byKey(const Key('shell.projects.envValue.1')),
            )
            .obscureText,
        isTrue,
      );
      await tester.enterText(
        find.byKey(const Key('shell.projects.envKey.1')),
        'FEATURE_ASYNC_LEDGER',
      );
      await tester.enterText(
        find.byKey(const Key('shell.projects.envValue.1')),
        'true',
      );
      await tester.pump();

      await tester.ensureVisible(
        find.byKey(const Key('shell.projects.saveButton')),
      );
      await tester.tap(find.byKey(const Key('shell.projects.saveButton')));
      await tester.pump();

      expect(ctx.saved, hasLength(1));
      expect(ctx.saved.single.env, {
        'STRIPE_SECRET_KEY': 'sk_live_rotated',
        'FEATURE_ASYNC_LEDGER': 'true',
      });
    });

    testWidgets(
      'displays inline validation errors for SA_* keys and masked placeholder on new keys',
      (tester) async {
        final ctx = await pumpEditor(
          tester,
          initialProject: const ProjectView(
            id: 'prj_billing',
            name: 'billing-api',
            kind: 'local',
            path: '~/repos/billing-api',
          ),
        );

        await tester.tap(find.byKey(const Key('shell.projects.addEnvButton')));
        await tester.pump();
        await tester.enterText(
          find.byKey(const Key('shell.projects.envKey.0')),
          'SA_SECRET',
        );
        await tester.enterText(
          find.byKey(const Key('shell.projects.envValue.0')),
          'bad',
        );
        await tester.pump();

        await tester.ensureVisible(
          find.byKey(const Key('shell.projects.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.projects.saveButton')));
        await tester.pump();

        expect(ctx.saved, isEmpty);
        expect(
          find.byKey(const Key('shell.projects.formError')),
          findsOneWidget,
        );
        expect(find.textContaining('SA_'), findsWidgets);

        // Fix key name but enter masked placeholder as value for new key.
        await tester.enterText(
          find.byKey(const Key('shell.projects.envKey.0')),
          'NEW_SECRET',
        );
        await tester.enterText(
          find.byKey(const Key('shell.projects.envValue.0')),
          kProfileEnvMask,
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('shell.projects.saveButton')));
        await tester.pump();

        expect(ctx.saved, isEmpty);
        expect(
          find.byKey(const Key('shell.projects.formError')),
          findsOneWidget,
        );
        expect(find.textContaining('脱敏占位符'), findsOneWidget);
      },
    );

    test(
      'validateProjectForm rejects expanded dangerous env var blacklist',
      () {
        for (final blocked in const [
          'PATH',
          'HOME',
          'ELECTRON_RUN_AS_NODE',
          'LD_PRELOAD',
          'LD_LIBRARY_PATH',
          'LD_AUDIT',
          'DYLD_INSERT_LIBRARIES',
          'NODE_OPTIONS',
          'NODE_PATH',
          'NPM_CONFIG_SCRIPT_SHELL',
          'BASH_ENV',
          'ENV',
          'IFS',
          'CDPATH',
          'ZDOTDIR',
          'SHELLOPTS',
          'BASHOPTS',
          'GIT_SSH_COMMAND',
          'GIT_EXEC_PATH',
          'GIT_ASKPASS',
          'SSH_ASKPASS',
          'GIT_EXTERNAL_DIFF',
          'GIT_PAGER',
          'GIT_CONFIG_GLOBAL',
          'GIT_CONFIG_SYSTEM',
          'GIT_CONFIG_COUNT',
          'GIT_CONFIG_KEY_0',
          'PYTHONSTARTUP',
          'PYTHONPATH',
          'RUBYOPT',
          'PERL5OPT',
        ]) {
          final err = validateProjectForm(
            name: 'billing-api',
            kind: 'local',
            path: '/tmp/billing-api',
            gitUrl: '',
            branch: '',
            existingProjectNames: const [],
            envEntries: [(key: blocked, value: 'x')],
          );
          expect(
            err,
            contains('受限变量'),
            reason: 'Expected $blocked to be blocked',
          );
        }
      },
    );
  });
}
