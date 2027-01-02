import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/search/structured_search_query.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_search_query.dart';
import 'package:superagent_gui/features/insights/state/memory_search_query.dart';
import 'package:superagent_gui/features/plans/state/plan_search_query.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_search_query.dart';

import 'support/fake_transport.dart';

void main() {
  group('StructuredSearchQuery core', () {
    final schema = StructuredSearchSchema(
      qualifiers: const [
        StructuredQualifierSpec(
          key: 'status',
          aliases: ['phase'],
          label: '状态',
          description: '状态筛选',
        ),
        StructuredQualifierSpec(
          key: 'project',
          aliases: ['repo'],
          label: '项目',
          description: '项目筛选',
          hideWhenEmptyFacets: true,
        ),
      ],
      quickFilters: const [
        StructuredQuickFilterSpec(
          id: 'status.open',
          qualifierKey: 'status',
          value: 'open',
          label: '进行中',
        ),
      ],
    );

    test('parses qualifiers, aliases, negation, quotes, and hides empty facets', () {
      final parsed = StructuredSearchQuery.parse(
        'phase:open -repo:"my app" hello -skip',
        schema,
      );
      expect(parsed.activeQualifiers.length, 2);
      expect(parsed.hasQualifier('status', value: 'open'), isTrue);
      expect(
        parsed.hasQualifier('project', value: 'my app', negated: true),
        isTrue,
      );

      const facets = StructuredSearchFacets(
        byKey: {
          'status': [
            StructuredFacetValue(value: 'open', label: '进行中', count: 2),
          ],
        },
      );
      final emptySug = computeStructuredSuggestions('', 0, schema, facets);
      expect(
        emptySug.items
            .where((i) => i.kind == StructuredSuggestionKind.qualifier)
            .map((i) => i.insertText),
        ['status:'],
      );
      expect(
        emptySug.items
            .where((i) => i.kind == StructuredSuggestionKind.quickFilter)
            .map((i) => i.insertText),
        ['status:open'],
      );
      // Plain words that don't match canonical key prefix keep popover closed.
      expect(
        computeStructuredSuggestions('report', 6, schema, facets).mode,
        StructuredSuggestionMode.none,
      );
    });
  });

  group('Ticket search query', () {
    final tickets = [
      const TicketSummary(
        id: 'T-1',
        shortName: 'auth-fix',
        title: 'Fix auth bug',
        project: 'acme/app',
        role: 'coder',
        source: 'gui',
        phase: TicketPhase.personReview,
        follows: [FollowedLink(url: 'https://example.com/pr/1', closed: false)],
      ),
      const TicketSummary(
        id: 'T-2',
        shortName: 'docs-update',
        title: 'Update docs',
        project: 'beta/api',
        role: 'writer',
        source: 'cron',
        phase: TicketPhase.working,
      ),
      const TicketSummary(
        id: 'T-3',
        shortName: 'old-task',
        title: 'Old archived task',
        project: 'acme/app',
        role: 'coder',
        source: 'cli',
        phase: TicketPhase.archived,
        snoozedUntil: 9999999999999,
      ),
    ];

    test('matches status, project, role, negation, is:, and has:', () {
      List<String> ids(String q) {
        final parsed = parseTicketSearchQuery(q);
        return [
          for (final t in tickets)
            if (matchesTicketSearchQuery(parsed, t, nowMs: 1000)) t.id,
        ];
      }

      expect(ids('status:attention'), ['T-1']);
      expect(ids('status:进行中'), ['T-2']);
      expect(ids('project:acme/app -status:archived'), ['T-1']);
      expect(ids('role:coder role:writer'), ['T-1', 'T-2', 'T-3']);
      expect(ids('is:pr'), ['T-1']);
      expect(ids('is:snoozed'), ['T-3']);
      expect(ids('has:pr source:gui'), ['T-1']);
      expect(ids('auth -docs'), ['T-1']);
    });

    test('builds non-empty facets', () {
      final facets = buildTicketSearchFacets(tickets, nowMs: 1000);
      expect(facets.countFor('status', 'attention'), 1);
      expect(facets.countFor('project', 'acme/app'), 2);
      expect(facets.countFor('is', 'snoozed'), 1);
    });
  });

  group('Plan search query', () {
    final plans = [
      const PlanSummary(
        id: 1,
        slug: 'rollout',
        title: 'Rollout Plan',
        summary: 'Ship v2',
        status: PlanStatus.executing,
        project: 'acme/app',
        orchestratorRole: 'lead',
        roles: ['coder'],
      ),
      const PlanSummary(
        id: 2,
        slug: 'legacy-plan',
        title: 'Legacy Plan',
        summary: 'Old work',
        status: PlanStatus.archived,
        project: 'beta/api',
        orchestratorRole: 'writer',
      ),
    ];

    test(
      'hides archived by default and reveals on explicit status:/is:archived',
      () {
        List<int> ids(String q) {
          final parsed = parsePlanSearchQuery(q);
          return [
            for (final p in plans)
              if (matchesPlanSearchQuery(parsed, p)) p.id,
          ];
        }

        expect(ids(''), [1]);
        expect(ids('status:archived'), [2]);
        expect(ids('is:archived'), [2]);
        expect(ids('status:all'), [1, 2]);
        expect(ids('status:in_progress role:coder'), [1]);
        expect(ids('project:beta/api status:all'), [2]);
      },
    );
  });

  group('Memory search query', () {
    final memories = [
      const MemoryEntryView(
        id: 1,
        horizon: 'long',
        scopeKind: 'project',
        scopeId: 'acme/app',
        trust: 'confirmed',
        key: 'deploy_rule',
        abstractText: 'Use fvm 3.47.9',
        status: 'active',
      ),
      const MemoryEntryView(
        id: 2,
        horizon: 'short',
        scopeKind: 'role',
        scopeId: 'coder',
        trust: 'note',
        key: 'old_note',
        abstractText: 'Archived note',
        status: 'archived',
      ),
    ];
    final legacy = [
      const DecisionLogEntryView(
        id: 10,
        kind: 'decision',
        topic: 'Use ESM',
        quote: 'Node >= 24 ESM only',
        by: 'alice',
        scope: 'acme/app',
        at: 1000,
      ),
    ];

    test('hides archived memories by default and filters scopes/legacy', () {
      final qDefault = parseMemorySearchQuery('');
      expect(
        memories.where((m) => matchesMemoryEntry(qDefault, m)).map((m) => m.id),
        [1],
      );
      expect(
        legacy
            .where((d) => matchesLegacyDecision(qDefault, d))
            .map((d) => d.id),
        [10],
      );

      final qArchived = parseMemorySearchQuery('is:archived');
      expect(
        memories
            .where((m) => matchesMemoryEntry(qArchived, m))
            .map((m) => m.id),
        [2],
      );
      expect(legacy.where((d) => matchesLegacyDecision(qArchived, d)), isEmpty);

      final qLegacy = parseMemorySearchQuery('scope:legacy');
      expect(memories.where((m) => matchesMemoryEntry(qLegacy, m)), isEmpty);
      expect(
        legacy.where((d) => matchesLegacyDecision(qLegacy, d)).map((d) => d.id),
        [10],
      );

      final qProj = parseMemorySearchQuery('scope:project target:acme/app');
      expect(
        memories.where((m) => matchesMemoryEntry(qProj, m)).map((m) => m.id),
        [1],
      );
      expect(legacy.where((d) => matchesLegacyDecision(qProj, d)), isEmpty);
    });

    test('normalizes scope:执行器 and scope:worker to worker and labels worker facet as 执行器', () {
      const workerMemory = MemoryEntryView(
        id: 3,
        horizon: 'long',
        scopeKind: 'worker',
        scopeId: 'claude-local',
        trust: 'confirmed',
        key: 'cli_flags',
        abstractText: 'Always pass --no-color',
        status: 'active',
      );
      final allMemories = [...memories, workerMemory];

      final qChinese = parseMemorySearchQuery('scope:执行器');
      expect(
        allMemories
            .where((m) => matchesMemoryEntry(qChinese, m))
            .map((m) => m.id),
        [3],
      );

      final qEnglish = parseMemorySearchQuery('scope:worker');
      expect(
        allMemories
            .where((m) => matchesMemoryEntry(qEnglish, m))
            .map((m) => m.id),
        [3],
      );

      final facets = buildMemorySearchFacets(allMemories, legacy);
      final workerFacet = facets
          .valuesFor('scope')
          .firstWhere((f) => f.value == 'worker');
      expect(workerFacet.label, '执行器');
      expect(workerFacet.count, 1);

      final scopeSpec = kMemorySearchSchema.qualifiers.firstWhere(
        (q) => q.key == 'scope',
      );
      expect(scopeSpec.description, contains('执行器'));
      expect(scopeSpec.description, isNot(contains('Worker')));
      expect(scopeSpec.displayValueFormatter?.call('worker'), '执行器');
      expect(scopeSpec.displayValueFormatter?.call('执行器'), '执行器');
    });
  });

  group('Governance search queries', () {
    test('skills, MCPs, and plugins match structured qualifiers', () {
      const skills = [
        LocalSkillSummaryView(name: 'tdd', version: '1.0', bind: 'always'),
        LocalSkillSummaryView(
          name: 'review',
          version: '2.0',
          bind: 'match',
          whenCapability: 'code_review',
        ),
      ];
      expect(
        skills
            .where(
              (s) => matchesSkillSearchQuery(
                parseSkillSearchQuery('bind:match'),
                s,
              ),
            )
            .map((s) => s.name),
        ['review'],
      );
      expect(
        skills
            .where(
              (s) => matchesSkillSearchQuery(
                parseSkillSearchQuery('capability:code_review'),
                s,
              ),
            )
            .map((s) => s.name),
        ['review'],
      );

      const mcps = [
        IntegrationView(
          id: 'docs',
          kind: 'mcp',
          name: 'Docs HTTP',
          enabled: true,
          settings: {'transport': 'http', 'accessMode': 'read_only'},
        ),
        IntegrationView(
          id: 'git',
          kind: 'mcp',
          name: 'Git Stdio',
          enabled: false,
          settings: {'transport': 'stdio', 'accessMode': 'read_write'},
        ),
      ];
      expect(
        mcps
            .where(
              (m) => matchesMcpSearchQuery(
                parseMcpSearchQuery('transport:http status:enabled'),
                m,
                endpointText: 'https://docs',
              ),
            )
            .map((m) => m.id),
        ['docs'],
      );
      expect(
        mcps
            .where(
              (m) => matchesMcpSearchQuery(
                parseMcpSearchQuery('access:read_write'),
                m,
                endpointText: 'stdio',
              ),
            )
            .map((m) => m.id),
        ['git'],
      );

      const plugins = [
        PluginSearchItem(
          id: 'bot-a',
          displayName: 'Bot A',
          sourceHint: 'local',
          isEnabled: true,
          isLink: true,
          supportsAuth: true,
          supportsChannel: true,
          supportsNotices: false,
          hasMissingDeps: true,
        ),
        PluginSearchItem(
          id: 'bot-b',
          displayName: 'Bot B',
          sourceHint: 'npm',
          isEnabled: false,
          isLink: false,
          supportsAuth: false,
          supportsChannel: false,
          supportsNotices: true,
          hasMissingDeps: false,
        ),
      ];
      expect(
        plugins
            .where(
              (p) => matchesPluginSearchQuery(
                parsePluginSearchQuery('is:missing_deps status:enabled'),
                p,
              ),
            )
            .map((p) => p.id),
        ['bot-a'],
      );
      expect(
        plugins
            .where(
              (p) => matchesPluginSearchQuery(
                parsePluginSearchQuery('-is:link status:disabled'),
                p,
              ),
            )
            .map((p) => p.id),
        ['bot-b'],
      );
    });

    test('projects, roles, executors, cron, and hooks match qualifiers and build facets', () {
      const projects = [
        ProjectView(
          id: 'prj_1',
          name: 'acme/app',
          kind: 'local',
          path: '/work/acme',
          ownerRole: 'coder',
          description: 'Frontend app',
        ),
        ProjectView(
          id: 'prj_2',
          name: 'beta/api',
          kind: 'git',
          gitUrl: 'https://github.com/beta/api.git',
          branch: 'main',
        ),
      ];
      expect(
        projects
            .where(
              (p) => matchesProjectSearchQuery(
                parseProjectSearchQuery('kind:git branch:main'),
                p,
              ),
            )
            .map((p) => p.name),
        ['beta/api'],
      );
      expect(
        projects
            .where(
              (p) => matchesProjectSearchQuery(
                parseProjectSearchQuery('owner:coder is:owned'),
                p,
              ),
            )
            .map((p) => p.name),
        ['acme/app'],
      );
      final projectFacets = buildProjectSearchFacets(projects);
      expect(projectFacets.countFor('kind', 'local'), 1);
      expect(projectFacets.countFor('kind', 'git'), 1);
      expect(projectFacets.countFor('owner', 'coder'), 1);
      expect(projectFacets.countFor('is', 'unowned'), 1);

      const roles = [
        RoleView(
          name: 'coder',
          prompt: 'Write clean code',
          providerKind: 'approved_saas',
          providerName: 'anthropic',
          modelId: 'claude-sonnet',
          collaboration: 'delegate',
          workers: ['claude-local'],
          skills: ['tdd'],
          mcpServers: ['docs'],
        ),
        RoleView(
          name: 'reviewer',
          prompt: 'Review PRs',
          providerKind: 'approved_saas',
          providerName: 'openai',
          modelId: 'gpt-5',
          collaboration: 'solo',
        ),
      ];
      expect(
        roles
            .where(
              (r) => matchesRoleSearchQuery(
                parseRoleSearchQuery(
                  'collaboration:委派协同 executor:claude-local',
                ),
                r,
              ),
            )
            .map((r) => r.name),
        ['coder'],
      );
      expect(
        roles
            .where(
              (r) => matchesRoleSearchQuery(
                parseRoleSearchQuery('provider:openai -skill:tdd'),
                r,
              ),
            )
            .map((r) => r.name),
        ['reviewer'],
      );
      final roleFacets = buildRoleSearchFacets(roles);
      expect(roleFacets.countFor('collaboration', 'delegate'), 1);
      expect(roleFacets.countFor('executor', 'claude-local'), 1);
      expect(roleFacets.countFor('provider', 'openai'), 1);

      const profiles = [
        FleetProfileView(
          id: 'claude-local',
          agent: 'claude_code',
          providerKind: 'approved_saas',
          providerName: 'anthropic',
          capabilities: ['tools:write', 'network:git'],
          satisfies: ['coder.high'],
        ),
        FleetProfileView(
          id: 'codex-local',
          agent: 'codex',
          providerKind: 'approved_saas',
          providerName: 'openai',
          capabilities: ['tools:write'],
          satisfies: ['coder.fast'],
        ),
      ];
      expect(
        profiles
            .where(
              (p) => matchesExecutorSearchQuery(
                parseExecutorSearchQuery('agent:codex provider:openai'),
                p,
              ),
            )
            .map((p) => p.id),
        ['codex-local'],
      );
      expect(
        profiles
            .where(
              (p) => matchesExecutorSearchQuery(
                parseExecutorSearchQuery('capability:network:git'),
                p,
              ),
            )
            .map((p) => p.id),
        ['claude-local'],
      );
      final executorFacets = buildExecutorSearchFacets(profiles);
      expect(executorFacets.countFor('agent', 'claude_code'), 1);
      expect(executorFacets.countFor('capability', 'tools:write'), 2);

      const cronJobs = [
        CronJobView(
          job: 'daily-sync',
          enabled: true,
          targetKind: 'ticket',
          role: 'coder',
          project: 'acme/app',
          prompt: 'Sync repos',
        ),
        CronJobView(
          job: 'weekly-brief',
          enabled: false,
          targetKind: 'main',
          prompt: 'Summarize progress',
        ),
      ];
      expect(
        cronJobs
            .where(
              (j) => matchesCronSearchQuery(
                parseCronSearchQuery('status:enabled target:ticket role:coder'),
                j,
              ),
            )
            .map((j) => j.job),
        ['daily-sync'],
      );
      expect(
        cronJobs
            .where(
              (j) => matchesCronSearchQuery(
                parseCronSearchQuery('status:disabled target:主会话'),
                j,
              ),
            )
            .map((j) => j.job),
        ['weekly-brief'],
      );
      final cronFacets = buildCronSearchFacets(cronJobs);
      expect(cronFacets.countFor('status', 'enabled'), 1);
      expect(cronFacets.countFor('status', 'disabled'), 1);
      expect(cronFacets.countFor('target', 'main'), 1);

      const hooks = [
        HookConfigView(
          id: 'clean-proj',
          name: '项目清理',
          enabled: true,
          scope: 'project',
          projectId: 'prj_1',
          project: 'acme/app',
          on: ['plan.completed'],
          action: HookCommandActionView(command: './clean.sh'),
        ),
        HookConfigView(
          id: 'global-audit',
          name: '全局审计',
          enabled: false,
          scope: 'global',
          on: ['plan.cancelled'],
          action: HookCommandActionView(command: './audit.sh'),
        ),
      ];
      const hookRuns = [
        HookRunView(
          id: 'hr_1',
          hookId: 'clean-proj',
          hookName: '项目清理',
          sourceScope: 'project',
          event: 'plan.completed',
          entityId: '1',
          planSlug: 'rollout-v2',
          project: 'acme/app',
          command: './clean.sh',
          cwd: '/work/acme',
          status: 'failed',
          error: 'permission denied',
        ),
        HookRunView(
          id: 'hr_2',
          hookId: 'global-audit',
          hookName: '全局审计',
          sourceScope: 'global',
          event: 'plan.cancelled',
          entityId: '2',
          planSlug: 'cleanup-v1',
          command: './audit.sh',
          cwd: '/work',
          status: 'succeeded',
        ),
      ];
      expect(
        hooks
            .where(
              (h) => matchesHookSearchQuery(
                parseHookSearchQuery('scope:project status:enabled'),
                h,
              ),
            )
            .map((h) => h.id),
        ['clean-proj'],
      );
      expect(
        hooks
            .where(
              (h) => matchesHookSearchQuery(
                parseHookSearchQuery('scope:global'),
                h,
              ),
            )
            .map((h) => h.id),
        ['global-audit'],
      );
      expect(
        hookRuns
            .where(
              (r) => matchesHookRunSearchQuery(
                parseHookSearchQuery('status:failed'),
                r,
              ),
            )
            .map((r) => r.id),
        ['hr_1'],
      );
      expect(
        hookRuns
            .where(
              (r) => matchesHookRunSearchQuery(
                parseHookSearchQuery('plan:rollout-v2'),
                r,
              ),
            )
            .map((r) => r.id),
        ['hr_1'],
      );
      expect(
        hookRuns
            .where(
              (r) => matchesHookRunSearchQuery(parseHookSearchQuery('全局审计'), r),
            )
            .map((r) => r.id),
        ['hr_2'],
      );
      final hookFacets = buildHookSearchFacets(hooks, hookRuns);
      expect(hookFacets.countFor('scope', 'project'), 2);
      expect(hookFacets.countFor('scope', 'global'), 2);
      expect(hookFacets.countFor('status', 'failed'), 1);
      expect(hookFacets.countFor('plan', 'rollout-v2'), 1);
    });
  });

  testWidgets(
    'StructuredSearchBar works across Tasks, Board, Plans, and Memories inside SuperAgentGuiApp',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport(
        initialProjects: const [
          ProjectView(
            name: 'acme/app',
            kind: 'git',
            gitUrl: 'https://github.com/acme/app.git',
          ),
          ProjectView(
            name: 'beta/api',
            kind: 'git',
            gitUrl: 'https://github.com/beta/api.git',
          ),
        ],
        initialTickets: const [
          TicketSummary(
            id: 'T-101',
            shortName: 'auth-fix',
            title: 'Auth Fix',
            project: 'acme/app',
            role: 'coder',
            phase: TicketPhase.personReview,
          ),
          TicketSummary(
            id: 'T-102',
            shortName: 'api-doc',
            title: 'API Docs',
            project: 'beta/api',
            role: 'writer',
            phase: TicketPhase.working,
          ),
        ],
      );
      fake.currentPlans = const [
        PlanDetailView(
          id: 1,
          slug: 'active-plan',
          title: 'Active Plan',
          summary: 'Executing now',
          status: PlanStatus.executing,
          project: 'acme/app',
          orchestratorRole: 'coder',
        ),
        PlanDetailView(
          id: 2,
          slug: 'archived-plan',
          title: 'Archived Plan',
          summary: 'Already archived',
          status: PlanStatus.archived,
          project: 'beta/api',
          orchestratorRole: 'writer',
        ),
      ];
      fake.currentMemories = const [
        MemoryEntryView(
          id: 11,
          horizon: 'long',
          scopeKind: 'project',
          scopeId: 'acme/app',
          trust: 'confirmed',
          key: 'active_mem',
          abstractText: 'Keep this active',
          status: 'active',
        ),
        MemoryEntryView(
          id: 12,
          horizon: 'short',
          scopeKind: 'role',
          scopeId: 'coder',
          trust: 'note',
          key: 'archived_mem',
          abstractText: 'Archived entry',
          status: 'archived',
        ),
      ];

      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final layoutCubit = ShellLayoutCubit(storage: storage);
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
        layoutCubit.close();
      });

      await tester.pumpWidget(
        SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
      );
      await tester.pumpAndSettle();
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await tester.pumpAndSettle();

      // 1. Work stage (Board) structured search autocomplete + keyboard completion + negation.
      await tester.tap(find.byKey(const Key('shell.nav.work')));
      await tester.pumpAndSettle();
      final boardSearch = find.byKey(const Key('shell.board.searchField'));
      await tester.tap(boardSearch);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.board.suggestions')), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('shell.board.suggestion.qual.role')),
      );
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.board.suggestions')), findsNothing);
      expect(
        find.byKey(const Key('shell.board.activeFilters')),
        findsOneWidget,
      );

      // Clear via button, then verify negation filters tickets cleanly.
      await tester.tap(find.byKey(const Key('shell.board.clearSearchButton')));
      await tester.pumpAndSettle();
      await tester.enterText(boardSearch, '-role:coder');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.board.card.T-101')), findsNothing);
      expect(find.byKey(const Key('shell.board.card.T-102')), findsOneWidget);
      expect(find.byKey(const Key('shell.board.searchChip')), findsOneWidget);
      await tester.tap(find.byKey(const Key('shell.board.clearSearchButton')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.board.card.T-101')), findsOneWidget);

      // 2. Plans mode in Work stage: archived hidden by default, status:archived reveals it.
      layoutCubit.openWork(mode: 'plans');
      await tester.pumpAndSettle();
      final plansStage = find.byKey(const Key('shell.plansStage'));
      expect(
        find.descendant(of: plansStage, matching: find.text('Active Plan')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: plansStage, matching: find.text('Archived Plan')),
        findsNothing,
      );
      final planSearch = find.byKey(const Key('plans.searchField'));
      await tester.enterText(planSearch, 'status:archived');
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: plansStage, matching: find.text('Active Plan')),
        findsNothing,
      );
      expect(
        find.descendant(of: plansStage, matching: find.text('Archived Plan')),
        findsOneWidget,
      );
      await tester.enterText(planSearch, 'no-such-plan');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.clearFilters')), findsOneWidget);
      await tester.tap(find.byKey(const Key('plans.clearFilters')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: plansStage, matching: find.text('Active Plan')),
        findsOneWidget,
      );

      // 3. Memories stage: archived hidden by default, is:archived reveals it.
      layoutCubit.openSettings(NavSection.decisions);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.memories.item.11')), findsOneWidget);
      expect(find.byKey(const Key('shell.memories.item.12')), findsNothing);
      final memSearch = find.byKey(const Key('shell.memories.searchField'));
      await tester.enterText(memSearch, 'is:archived');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.memories.item.11')), findsNothing);
      expect(find.byKey(const Key('shell.memories.item.12')), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('shell.memories.chip.is:archived.remove')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.memories.item.11')), findsOneWidget);
      expect(find.byKey(const Key('shell.memories.item.12')), findsNothing);
    },
  );

  testWidgets(
    'Board search query does not leak into Plans tab and plans.clearFilters restores scoped plans',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport(
        initialProjects: const [
          ProjectView(
            name: 'acme/app',
            kind: 'git',
            gitUrl: 'https://github.com/acme/app.git',
          ),
        ],
        initialTickets: const [
          TicketSummary(
            id: 'T-101',
            shortName: 'auth-fix',
            title: 'Auth Fix',
            project: 'acme/app',
            role: 'coder',
            phase: TicketPhase.personReview,
          ),
          TicketSummary(
            id: 'T-102',
            shortName: 'api-doc',
            title: 'API Docs',
            project: 'acme/app',
            role: 'writer',
            phase: TicketPhase.working,
          ),
        ],
      );
      fake.currentPlans = const [
        PlanDetailView(
          id: 1,
          slug: 'active-plan',
          title: 'Active Plan',
          summary: 'Executing now',
          status: PlanStatus.executing,
          project: 'acme/app',
          orchestratorRole: 'coder',
        ),
        PlanDetailView(
          id: 2,
          slug: 'second-plan',
          title: 'Second Plan',
          summary: 'Drafting next',
          status: PlanStatus.pendingReview,
          project: 'acme/app',
          orchestratorRole: 'writer',
        ),
      ];

      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final layoutCubit = ShellLayoutCubit(storage: storage);
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
        layoutCubit.close();
      });

      await tester.pumpWidget(
        SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
      );
      await tester.pumpAndSettle();
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await tester.pumpAndSettle();

      // Enter a ticket-only / non-matching query on Kanban.
      await tester.tap(find.byKey(const Key('shell.nav.work')));
      await tester.pumpAndSettle();
      final boardSearch = find.byKey(const Key('shell.board.searchField'));
      await tester.enterText(boardSearch, 'has:pr nomatch-ticket');
      await tester.pumpAndSettle();

      final shellCtx = tester.element(
        find.byKey(const Key('shell.expandedLayout')),
      );
      final boardCubit = shellCtx.read<TicketBoardCubit>();
      final plansBloc = shellCtx.read<PlansBloc>();
      expect(boardCubit.state.searchQuery, 'has:pr nomatch-ticket');
      expect(plansBloc.state.searchQuery, isEmpty);
      expect(find.byKey(const Key('shell.board.card.T-101')), findsNothing);
      expect(find.byKey(const Key('shell.board.card.T-102')), findsNothing);

      // Switch to Plans -> board query must not leak or hide plans.
      await tester.tap(find.byKey(const Key('shell.nav.plans')));
      await tester.pumpAndSettle();
      final plansStage = find.byKey(const Key('shell.plansStage'));
      final planSearch = find.byKey(const Key('plans.searchField'));
      final planEditable = tester.widget<EditableText>(
        find.descendant(of: planSearch, matching: find.byType(EditableText)),
      );
      expect(planEditable.controller.text, isEmpty);
      expect(find.byKey(const Key('plans.clearFilters')), findsNothing);
      expect(
        find.descendant(of: plansStage, matching: find.text('Active Plan')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: plansStage, matching: find.text('Second Plan')),
        findsOneWidget,
      );

      // Filter Plans to empty while TicketBoardCubit.searchQuery is non-empty,
      // then clear via plans.clearFilters.
      await tester.enterText(planSearch, 'no-such-plan');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.clearFilters')), findsOneWidget);
      expect(
        find.descendant(of: plansStage, matching: find.text('Active Plan')),
        findsNothing,
      );

      await tester.tap(find.byKey(const Key('plans.clearFilters')));
      await tester.pumpAndSettle();
      expect(plansBloc.state.searchQuery, isEmpty);
      expect(find.byKey(const Key('plans.clearFilters')), findsNothing);
      expect(
        find.descendant(of: plansStage, matching: find.text('Active Plan')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: plansStage, matching: find.text('Second Plan')),
        findsOneWidget,
      );
      expect(boardCubit.state.searchQuery, 'has:pr nomatch-ticket');

      // Returning to Tasks Kanban preserves the board search query and filtering.
      await tester.tap(find.byKey(const Key('shell.nav.work')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.board.view.kanban')));
      await tester.pumpAndSettle();
      expect(boardCubit.state.searchQuery, 'has:pr nomatch-ticket');
      final boardEditable = tester.widget<EditableText>(
        find.descendant(of: boardSearch, matching: find.byType(EditableText)),
      );
      expect(boardEditable.controller.text, 'has:pr nomatch-ticket');
      expect(find.byKey(const Key('shell.board.card.T-101')), findsNothing);
      expect(find.byKey(const Key('shell.board.card.T-102')), findsNothing);
    },
  );
}
