import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/state/async_data_slice.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/stage_scaffold.dart';
import 'package:superagent_gui/core/widgets/structured_search_bar.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/executors/executors_section.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/governance/ui/projects/projects_section.dart';
import 'package:superagent_gui/features/governance/ui/roles/roles_section.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/decisions_stage.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

Widget _wrapForui(Widget child) {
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

HubConnectionState _connState({required bool isAdmin}) {
  return HubConnectionState(
    hubUrl: 'http://127.0.0.1:7788',
    token: 'test-token',
    user: HubUser(login: isAdmin ? 'admin' : 'viewer', admin: isAdmin),
  );
}

Future<ConnectionStorage> _createStorage() async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  return ConnectionStorage(prefs);
}

void _expectPrimarySmallPlusButton(WidgetTester tester, Key key) {
  final finder = find.byKey(key);
  expect(finder, findsOneWidget);
  final button = tester.widget<SaButton>(finder);
  expect(button.variant, SaButtonVariant.primary);
  expect(button.size, SaButtonSize.sm);
  expect(
    find.descendant(of: finder, matching: find.byIcon(LucideIcons.plus)),
    findsOneWidget,
  );
}

void main() {
  group('StageHeader CTA standardization across all 8 peer stages', () {
    testWidgets(
      'StageHeader wraps cleanly at narrow width (220px) without overflow or clipping',
      (tester) async {
        tester.view.physicalSize = const Size(220, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        var pressed = false;
        await tester.pumpWidget(
          _wrapForui(
            Padding(
              padding: const EdgeInsets.all(12),
              child: StageHeader(
                title: '生命周期钩子',
                itemCount: 12,
                subtitle: '配置工作区默认生命周期规则，在计划验收通过或取消后自动执行清理脚本。',
                primaryAction: StageHeaderAction(
                  key: const Key('test.narrow.cta'),
                  label: '新建钩子',
                  onPress: () => pressed = true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.text('生命周期钩子（12）'), findsOneWidget);
        _expectPrimarySmallPlusButton(tester, const Key('test.narrow.cta'));
        await tester.tap(find.byKey(const Key('test.narrow.cta')));
        await tester.pumpAndSettle();
        expect(pressed, isTrue);
      },
    );

    testWidgets(
      'McpStage promotes 添加服务 to StageHeader primary CTA and keeps sync/disableAll in overflow menu',
      (tester) async {
        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final gov = GovernanceBloc(connection: conn);
        final scroll = ScrollController();
        addTearDown(() {
          scroll.dispose();
          gov.close();
          conn.close();
        });

        const govState = GovernanceState(
          integrationsSlice: AsyncDataSlice(
            data: [
              IntegrationView(
                id: 'docs',
                kind: 'mcp',
                name: 'Docs MCP',
                enabled: true,
                settings: {'transport': 'http', 'accessMode': 'read_only'},
              ),
            ],
            hasLoaded: true,
          ),
        );

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              McpStage(
                conn: _connState(isAdmin: true),
                gov: govState,
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(StageHeader), findsOneWidget);
        _expectPrimarySmallPlusButton(
          tester,
          const Key('shell.mcps.addButton'),
        );
        expect(find.byKey(const Key('shell.mcps.moreMenu')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.mcps.moreMenu')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.mcps.menu.add')), findsNothing);
        expect(find.byKey(const Key('shell.mcps.menu.sync')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.mcps.menu.disableAll')),
          findsOneWidget,
        );

        // Read-only role hides both primary CTA and overflow menu, keeps search active.
        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              McpStage(
                conn: _connState(isAdmin: false),
                gov: govState,
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.mcps.addButton')), findsNothing);
        expect(find.byKey(const Key('shell.mcps.moreMenu')), findsNothing);
        expect(find.byType(StageReadOnlyBanner), findsOneWidget);
        expect(find.byKey(const Key('shell.mcps.search')), findsOneWidget);
      },
    );

    testWidgets(
      'PluginsStage promotes 从来源安装 to StageHeader primary CTA and keeps sync/disableAll in overflow menu',
      (tester) async {
        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final gov = GovernanceBloc(connection: conn);
        final scroll = ScrollController();
        addTearDown(() {
          scroll.dispose();
          gov.close();
          conn.close();
        });

        const govState = GovernanceState(
          integrationsSlice: AsyncDataSlice(
            data: [
              IntegrationView(
                id: 'bot-a',
                kind: 'plugin',
                name: 'Bot A',
                enabled: true,
              ),
            ],
            hasLoaded: true,
          ),
        );

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              PluginsStage(
                conn: _connState(isAdmin: true),
                gov: govState,
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(StageHeader), findsOneWidget);
        _expectPrimarySmallPlusButton(
          tester,
          const Key('shell.plugins.installButton'),
        );
        expect(find.byKey(const Key('shell.plugins.moreMenu')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.plugins.moreMenu')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.plugins.menu.install')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.plugins.menu.sync')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.plugins.menu.disableAll')),
          findsOneWidget,
        );

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              PluginsStage(
                conn: _connState(isAdmin: false),
                gov: govState,
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.plugins.installButton')),
          findsNothing,
        );
        expect(find.byKey(const Key('shell.plugins.moreMenu')), findsNothing);
        expect(find.byType(StageReadOnlyBanner), findsOneWidget);
        expect(find.byKey(const Key('shell.plugins.search')), findsOneWidget);
      },
    );

    testWidgets(
      'ProjectsSection, RolesSection, ExecutorsSection, CronStage, HooksStage, and DecisionsStage render standardized StageHeader primary CTAs',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(connection: conn);
        final scroll = ScrollController();
        addTearDown(() {
          scroll.dispose();
          insights.close();
          gov.close();
          conn.close();
        });

        final cases = <(String, Widget, Key)>[
          (
            'ProjectsSection',
            SingleChildScrollView(
              child: ProjectsSection(
                conn: _connState(isAdmin: true),
                gov: const GovernanceState(),
                onStartChatWithProject: (_) {},
              ),
            ),
            const Key('shell.projects.openEditorButton'),
          ),
          (
            'RolesSection',
            SingleChildScrollView(
              child: RolesSection(
                conn: _connState(isAdmin: true),
                gov: const GovernanceState(),
              ),
            ),
            const Key('shell.roles.openEditorButton'),
          ),
          (
            'ExecutorsSection',
            SingleChildScrollView(
              child: ExecutorsSection(
                conn: _connState(isAdmin: true),
                gov: const GovernanceState(),
              ),
            ),
            const Key('shell.executors.openEditorButton'),
          ),
          (
            'CronStage',
            CronStage(
              conn: _connState(isAdmin: true),
              gov: const GovernanceState(),
              scrollController: scroll,
            ),
            const Key('shell.cron.newButton'),
          ),
          (
            'HooksStage',
            HooksStage(
              conn: _connState(isAdmin: true),
              gov: const GovernanceState(),
              scrollController: scroll,
            ),
            const Key('shell.hooks.createButton'),
          ),
          (
            'DecisionsStage',
            DecisionsStage(
              conn: _connState(isAdmin: true),
              gov: const GovernanceState(),
              insights: const InsightsState(),
              scrollController: scroll,
            ),
            const Key('shell.memories.openEditorButton'),
          ),
        ];

        for (final entry in cases) {
          await tester.pumpWidget(
            MultiBlocProvider(
              providers: [
                BlocProvider.value(value: gov),
                BlocProvider.value(value: insights),
              ],
              child: _wrapForui(entry.$2),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.byType(StageHeader),
            findsOneWidget,
            reason: '${entry.$1} should render StageHeader',
          );
          _expectPrimarySmallPlusButton(tester, entry.$3);
        }
      },
    );
  });

  group('StructuredSearchBar parity across the 5 newly covered lists', () {
    testWidgets(
      'ProjectsSection filters by text and kind/owner qualifiers, works for read-only users, and clears empty filter',
      (tester) async {
        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() {
          gov.close();
          conn.close();
        });

        const govState = GovernanceState(
          projects: [
            ProjectView(
              id: 'prj_1',
              name: 'acme/app',
              kind: 'local',
              path: '/tmp/acme',
              ownerRole: 'coder',
            ),
            ProjectView(
              id: 'prj_2',
              name: 'beta/api',
              kind: 'git',
              gitUrl: 'https://github.com/beta/api.git',
              branch: 'main',
            ),
          ],
        );

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              SingleChildScrollView(
                child: ProjectsSection(
                  conn: _connState(isAdmin: false),
                  gov: govState,
                  onStartChatWithProject: (_) {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(StructuredSearchBar), findsOneWidget);
        expect(
          find.byKey(const Key('shell.projects.openEditorButton')),
          findsNothing,
        );
        expect(find.text('已配置 · 2'), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('shell.projects.search')),
          'kind:git',
        );
        await tester.pumpAndSettle();

        expect(find.text('已配置 · 1 / 2'), findsOneWidget);
        expect(find.text('beta/api'), findsOneWidget);
        expect(find.text('acme/app'), findsNothing);

        await tester.enterText(
          find.byKey(const Key('shell.projects.search')),
          'no-match-xyz',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.projects.emptyFiltered')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.projects.clearFilters')));
        await tester.pumpAndSettle();
        expect(find.text('acme/app'), findsOneWidget);
        expect(find.text('beta/api'), findsOneWidget);
      },
    );

    testWidgets(
      'RolesSection filters by collaboration/provider qualifiers and clears empty filter',
      (tester) async {
        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() {
          gov.close();
          conn.close();
        });

        const govState = GovernanceState(
          roles: [
            RoleView(
              name: 'coder',
              prompt: 'Write code',
              providerKind: 'approved_saas',
              providerName: 'anthropic',
              modelId: 'claude-sonnet',
              collaboration: 'delegate',
              workers: ['claude-local'],
            ),
            RoleView(
              name: 'reviewer',
              prompt: 'Review code',
              providerKind: 'approved_saas',
              providerName: 'openai',
              modelId: 'gpt-5',
              collaboration: 'solo',
            ),
          ],
        );

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              SingleChildScrollView(
                child: RolesSection(
                  conn: _connState(isAdmin: true),
                  gov: govState,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('shell.roles.search')),
          'collaboration:delegate',
        );
        await tester.pumpAndSettle();

        expect(find.text('已配置 · 1 / 2'), findsOneWidget);
        expect(find.text('coder'), findsOneWidget);
        expect(find.text('reviewer'), findsNothing);

        await tester.enterText(
          find.byKey(const Key('shell.roles.search')),
          'provider:unknown',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.roles.emptyFiltered')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.roles.clearFilters')));
        await tester.pumpAndSettle();
        expect(find.text('reviewer'), findsOneWidget);
      },
    );

    testWidgets(
      'ExecutorsSection filters by agent/capability qualifiers and clears empty filter',
      (tester) async {
        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() {
          gov.close();
          conn.close();
        });

        const govState = GovernanceState(
          profiles: [
            FleetProfileView(
              id: 'claude-local',
              agent: 'claude_code',
              providerKind: 'approved_saas',
              providerName: 'anthropic',
              capabilities: ['tools:write', 'network:git'],
            ),
            FleetProfileView(
              id: 'codex-local',
              agent: 'codex',
              providerKind: 'approved_saas',
              providerName: 'openai',
              capabilities: ['tools:write'],
            ),
          ],
        );

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              SingleChildScrollView(
                child: ExecutorsSection(
                  conn: _connState(isAdmin: false),
                  gov: govState,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('shell.executors.search')),
          'agent:codex',
        );
        await tester.pumpAndSettle();

        expect(find.text('已配置 · 1 / 2'), findsOneWidget);
        expect(find.text('codex-local'), findsOneWidget);
        expect(find.text('claude-local'), findsNothing);

        await tester.enterText(
          find.byKey(const Key('shell.executors.search')),
          'agent:missing',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.executors.emptyFiltered')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.executors.clearFilters')));
        await tester.pumpAndSettle();
        expect(find.text('claude-local'), findsOneWidget);
      },
    );

    testWidgets(
      'CronStage filters jobs by status/target qualifiers and shows clear action when empty',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final gov = GovernanceBloc(connection: conn);
        final scroll = ScrollController();
        addTearDown(() {
          scroll.dispose();
          gov.close();
          conn.close();
        });

        const govState = GovernanceState(
          cronJobsSlice: AsyncDataSlice(
            data: [
              CronJobView(
                job: 'daily-sync',
                enabled: true,
                targetKind: 'ticket',
                role: 'coder',
                prompt: 'Sync repos',
              ),
              CronJobView(
                job: 'weekly-brief',
                enabled: false,
                targetKind: 'main',
                prompt: 'Summarize',
              ),
            ],
            hasLoaded: true,
          ),
        );

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              CronStage(
                conn: _connState(isAdmin: true),
                gov: govState,
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('shell.cron.search')),
          'status:disabled',
        );
        await tester.pumpAndSettle();

        expect(find.text('已配置 · 1 / 2'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.cron.item.weekly-brief')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.cron.item.daily-sync')),
          findsNothing,
        );

        await tester.enterText(
          find.byKey(const Key('shell.cron.search')),
          'nonexistent-cron',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.cron.emptyFiltered')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.cron.clearFilters')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.cron.item.daily-sync')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'HooksStage replaces scope buttons with StructuredSearchBar, filters hooks and hookRuns, and shows clear action',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final gov = GovernanceBloc(connection: conn);
        final scroll = ScrollController();
        addTearDown(() {
          scroll.dispose();
          gov.close();
          conn.close();
        });

        const govState = GovernanceState(
          hooksSlice: AsyncDataSlice(
            data: [
              HookConfigView(
                id: 'proj-clean',
                name: '项目清理',
                enabled: true,
                scope: 'project',
                project: 'acme/app',
                action: HookCommandActionView(command: './clean.sh'),
              ),
              HookConfigView(
                id: 'global-audit',
                name: '全局审计',
                enabled: true,
                scope: 'global',
                action: HookCommandActionView(command: './audit.sh'),
              ),
            ],
            hasLoaded: true,
          ),
          hookRuns: [
            HookRunView(
              id: 'hr_1',
              hookId: 'proj-clean',
              hookName: '项目清理',
              sourceScope: 'project',
              event: 'plan.completed',
              entityId: '1',
              planSlug: 'rollout-v2',
              project: 'acme/app',
              command: './clean.sh',
              cwd: '/tmp/acme',
              status: 'failed',
              error: 'boom',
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
              cwd: '/tmp',
              status: 'succeeded',
            ),
          ],
        );

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              HooksStage(
                conn: _connState(isAdmin: true),
                gov: govState,
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Standalone scope toggle buttons are removed; StructuredSearchBar is present.
        expect(find.byType(StructuredSearchBar), findsOneWidget);
        expect(find.widgetWithText(SaButton, '全部'), findsNothing);

        // Quick filters include scope:project and scope:global.
        await tester.tap(find.byKey(const Key('shell.hooks.filterToggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.hooks.suggestion.quick.scope.project')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.hooks.suggestion.quick.scope.global')),
          findsOneWidget,
        );

        // Apply scope:project quick filter -> filters both hooks and hookRuns.
        final projectQuickFilter = find.byKey(
          const Key('shell.hooks.suggestion.quick.scope.project'),
        );
        await tester.ensureVisible(projectQuickFilter);
        await tester.pumpAndSettle();
        await tester.tap(projectQuickFilter);
        await tester.pumpAndSettle();

        expect(find.text('已配置 · 1 / 2'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.hooks.card.proj-clean')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.hooks.card.global-audit')),
          findsNothing,
        );
        expect(find.byKey(const Key('shell.hooks.run.hr_1')), findsOneWidget);
        expect(find.byKey(const Key('shell.hooks.run.hr_2')), findsNothing);

        // Filter hookRuns by status:failed and plan slug.
        await tester.enterText(
          find.byKey(const Key('shell.hooks.search')),
          'status:failed plan:rollout-v2',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.hooks.run.hr_1')), findsOneWidget);
        expect(find.byKey(const Key('shell.hooks.run.hr_2')), findsNothing);

        // Empty-search state with clear action when nothing matches.
        await tester.enterText(
          find.byKey(const Key('shell.hooks.search')),
          'no-matching-hook-xyz',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.hooks.emptyFiltered')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.hooks.runs.emptyFiltered')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.hooks.clearFilters')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.hooks.card.proj-clean')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.hooks.card.global-audit')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.hooks.run.hr_1')), findsOneWidget);
        expect(find.byKey(const Key('shell.hooks.run.hr_2')), findsOneWidget);
      },
    );
  });
}
