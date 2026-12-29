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
import 'package:superagent_gui/features/governance/ui/projects/github_repo_picker_panel.dart';
import 'package:superagent_gui/features/governance/ui/projects/project_editor_card.dart';

import 'support/fake_transport.dart';

void main() {
  group('GithubRepoView & GithubRepoListView DTOs', () {
    test('parses workspace/github-repos response and derives slug', () {
      final list = GithubRepoListView.fromJson({
        'ghAvailable': true,
        'ghAuthenticated': true,
        'repos': [
          {
            'nameWithOwner': '50ways2sayhard/superagent',
            'name': 'superagent',
            'cloneUrl': 'https://github.com/50ways2sayhard/superagent.git',
            'url': 'https://github.com/50ways2sayhard/superagent',
            'defaultBranch': 'master',
            'visibility': 'private',
            'updatedAt': '2026-12-28T10:00:00Z',
          },
          {
            'nameWithOwner': '50ways2sayhard/my repo@1',
            'url': 'https://github.com/50ways2sayhard/my-repo',
            'visibility': 'public',
          },
        ],
      });

      expect(list.ghReady, isTrue);
      expect(list.repos, hasLength(2));
      expect(list.repos.first.isPrivate, isTrue);
      expect(list.repos.first.slug, 'superagent');
      expect(
        list.repos.first.cloneUrl,
        'https://github.com/50ways2sayhard/superagent.git',
      );
      expect(list.repos[1].slug, 'my-repo-1');
      expect(
        list.repos[1].cloneUrl,
        'https://github.com/50ways2sayhard/my-repo.git',
      );
    });

    test('formatGithubRepoUpdatedAt formats recent and older ISO dates', () {
      final now = DateTime.utc(2026, 12, 29, 12, 0, 0);
      expect(
        formatGithubRepoUpdatedAt('2026-12-29T10:00:00Z', now: now),
        '更新于 2h 前',
      );
      expect(
        formatGithubRepoUpdatedAt('2026-12-26T12:00:00Z', now: now),
        '更新于 3d 前',
      );
      expect(formatGithubRepoUpdatedAt(null, now: now), isNull);
    });
  });

  group('ProjectEditorCard GitHub repository picker', () {
    Future<
      ({
        FakeTransport fake,
        ConnectionBloc connBloc,
        GovernanceBloc govBloc,
        List<ProjectView> saved,
      })
    >
    pumpEditor(
      WidgetTester tester, {
      Size size = const Size(900, 900),
      GithubRepoListView? initialGithubRepos,
    }) async {
      final fake = FakeTransport();
      if (initialGithubRepos != null) {
        fake.githubReposResult = initialGithubRepos;
      }
      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final govBloc = GovernanceBloc(connection: connBloc);
      final saved = <ProjectView>[];

      tester.view.physicalSize = size;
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
          home: FTheme(
            data: systemCjkLightDesktopTheme,
            child: ActionToastHost(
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
      );

      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:4180',
          token: 'admin-token',
        ),
      );
      await tester.pumpAndSettle();

      return (fake: fake, connBloc: connBloc, govBloc: govBloc, saved: saved);
    }

    final sampleRepos = GithubRepoListView(
      ghAvailable: true,
      ghAuthenticated: true,
      repos: [
        const GithubRepoView(
          nameWithOwner: '50ways2sayhard/superagent',
          name: 'superagent',
          cloneUrl: 'https://github.com/50ways2sayhard/superagent.git',
          url: 'https://github.com/50ways2sayhard/superagent',
          defaultBranch: 'master',
          visibility: 'private',
          updatedAt: '2026-12-28T10:00:00Z',
        ),
        const GithubRepoView(
          nameWithOwner: '50ways2sayhard/agent-skills',
          name: 'agent-skills',
          cloneUrl: 'https://github.com/50ways2sayhard/agent-skills.git',
          url: 'https://github.com/50ways2sayhard/agent-skills',
          defaultBranch: 'main',
          visibility: 'public',
          updatedAt: '2026-12-25T10:00:00Z',
        ),
      ],
    );

    testWidgets(
      'selects a GitHub repo, prefills Git URL, branch, and project name, and saves as kind git',
      (tester) async {
        final ctx = await pumpEditor(tester, initialGithubRepos: sampleRepos);

        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.projects.github.statusBar')),
          findsOneWidget,
        );
        expect(find.text('50ways2sayhard/superagent'), findsOneWidget);
        expect(find.text('50ways2sayhard/agent-skills'), findsOneWidget);

        // Search filters the list.
        await tester.enterText(
          find.byKey(const Key('shell.projects.github.searchField')),
          'skills',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('50ways2sayhard/superagent'), findsNothing);
        expect(find.text('50ways2sayhard/agent-skills'), findsOneWidget);

        // Tap the filtered repository row.
        await tester.tap(
          find.byKey(
            const Key('shell.projects.github.repo.50ways2sayhard/agent-skills'),
          ),
        );
        await tester.pumpAndSettle();

        // Save immediately without typing Git URL, branch, or project name.
        await tester.tap(find.byKey(const Key('shell.projects.saveButton')));
        await tester.pumpAndSettle();

        expect(ctx.saved, hasLength(1));
        expect(ctx.saved.single.kind, 'git');
        expect(ctx.saved.single.name, 'agent-skills');
        expect(
          ctx.saved.single.gitUrl,
          'https://github.com/50ways2sayhard/agent-skills.git',
        );
        expect(ctx.saved.single.branch, 'main');
      },
    );

    testWidgets(
      'preserves manually edited project name when picking a GitHub repo',
      (tester) async {
        final ctx = await pumpEditor(tester, initialGithubRepos: sampleRepos);

        await tester.enterText(
          find.byKey(const Key('shell.projects.nameField')),
          'my-custom-slug',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(
            const Key('shell.projects.github.repo.50ways2sayhard/superagent'),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.projects.saveButton')));
        await tester.pumpAndSettle();

        expect(ctx.saved, hasLength(1));
        expect(ctx.saved.single.name, 'my-custom-slug');
        expect(ctx.saved.single.kind, 'git');
        expect(
          ctx.saved.single.gitUrl,
          'https://github.com/50ways2sayhard/superagent.git',
        );
        expect(ctx.saved.single.branch, 'master');
      },
    );

    testWidgets(
      'renders unauthenticated gh notice with Retry and one-click switch to manual Git URL',
      (tester) async {
        final ctx = await pumpEditor(
          tester,
          initialGithubRepos: const GithubRepoListView(
            ghAvailable: true,
            ghAuthenticated: false,
            ghNotice:
                'GitHub CLI (gh) is not authenticated. Run `gh auth login`.',
            repos: [],
          ),
        );

        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.projects.github.noticeBanner')),
          findsOneWidget,
        );
        expect(find.text('gh auth login'), findsOneWidget);

        // Retry triggers a fresh fetch.
        await tester.tap(
          find.byKey(const Key('shell.projects.github.retryButton')),
        );
        await tester.pumpAndSettle();
        expect(
          ctx.fake.calls.where((c) => c.startsWith('listGithubRepos:')).length,
          greaterThanOrEqualTo(2),
        );

        // One-click fallback switches to manual Git URL mode.
        await tester.tap(
          find.byKey(const Key('shell.projects.github.fallbackManualButton')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.projects.github.noticeBanner')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.projects.gitUrlField')),
          findsOneWidget,
        );

        // Admin can enter a manual Git URL and save successfully.
        await tester.enterText(
          find.byKey(const Key('shell.projects.gitUrlField')),
          'https://github.com/org/manual-repo.git',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.projects.saveButton')));
        await tester.pumpAndSettle();

        expect(ctx.saved, hasLength(1));
        expect(ctx.saved.single.kind, 'git');
        expect(ctx.saved.single.name, 'manual-repo');
        expect(
          ctx.saved.single.gitUrl,
          'https://github.com/org/manual-repo.git',
        );
      },
    );

    testWidgets('renders cleanly on narrow 390x600 viewport without overflow', (
      tester,
    ) async {
      await pumpEditor(
        tester,
        size: const Size(390, 600),
        initialGithubRepos: sampleRepos,
      );

      await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('50ways2sayhard/superagent'), findsOneWidget);
    });
  });
}
