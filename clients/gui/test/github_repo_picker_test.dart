import 'dart:async';
import 'dart:convert';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/protocol/superagent_client.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/projects/github_repo_picker_panel.dart';
import 'package:superagent_gui/features/governance/ui/projects/project_editor_card.dart';
import 'package:superagent_gui/features/governance/ui/shared/governance_unsaved_guard.dart';

import 'support/fake_transport.dart';

void main() {
  group('GithubRepoView, GithubRepoListView & SuperAgentClient', () {
    test(
      'parses workspace/github-repos response with sshUrl, truncated, and slug',
      () {
        final list = GithubRepoListView.fromJson({
          'ghAvailable': true,
          'ghAuthenticated': true,
          'truncated': true,
          'repos': [
            {
              'nameWithOwner': '50ways2sayhard/superagent',
              'name': 'superagent',
              'cloneUrl': 'https://github.com/50ways2sayhard/superagent.git',
              'sshUrl': 'git@github.com:50ways2sayhard/superagent.git',
              'url': 'https://github.com/50ways2sayhard/superagent',
              'defaultBranch': 'master',
              'visibility': 'private',
              'updatedAt': '2026-12-28T10:00:00Z',
              'description': 'Multi-agent control plane',
            },
            {
              'nameWithOwner': '50ways2sayhard/my repo@1',
              'url': 'https://github.com/50ways2sayhard/my-repo',
              'visibility': 'public',
            },
          ],
        });

        expect(list.ghReady, isTrue);
        expect(list.truncated, isTrue);
        expect(list.repos, hasLength(2));
        expect(list.repos.first.isPrivate, isTrue);
        expect(list.repos.first.slug, 'superagent');
        expect(
          list.repos.first.cloneUrl,
          'https://github.com/50ways2sayhard/superagent.git',
        );
        expect(
          list.repos.first.sshUrl,
          'git@github.com:50ways2sayhard/superagent.git',
        );
        expect(list.repos.first.description, 'Multi-agent control plane');
        expect(list.repos[1].slug, 'my-repo-1');
        expect(
          list.repos[1].cloneUrl,
          'https://github.com/50ways2sayhard/my-repo.git',
        );
      },
    );

    test(
      'SuperAgentClient.listGithubRepos serializes request and parses response',
      () async {
        late http.Request captured;
        final mockHttp = MockClient((req) async {
          captured = req;
          return http.Response(
            jsonEncode({
              'ghAvailable': true,
              'ghAuthenticated': true,
              'truncated': false,
              'repos': [
                {
                  'nameWithOwner': 'acme/platform',
                  'name': 'platform',
                  'cloneUrl': 'https://github.com/acme/platform.git',
                  'sshUrl': 'git@github.com:acme/platform.git',
                  'url': 'https://github.com/acme/platform',
                  'defaultBranch': 'main',
                  'visibility': 'private',
                  'updatedAt': '2026-12-28T10:00:00Z',
                },
              ],
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        });

        final client = SuperAgentClient(
          baseUrl: 'http://127.0.0.1:4180',
          token: 'admin-token',
          httpClient: mockHttp,
        );
        addTearDown(client.close);

        final result = await client.listGithubRepos(query: 'plat', limit: 50);
        expect(captured.url.path, '/api/v1/workspace/github-repos');
        final body = jsonDecode(captured.body) as Map<String, dynamic>;
        expect(body['query'], 'plat');
        expect(body['limit'], 50);
        expect(result.ghReady, isTrue);
        expect(result.truncated, isFalse);
        expect(result.repos.single.nameWithOwner, 'acme/platform');
        expect(result.repos.single.sshUrl, 'git@github.com:acme/platform.git');
      },
    );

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
        GovernanceEditorDirtyRegistry dirtyRegistry,
        List<ProjectView> saved,
      })
    >
    pumpEditor(
      WidgetTester tester, {
      Size size = const Size(900, 900),
      GithubRepoListView? initialGithubRepos,
      Future<GithubRepoListView> Function({String? query, int limit})?
      onListGithubRepos,
      ProjectView? initialProject,
    }) async {
      final fake = FakeTransport();
      if (initialGithubRepos != null) {
        fake.githubReposResult = initialGithubRepos;
      }
      if (onListGithubRepos != null) {
        fake.onListGithubRepos = onListGithubRepos;
      }
      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final govBloc = GovernanceBloc(connection: connBloc);
      final dirtyRegistry = GovernanceEditorDirtyRegistry();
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

      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:4180',
          token: 'admin-token',
        ),
      );
      await tester.pumpAndSettle();

      return (
        fake: fake,
        connBloc: connBloc,
        govBloc: govBloc,
        dirtyRegistry: dirtyRegistry,
        saved: saved,
      );
    }

    final sampleRepos = GithubRepoListView(
      ghAvailable: true,
      ghAuthenticated: true,
      truncated: false,
      repos: [
        const GithubRepoView(
          nameWithOwner: '50ways2sayhard/superagent',
          name: 'superagent',
          cloneUrl: 'https://github.com/50ways2sayhard/superagent.git',
          url: 'https://github.com/50ways2sayhard/superagent',
          defaultBranch: 'master',
          visibility: 'private',
          updatedAt: '2026-12-28T10:00:00Z',
          description: 'Multi-agent workspace control plane',
        ),
        const GithubRepoView(
          nameWithOwner: 'acme-org/agent-skills',
          name: 'agent-skills',
          cloneUrl: 'https://github.com/acme-org/agent-skills.git',
          url: 'https://github.com/acme-org/agent-skills',
          defaultBranch: 'main',
          visibility: 'public',
          updatedAt: '2026-12-25T10:00:00Z',
          description: 'Reusable organization skills',
        ),
      ],
    );

    testWidgets(
      'selects a GitHub repo, filters locally when !truncated, renders description, updates dirty guard, and clears selection on manual gitUrl edit',
      (tester) async {
        final ctx = await pumpEditor(tester, initialGithubRepos: sampleRepos);

        // Untouched create-mode tab switch to GitHub stays clean (not dirty).
        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();
        expect(ctx.dirtyRegistry.isDirty, isFalse);

        expect(
          find.byKey(const Key('shell.projects.github.statusBar')),
          findsOneWidget,
        );
        expect(find.text('50ways2sayhard/superagent'), findsOneWidget);
        expect(find.text('acme-org/agent-skills'), findsOneWidget);
        expect(find.text('Reusable organization skills'), findsOneWidget);

        final callsAfterInitialLoad = ctx.fake.calls
            .where((c) => c.startsWith('listGithubRepos:'))
            .length;
        expect(callsAfterInitialLoad, 1);

        // Search filters locally without spawning another backend call when !truncated.
        await tester.enterText(
          find.byKey(const Key('shell.projects.github.searchField')),
          'skills',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('50ways2sayhard/superagent'), findsNothing);
        expect(find.text('acme-org/agent-skills'), findsOneWidget);
        expect(
          ctx.fake.calls.where((c) => c.startsWith('listGithubRepos:')).length,
          callsAfterInitialLoad,
        );

        // Tap the filtered repository row -> marks GovernanceEditorGuardScope dirty.
        final repoRowFinder = find.byKey(
          const Key('shell.projects.github.repo.acme-org/agent-skills'),
        );
        final repoCheckFinder = find.descendant(
          of: repoRowFinder,
          matching: find.byIcon(LucideIcons.check),
        );
        await tester.tap(repoRowFinder);
        await tester.pumpAndSettle();
        expect(ctx.dirtyRegistry.isDirty, isTrue);
        expect(repoCheckFinder, findsOneWidget);

        // Manually editing gitUrlField clears the stale repo checkmark.
        await tester.enterText(
          find.byKey(const Key('shell.projects.gitUrlField')),
          'https://github.com/acme-org/custom.git',
        );
        await tester.pumpAndSettle();
        expect(repoCheckFinder, findsNothing);

        // Re-select the repo and save.
        await tester.tap(repoRowFinder);
        await tester.pumpAndSettle();
        expect(repoCheckFinder, findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.projects.saveButton')));
        await tester.pumpAndSettle();

        expect(ctx.saved, hasLength(1));
        expect(ctx.saved.single.kind, 'git');
        expect(ctx.saved.single.name, 'agent-skills');
        expect(
          ctx.saved.single.gitUrl,
          'https://github.com/acme-org/agent-skills.git',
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
      'drops stale out-of-order refresh response via _githubLoadEpoch',
      (tester) async {
        final firstRefresh = Completer<GithubRepoListView>();
        final secondRefresh = Completer<GithubRepoListView>();
        var callCount = 0;

        await pumpEditor(
          tester,
          onListGithubRepos: ({String? query, int limit = 30}) {
            expect(query, isNull);
            callCount++;
            if (callCount == 1) {
              return Future.value(sampleRepos);
            }
            if (callCount == 2) return firstRefresh.future;
            return secondRefresh.future;
          },
        );

        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();

        // Trigger two overlapping refreshes before the button disables on rebuild.
        await tester.tap(
          find.byKey(const Key('shell.projects.github.refreshButton')),
        );
        await tester.tap(
          find.byKey(const Key('shell.projects.github.refreshButton')),
        );
        await tester.pump();
        expect(callCount, 3);

        // Complete second refresh FIRST.
        secondRefresh.complete(
          const GithubRepoListView(
            ghAvailable: true,
            ghAuthenticated: true,
            repos: [
              GithubRepoView(
                nameWithOwner: 'acme/beta-repo',
                name: 'beta-repo',
                cloneUrl: 'https://github.com/acme/beta-repo.git',
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('acme/beta-repo'), findsOneWidget);

        // Now complete stale first refresh — must be ignored!
        firstRefresh.complete(
          const GithubRepoListView(
            ghAvailable: true,
            ghAuthenticated: true,
            repos: [
              GithubRepoView(
                nameWithOwner: 'acme/alpha-stale',
                name: 'alpha-stale',
                cloneUrl: 'https://github.com/acme/alpha-stale.git',
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('acme/beta-repo'), findsOneWidget);
        expect(find.text('acme/alpha-stale'), findsNothing);
      },
    );

    testWidgets(
      'typing in searchField during initial load does not drop non-matching repos after clearing',
      (tester) async {
        final initialLoad = Completer<GithubRepoListView>();
        final recordedQueries = <String?>[];

        await pumpEditor(
          tester,
          onListGithubRepos: ({String? query, int limit = 30}) {
            recordedQueries.add(query);
            return initialLoad.future;
          },
        );

        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pump();

        // Type while initial load is still in flight.
        await tester.enterText(
          find.byKey(const Key('shell.projects.github.searchField')),
          'skills',
        );
        await tester.pump(const Duration(milliseconds: 300));

        // Must NOT spawn a second server-filtered fetch.
        expect(recordedQueries, [null]);

        // Initial load resolves with the full unfiltered list.
        initialLoad.complete(sampleRepos);
        await tester.pumpAndSettle();

        expect(find.text('acme-org/agent-skills'), findsOneWidget);
        expect(find.text('50ways2sayhard/superagent'), findsNothing);

        // Clearing search restores all loaded repos without re-fetching.
        await tester.enterText(
          find.byKey(const Key('shell.projects.github.searchField')),
          '',
        );
        await tester.pumpAndSettle();

        expect(find.text('acme-org/agent-skills'), findsOneWidget);
        expect(find.text('50ways2sayhard/superagent'), findsOneWidget);
        expect(recordedQueries, [null]);
      },
    );

    testWidgets(
      'truncated repo list filters locally without spamming gh api or showing 0 in status bar',
      (tester) async {
        final ctx = await pumpEditor(
          tester,
          initialGithubRepos: GithubRepoListView(
            ghAvailable: true,
            ghAuthenticated: true,
            truncated: true,
            repos: sampleRepos.repos,
          ),
        );

        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();

        expect(find.text('已通过 GitHub CLI (gh) 连接（显示最近 2 个仓库）'), findsOneWidget);
        expect(
          ctx.fake.calls.where((c) => c.startsWith('listGithubRepos:')).length,
          1,
        );

        // Typing a non-matching query filters locally without another API call
        // and preserves the full loaded window count in the status bar.
        await tester.enterText(
          find.byKey(const Key('shell.projects.github.searchField')),
          'no-such-repo',
        );
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pumpAndSettle();

        expect(find.text('未找到匹配的 GitHub 仓库'), findsOneWidget);
        expect(find.text('已通过 GitHub CLI (gh) 连接（显示最近 2 个仓库）'), findsOneWidget);
        expect(find.text('已通过 GitHub CLI (gh) 连接（显示最近 0 个仓库）'), findsNothing);
        expect(
          ctx.fake.calls.where((c) => c.startsWith('listGithubRepos:')).length,
          1,
        );
      },
    );

    testWidgets(
      'renders post-load refresh error as warning banner without false-green connected bar',
      (tester) async {
        var failNext = false;
        await pumpEditor(
          tester,
          onListGithubRepos: ({String? query, int limit = 30}) async {
            if (failNext) {
              throw Exception('network timeout');
            }
            return sampleRepos;
          },
        );

        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();
        expect(find.text('已通过 GitHub CLI (gh) 连接'), findsOneWidget);

        // Trigger a failing Refresh after initial success.
        failNext = true;
        await tester.tap(
          find.byKey(const Key('shell.projects.github.refreshButton')),
        );
        await tester.pumpAndSettle();

        expect(find.text('已通过 GitHub CLI (gh) 连接'), findsNothing);
        expect(find.text('GitHub 仓库列表刷新失败'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.projects.github.noticeBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.projects.github.retryButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.projects.github.fallbackManualButton')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'renders initial load error and non-auth ghNotice as warning banner (never false-green)',
      (tester) async {
        // 1. Initial load throws
        await pumpEditor(
          tester,
          onListGithubRepos: ({String? query, int limit = 30}) async {
            throw Exception('connection refused');
          },
        );
        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();

        expect(find.text('已通过 GitHub CLI (gh) 连接'), findsNothing);
        expect(
          find.byKey(const Key('shell.projects.github.noticeBanner')),
          findsOneWidget,
        );

        // 2. Non-auth ghNotice with empty repos
        await pumpEditor(
          tester,
          initialGithubRepos: const GithubRepoListView(
            ghAvailable: true,
            ghAuthenticated: true,
            ghNotice: 'API rate limit exceeded',
            repos: [],
          ),
        );
        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();

        expect(find.text('已通过 GitHub CLI (gh) 连接'), findsNothing);
        expect(
          find.byKey(const Key('shell.projects.github.noticeBanner')),
          findsOneWidget,
        );
        expect(find.text('API rate limit exceeded'), findsOneWidget);
      },
    );

    testWidgets(
      'renders ghAvailable: false banner with install/auth guidance',
      (tester) async {
        await pumpEditor(
          tester,
          initialGithubRepos: const GithubRepoListView(
            ghAvailable: false,
            ghAuthenticated: false,
            ghNotice: 'GitHub CLI (gh) is not installed.',
            repos: [],
          ),
        );

        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.projects.github.noticeBanner')),
          findsOneWidget,
        );
        expect(find.text('未检测到 GitHub CLI (gh)'), findsOneWidget);
        expect(find.text('gh auth login'), findsOneWidget);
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

    testWidgets(
      'editing an existing kind git project preserves fields and allows switching to GitHub picker',
      (tester) async {
        final ctx = await pumpEditor(
          tester,
          initialGithubRepos: sampleRepos,
          initialProject: const ProjectView(
            id: 'proj-1',
            name: 'existing-git',
            kind: 'git',
            gitUrl: 'https://github.com/org/existing.git',
            branch: 'develop',
          ),
        );

        expect(find.text('编辑项目：existing-git'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.projects.gitUrlField')),
          findsOneWidget,
        );
        expect(ctx.dirtyRegistry.isDirty, isFalse);

        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.projects.github.panel')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'handles long defaultBranch without RenderFlex overflow on wide and narrow viewports',
      (tester) async {
        const longBranchRepos = GithubRepoListView(
          ghAvailable: true,
          ghAuthenticated: true,
          repos: [
            GithubRepoView(
              nameWithOwner:
                  'enterprise-platform-org/superagent-monorepo-service',
              name: 'superagent-monorepo-service',
              cloneUrl: 'https://github.com/enterprise-platform-org/superagent-monorepo-service.git',
              defaultBranch: 'release/2026-q4-enterprise-platform-staging',
              visibility: 'private',
              updatedAt: '2026-12-28T10:00:00Z',
              description: 'Very long repository description that should truncate cleanly with ellipsis',
            ),
          ],
        );

        // Wide viewport
        await pumpEditor(
          tester,
          size: const Size(640, 800),
          initialGithubRepos: longBranchRepos,
        );
        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Narrow 390x600 viewport
        await pumpEditor(
          tester,
          size: const Size(390, 600),
          initialGithubRepos: longBranchRepos,
        );
        await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.text('enterprise-platform-org/superagent-monorepo-service'),
          findsOneWidget,
        );
      },
    );

    testWidgets('disposes cleanly while a GitHub repo fetch is in flight', (
      tester,
    ) async {
      final pendingLoad = Completer<GithubRepoListView>();
      await pumpEditor(
        tester,
        onListGithubRepos: ({String? query, int limit = 30}) =>
            pendingLoad.future,
      );

      await tester.tap(find.byKey(const Key('shell.projects.kind.github')));
      await tester.pump();

      // Unmount while the request is still pending, then complete it.
      await tester.pumpWidget(const SizedBox.shrink());
      pendingLoad.complete(sampleRepos);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });
}
