import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/state/async_data_slice.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/person_source_avatar.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/governance/ui/projects/projects_stage.dart';
import 'package:superagent_gui/features/governance/ui/roles/role_editor_card.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_detail_view.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/center_stage_header.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/ticket_inspector_pane.dart';

import 'support/fake_transport.dart';

Future<S> _until<S>(
  BlocBase<S> bloc,
  bool Function(S) predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  if (predicate(bloc.state)) return bloc.state;
  return bloc.stream.firstWhere(predicate).timeout(timeout);
}

const _governanceOps = {
  'roles',
  'projects',
  'main-session',
  'skills',
  'governance/summary',
  'cron',
  'hooks',
  'hooks/runs',
  'integrations',
  'watches',
};

List<String> _govRpcCalls(FakeTransport transport) =>
    transport.calls.where(_governanceOps.contains).toList();

ConnectionBloc _buildConn(FakeTransport transport) => ConnectionBloc(
  clientFactory: ({required baseUrl, required token}) => transport,
);

Widget _wrapWithTheme({
  required Widget child,
  required GovernanceBloc govBloc,
  ConnectionBloc? connBloc,
  TicketBoardCubit? boardBloc,
  TicketDetailBloc? detailBloc,
  PlansBloc? plansBloc,
}) {
  final providers = <BlocProvider>[
    BlocProvider<GovernanceBloc>.value(value: govBloc),
    if (connBloc != null) BlocProvider<ConnectionBloc>.value(value: connBloc),
    if (boardBloc != null)
      BlocProvider<TicketBoardCubit>.value(value: boardBloc),
    if (detailBloc != null)
      BlocProvider<TicketDetailBloc>.value(value: detailBloc),
    if (plansBloc != null) BlocProvider<PlansBloc>.value(value: plansBloc),
  ];
  return MultiBlocProvider(
    providers: providers,
    child: MaterialApp(
      theme: ThemeData.light().copyWith(
        extensions: const [AppVisualTokens.light],
      ),
      home: AppTheme(
        data: systemCjkLightDesktopTheme,
        child: Scaffold(body: child),
      ),
    ),
  );
}

FakeTransport _seededTransport() {
  final fake = FakeTransport();
  fake.currentCronJobs = const [
    CronJobView(job: 'nightly-audit', cron: '0 2 * * *', prompt: 'Run audit'),
    CronJobView(job: 'weekly-sync', cron: '0 9 * * 1', prompt: 'Sync backlog'),
  ];
  fake.currentWatches = const [
    ExternalWatchView(
      id: 'wch_1',
      ownerKind: 'plan',
      ownerId: '10',
      integrationId: 'mcp-gh',
      mode: 'mcp_poll',
      label: 'PR merged',
      status: 'active',
    ),
  ];
  fake.currentWakeups = const [
    ScheduledWakeupView(
      id: 'wu_1',
      ownerKind: 'plan',
      ownerId: '10',
      wakeKey: 'recheck',
      about: 'Recheck deploy',
      wakeAt: 1700000000000,
      status: 'pending',
    ),
  ];
  fake.currentHooks = const [
    HookConfigView(
      id: 'hk_1',
      name: 'Run tests',
      scope: 'global',
      on: ['plan.completed'],
      action: HookCommandActionView(command: 'npm test'),
    ),
  ];
  fake.currentHookRuns = const [
    HookRunView(
      id: 'hr_1',
      hookId: 'hk_1',
      hookName: 'Run tests',
      sourceScope: 'global',
      event: 'plan.completed',
      entityId: '10',
      command: 'npm test',
      cwd: 'project',
      status: 'succeeded',
      startedAt: 1700000000000,
    ),
  ];
  fake.currentIntegrations = <IntegrationView>[
    const IntegrationView(
      id: 'lark-bot',
      kind: 'plugin',
      name: 'Lark Bot',
      enabled: true,
      settings: {
        'display': {'label': '飞书', 'accentColor': '#3370FF'},
      },
      status: IntegrationRuntimeStatusView(
        state: 'connected',
        pluginMeta: PluginRuntimeMetaView(
          name: 'lark-cli',
          sourceName: 'lark',
          humanChannel: true,
          display: PluginDisplayMetaView(label: 'Lark', avatar: '🐦'),
        ),
      ),
    ),
    const IntegrationView(
      id: 'mcp-gh',
      kind: 'mcp',
      name: 'GitHub MCP',
      enabled: true,
      settings: {'transport': 'stdio', 'accessMode': 'read_only'},
    ),
  ];
  return fake;
}

void main() {
  group('GovernanceSummaryView model parsing', () {
    test('parses slim summary JSON including pluginSources', () {
      final summary = GovernanceSummaryView.fromJson(const {
        'cronCount': 3,
        'pendingWakeupCount': 2,
        'activeWatchCount': 4,
        'hooksSupported': false,
        'pluginSources': [
          {
            'source': 'Lark',
            'label': '飞书',
            'avatar': '🐦',
            'accentColorHex': '#3370FF',
            'humanChannel': true,
            'integrationId': 'lark-1',
          },
        ],
      });
      expect(summary.cronCount, 3);
      expect(summary.pendingWakeupCount, 2);
      expect(summary.activeWatchCount, 4);
      expect(summary.hooksSupported, isFalse);
      expect(summary.pluginSources, hasLength(1));
      expect(summary.pluginSources.single.source, 'lark');
      expect(summary.pluginSources.single.label, '飞书');
      expect(summary.pluginSources.single.avatar, '🐦');
      expect(summary.pluginSources.single.accentColorHex, '#3370FF');
      expect(summary.pluginSources.single.humanChannel, isTrue);
      expect(summary.pluginSources.single.integrationId, 'lark-1');
    });
  });

  group('Staged GovernanceBloc connect and remote-change hydration', () {
    test('Workbench connect and reconnect issue exactly 5 RPCs and 0 deferred slice calls', () async {
      final fake = _seededTransport();
      final conn = _buildConn(fake);
      final gov = GovernanceBloc(
        connection: conn,
        remoteChangeDebounce: const Duration(milliseconds: 20),
      );
      addTearDown(() async {
        await gov.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok',
        ),
      );
      await _until(gov, (s) => s.hasLoaded && !s.isLoading);

      final connectCalls = _govRpcCalls(fake);
      expect(
        connectCalls.toSet(),
        equals({
          'roles',
          'projects',
          'main-session',
          'skills',
          'governance/summary',
        }),
      );
      expect(connectCalls, hasLength(5));
      expect(fake.calls.where((c) => c == 'hooks'), isEmpty);
      expect(fake.calls.where((c) => c == 'hooks/runs'), isEmpty);
      expect(fake.calls.where((c) => c == 'cron'), isEmpty);
      expect(fake.calls.where((c) => c == 'watches'), isEmpty);
      expect(fake.calls.where((c) => c == 'integrations'), isEmpty);

      // Sidebar cronActiveCount and plugin display metadata come from summary.
      expect(gov.state.effectiveCronCount, 2);
      expect(gov.state.effectiveActiveWatchCount, 1);
      expect(gov.state.effectivePendingWakeupCount, 1);
      expect(gov.state.cronActiveCount, 4);
      expect(gov.state.summaryPluginSources, hasLength(1));
      expect(gov.state.summaryPluginSources!.single.source, 'lark');
      expect(gov.state.summaryPluginSources!.single.label, '飞书');
      expect(gov.state.summaryPluginSources!.single.avatar, '🐦');
      expect(gov.state.cronJobs, isEmpty);
      expect(gov.state.watches, isEmpty);
      expect(gov.state.integrations, isEmpty);
      expect(gov.state.hooks, isEmpty);
      expect(gov.state.hookRuns, isEmpty);

      // Reconnect also issues exactly 5 RPCs.
      fake.calls.clear();
      conn.add(const ConnectionRefreshed());
      await _until(gov, (s) => s.isLoading);
      await _until(gov, (s) => !s.isLoading);

      final reconnectCalls = _govRpcCalls(fake);
      expect(reconnectCalls, hasLength(5));
      expect(
        reconnectCalls.toSet(),
        equals({
          'roles',
          'projects',
          'main-session',
          'skills',
          'governance/summary',
        }),
      );
    });

    test('remote changes for inactive slices skip full fetches and refresh summary when needed', () async {
      final fake = _seededTransport();
      final conn = _buildConn(fake);
      final gov = GovernanceBloc(
        connection: conn,
        remoteChangeDebounce: const Duration(milliseconds: 10),
      );
      addTearDown(() async {
        await gov.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok',
        ),
      );
      await _until(gov, (s) => s.hasLoaded && !s.isLoading);
      fake.calls.clear();

      // Inactive hooks / hook_run events trigger zero RPCs.
      fake.emitHubChange('hooks');
      fake.emitHubChange('hook_run');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(_govRpcCalls(fake), isEmpty);

      // Inactive cron change refreshes only governance/summary, updating badge count.
      fake.currentCronJobs = [
        ...fake.currentCronJobs,
        const CronJobView(
          job: 'hourly-check',
          cron: '0 * * * *',
          prompt: 'Check health',
        ),
      ];
      fake.emitHubChange('cron');
      await _until(gov, (s) => s.cronActiveCount == 5);
      expect(_govRpcCalls(fake), equals(['governance/summary']));

      // Inactive watches & integrations changes also refresh only governance/summary.
      fake.calls.clear();
      fake.currentWatches = const [];
      fake.emitHubChange('watches');
      await _until(gov, (s) => s.cronActiveCount == 4);
      expect(_govRpcCalls(fake), equals(['governance/summary']));

      fake.calls.clear();
      fake.currentIntegrations = const [];
      fake.emitHubChange('integrations');
      await _until(gov, (s) => s.summaryPluginSources!.isEmpty);
      expect(_govRpcCalls(fake), equals(['governance/summary']));

      // Activating HooksStage slices fetches hooks + hooks/runs once;
      // deactivating + remote change marks stale and refetches on next open.
      fake.calls.clear();
      gov.add(
        const GovernanceSlicesActivated({
          GovernanceSlice.hooks,
          GovernanceSlice.hookRuns,
        }),
      );
      await _until(gov, (s) => s.hooks.length == 1 && s.hookRuns.length == 1);
      expect(_govRpcCalls(fake).toSet(), equals({'hooks', 'hooks/runs'}));

      // Re-activating while clean does not refetch.
      fake.calls.clear();
      gov.add(
        const GovernanceSlicesDeactivated({
          GovernanceSlice.hooks,
          GovernanceSlice.hookRuns,
        }),
      );
      gov.add(
        const GovernanceSlicesActivated({
          GovernanceSlice.hooks,
          GovernanceSlice.hookRuns,
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(_govRpcCalls(fake), isEmpty);

      // Deactivate, emit remote hooks change (marks stale, 0 RPCs), then re-open -> refetches.
      gov.add(
        const GovernanceSlicesDeactivated({
          GovernanceSlice.hooks,
          GovernanceSlice.hookRuns,
        }),
      );
      fake.currentHooks = [
        ...fake.currentHooks,
        const HookConfigView(
          id: 'hk_2',
          name: 'Lint',
          scope: 'global',
          on: ['plan.completed'],
          action: HookCommandActionView(command: 'npm run lint'),
        ),
      ];
      fake.emitHubChange('hooks');
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(_govRpcCalls(fake), isEmpty);

      gov.add(const GovernanceSlicesActivated({GovernanceSlice.hooks}));
      await _until(gov, (s) => s.hooks.length == 2);
      expect(_govRpcCalls(fake), equals(['hooks']));
    });

    test('falls back cleanly to legacy cron/watches/integrations when governance/summary returns 404 or 501', () async {
      for (final statusCode in [404, 501]) {
        final fake = _seededTransport()
          ..governanceSummaryStatusCode = statusCode;
        final conn = _buildConn(fake);
        final gov = GovernanceBloc(
          connection: conn,
          remoteChangeDebounce: const Duration(milliseconds: 10),
        );
        addTearDown(() async {
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok',
          ),
        );
        await _until(gov, (s) => s.hasLoaded && !s.isLoading);

        expect(conn.state.errorMessage, isNull);
        expect(gov.state.cronJobs, hasLength(2));
        expect(gov.state.watches, hasLength(1));
        expect(gov.state.wakeups, hasLength(1));
        expect(gov.state.integrations, hasLength(2));
        expect(gov.state.cronActiveCount, 4);
        expect(gov.state.summaryPluginSources, hasLength(1));
        // hooks and hooks/runs remain deferred even on legacy fallback.
        expect(fake.calls.where((c) => c == 'hooks'), isEmpty);
        expect(fake.calls.where((c) => c == 'hooks/runs'), isEmpty);

        // Subsequent remote cron change skips governance/summary and calls cron directly.
        fake.calls.clear();
        fake.currentCronJobs = const [];
        fake.emitHubChange('cron');
        await _until(gov, (s) => s.cronJobs.isEmpty);
        expect(_govRpcCalls(fake), equals(['cron']));
      }
    });

    test(
      'overlapping slice consumers keep slice active until all unmount',
      () async {
        final fake = _seededTransport();
        final conn = _buildConn(fake);
        final gov = GovernanceBloc(
          connection: conn,
          remoteChangeDebounce: const Duration(milliseconds: 10),
        );
        addTearDown(() async {
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok',
          ),
        );
        await _until(gov, (s) => s.hasLoaded && !s.isLoading);
        fake.calls.clear();

        // Two consumers activate watches (e.g. PlanDetailPane + TicketInspectorPane).
        gov.add(const GovernanceSlicesActivated({GovernanceSlice.watches}));
        gov.add(const GovernanceSlicesActivated({GovernanceSlice.watches}));
        await _until(gov, (s) => s.watches.length == 1);
        expect(_govRpcCalls(fake), equals(['watches']));

        // One consumer unmounts -> watches is STILL active.
        fake.calls.clear();
        gov.add(const GovernanceSlicesDeactivated({GovernanceSlice.watches}));
        fake.currentWatches = const [];
        fake.emitHubChange('watches');
        await _until(gov, (s) => s.watches.isEmpty);
        expect(_govRpcCalls(fake), equals(['watches']));

        // Second consumer unmounts -> watches is now inactive; remote change uses summary.
        fake.calls.clear();
        gov.add(const GovernanceSlicesDeactivated({GovernanceSlice.watches}));
        fake.currentWatches = const [
          ExternalWatchView(
            id: 'wch_2',
            ownerKind: 'plan',
            ownerId: '10',
            integrationId: 'mcp-gh',
            mode: 'mcp_poll',
            label: 'New watch',
            status: 'active',
          ),
        ];
        fake.emitHubChange('watches');
        await _until(gov, (s) => s.effectiveActiveWatchCount == 1);
        expect(_govRpcCalls(fake), equals(['governance/summary']));
      },
    );
  });

  group('Off-screen view widgets hydrate required slices on mount', () {
    testWidgets(
      'HooksStage, ProjectsStage, CronStage, PluginsStage, McpStage, RoleEditorCard, PlanDetailPane, and TicketInspectorPane activate slices',
      (tester) async {
        Future<void> verifyStage({
          required Widget Function(
            ConnectionBloc conn,
            GovernanceBloc gov,
            TicketDetailBloc detail,
            ScrollController sc,
          )
          builder,
          required Set<String> expectedOps,
        }) async {
          final fake = _seededTransport();
          final conn = _buildConn(fake);
          final gov = GovernanceBloc(connection: conn);
          final board = TicketBoardCubit(connection: conn);
          final detail = TicketDetailBloc(connection: conn, board: board);
          final plans = PlansBloc(connection: conn);
          final sc = ScrollController();

          conn.add(
            const ConnectionRequested(
              hubUrl: 'http://127.0.0.1:7788',
              token: 'tok',
            ),
          );
          await _until(gov, (s) => s.hasLoaded && !s.isLoading);
          fake.calls.clear();

          await tester.pumpWidget(
            _wrapWithTheme(
              govBloc: gov,
              connBloc: conn,
              boardBloc: board,
              detailBloc: detail,
              plansBloc: plans,
              child: BlocBuilder<GovernanceBloc, GovernanceState>(
                builder: (context, govState) => builder(conn, gov, detail, sc),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 50));

          expect(
            _govRpcCalls(fake).toSet(),
            equals(expectedOps),
            reason: 'Expected $expectedOps on mount, got ${_govRpcCalls(fake)}',
          );

          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump(const Duration(milliseconds: 300));
          sc.dispose();
          unawaited(plans.close());
          unawaited(detail.close());
          unawaited(board.close());
          unawaited(gov.close());
          unawaited(conn.close());
          await tester.pump();
        }

        await verifyStage(
          builder: (conn, gov, detail, sc) => HooksStage(
            conn: conn.state,
            gov: gov.state,
            scrollController: sc,
          ),
          expectedOps: {'hooks', 'hooks/runs'},
        );

        await verifyStage(
          builder: (conn, gov, detail, sc) => ProjectsStage(
            conn: conn.state,
            gov: gov.state,
            scrollController: sc,
            onStartChat: (_) {},
          ),
          expectedOps: {'hooks'},
        );

        await verifyStage(
          builder: (conn, gov, detail, sc) =>
              CronStage(conn: conn.state, gov: gov.state, scrollController: sc),
          expectedOps: {'cron', 'watches'},
        );

        await verifyStage(
          builder: (conn, gov, detail, sc) => PluginsStage(
            conn: conn.state,
            gov: gov.state,
            scrollController: sc,
          ),
          expectedOps: {'integrations', 'watches'},
        );

        await verifyStage(
          builder: (conn, gov, detail, sc) =>
              McpStage(conn: conn.state, gov: gov.state, scrollController: sc),
          expectedOps: {'integrations', 'watches'},
        );

        await verifyStage(
          builder: (conn, gov, detail, sc) => SingleChildScrollView(
            child: RoleEditorCard(
              gov: gov.state,
              onCancel: () {},
              onSave: (_, _) {},
            ),
          ),
          expectedOps: {'integrations'},
        );

        await verifyStage(
          builder: (conn, gov, detail, sc) => PlanDetailPane(
            data: const PlanDetailPaneData(
              detail: PlanDetailView(
                id: 10,
                sessionId: 'ps_10',
                slug: 'plan-10',
                title: 'Plan 10',
                summary: 'Summary',
                status: PlanStatus.executing,
                bodyMarkdown: '# Plan 10',
              ),
              mutating: false,
            ),
            gov: gov.state,
            board: const TicketBoardState(),
          ),
          expectedOps: {'watches'},
        );

        await verifyStage(
          builder: (conn, gov, detail, sc) => TicketInspectorPane(
            inspectorTab: InspectorTab.tasks,
            gov: gov.state,
            detail: const TicketDetailState(
              openTicketId: 'T-1',
              ticket: TicketSummary(
                id: 'T-1',
                shortName: 't-1',
                title: 'Ticket 1',
                phase: TicketPhase.working,
              ),
            ),
          ),
          expectedOps: {'watches'},
        );
      },
    );

    testWidgets(
      'CenterStageHeader avoids flashing (0) for unloaded deferred slices and uses summary counts for cron',
      (tester) async {
        final layoutCubit = ShellLayoutCubit();
        final conn = _buildConn(FakeTransport());
        final gov = GovernanceBloc(connection: conn);
        const unloadedState = GovernanceState(
          cronJobsSlice: AsyncDataSlice<List<CronJobView>>(data: []),
          hooksSlice: AsyncDataSlice<List<HookConfigView>>(data: []),
          integrationsSlice: AsyncDataSlice<List<IntegrationView>>(data: []),
          summaryCronCount: 2,
          summaryActiveWatchCount: 1,
          hasLoaded: true,
        );
        const loadedState = GovernanceState(
          cronJobsSlice: AsyncDataSlice<List<CronJobView>>(
            data: [
              CronJobView(
                job: 'nightly',
                cron: '0 2 * * *',
                prompt: 'Audit',
                enabled: true,
              ),
              CronJobView(
                job: 'paused',
                cron: '0 3 * * *',
                prompt: 'Paused',
                enabled: false,
              ),
            ],
            hasLoaded: true,
          ),
          hooksSlice: AsyncDataSlice<List<HookConfigView>>(
            data: [
              HookConfigView(
                id: 'hk_1',
                name: 'Run tests',
                scope: 'global',
                on: ['plan.completed'],
                action: HookCommandActionView(command: 'npm test'),
              ),
            ],
            hasLoaded: true,
          ),
          integrationsSlice: AsyncDataSlice<List<IntegrationView>>(
            data: [
              IntegrationView(
                id: 'mcp-gh',
                kind: 'mcp',
                name: 'GitHub MCP',
                enabled: true,
              ),
              IntegrationView(
                id: 'plugin-discord',
                kind: 'plugin',
                name: 'Discord',
                enabled: true,
              ),
            ],
            hasLoaded: true,
          ),
          summaryCronCount: 2,
          summaryActiveWatchCount: 1,
          hasLoaded: true,
        );

        Future<void> pumpHeader(
          NavSection section,
          GovernanceState state,
        ) async {
          await tester.pumpWidget(
            MultiBlocProvider(
              providers: [
                BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
                BlocProvider<ConnectionBloc>.value(value: conn),
                BlocProvider<GovernanceBloc>.value(value: gov),
              ],
              child: MaterialApp(
                theme: ThemeData.light().copyWith(
                  extensions: const [AppVisualTokens.light],
                ),
                home: SaTheme(
                  data: SaTokens.light,
                  child: AppTheme(
                    data: systemCjkLightDesktopTheme,
                    child: Scaffold(
                      body: CenterStageHeader(
                        layout: ShellLayoutState(section: section),
                        conn: const HubConnectionState(),
                        gov: state,
                        insights: const InsightsState(),
                        board: const TicketBoardState(),
                        sizeClass: WindowSizeClass.expanded,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump();
        }

        // Before deferred slices hydrate: omit (0) on mcps/plugins/hooks and
        // show summary-backed cron & watch counts without flashing 0 enabled.
        await pumpHeader(NavSection.mcps, unloadedState);
        expect(find.text('设置 · MCP 工具'), findsOneWidget);
        expect(find.text('设置 · MCP 工具 (0)'), findsNothing);

        await pumpHeader(NavSection.plugins, unloadedState);
        expect(find.text('设置 · 插件'), findsOneWidget);
        expect(find.text('设置 · 插件 (0)'), findsNothing);

        await pumpHeader(NavSection.hooks, unloadedState);
        expect(find.text('设置 · 生命周期钩子'), findsOneWidget);
        expect(find.text('设置 · 生命周期钩子 (0)'), findsNothing);

        await pumpHeader(NavSection.cron, unloadedState);
        expect(find.text('2 个定时任务 · 1 个监听'), findsOneWidget);

        // Once deferred slices load: show accurate counts everywhere.
        await pumpHeader(NavSection.mcps, loadedState);
        expect(find.text('设置 · MCP 工具 (1)'), findsOneWidget);

        await pumpHeader(NavSection.plugins, loadedState);
        expect(find.text('设置 · 插件 (1)'), findsOneWidget);

        await pumpHeader(NavSection.hooks, loadedState);
        expect(find.text('设置 · 生命周期钩子 (1)'), findsOneWidget);

        await pumpHeader(NavSection.cron, loadedState);
        expect(find.text('2 个定时任务 · 1 启用 · 1 个监听'), findsOneWidget);

        // After reconnect updates summaryCronCount while cronJobs is still
        // stale (length 2 != effectiveCronCount 1), omit the enabled count so
        // it cannot briefly exceed the total.
        const staleReconnectState = GovernanceState(
          cronJobsSlice: AsyncDataSlice<List<CronJobView>>(
            data: [
              CronJobView(
                job: 'nightly',
                cron: '0 2 * * *',
                prompt: 'Audit',
                enabled: true,
              ),
              CronJobView(
                job: 'hourly',
                cron: '0 * * * *',
                prompt: 'Check',
                enabled: true,
              ),
            ],
            hasLoaded: true,
          ),
          summaryCronCount: 1,
          summaryActiveWatchCount: 1,
          hasLoaded: true,
        );
        await pumpHeader(NavSection.cron, staleReconnectState);
        expect(find.text('1 个定时任务 · 1 个监听'), findsOneWidget);
        expect(find.text('1 个定时任务 · 2 启用 · 1 个监听'), findsNothing);

        await tester.pumpWidget(const SizedBox.shrink());
        unawaited(layoutCubit.close());
        unawaited(gov.close());
        unawaited(conn.close());
        await tester.pump();
      },
    );

    testWidgets(
      'GovernanceSliceActivationMixin transfers slice refcounts cleanly when ancestor GovernanceBloc is replaced',
      (tester) async {
        final transportA = _seededTransport();
        final connA = _buildConn(transportA);
        final govA = GovernanceBloc(
          connection: connA,
          remoteChangeDebounce: const Duration(milliseconds: 20),
        );

        final transportB = _seededTransport();
        final connB = _buildConn(transportB);
        final govB = GovernanceBloc(
          connection: connB,
          remoteChangeDebounce: const Duration(milliseconds: 20),
        );

        connA.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:4318',
            token: 'tok-a',
          ),
        );
        connB.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:4319',
            token: 'tok-b',
          ),
        );
        await _until(govA, (s) => s.hasLoaded);
        await _until(govB, (s) => s.hasLoaded);
        transportA.calls.clear();
        transportB.calls.clear();

        final sc = ScrollController();

        Future<void> mountWith(ConnectionBloc conn, GovernanceBloc gov) async {
          await tester.pumpWidget(
            _wrapWithTheme(
              govBloc: gov,
              connBloc: conn,
              child: HooksStage(
                conn: conn.state,
                gov: gov.state,
                scrollController: sc,
              ),
            ),
          );
          await tester.pump();
        }

        // 1. Mount under govA -> hydrates govA's hooks + hookRuns.
        await mountWith(connA, govA);
        await _until(govA, (s) => s.hooksSlice.hasLoaded);
        expect(transportA.calls, containsAll(['hooks', 'hooks/runs']));
        expect(transportB.calls, isEmpty);

        // 2. Replace ancestor GovernanceBloc with govB -> govA must be
        // deactivated and govB must be activated.
        transportA.calls.clear();
        transportB.calls.clear();
        await mountWith(connB, govB);
        await _until(govB, (s) => s.hooksSlice.hasLoaded);
        expect(transportB.calls, containsAll(['hooks', 'hooks/runs']));

        // Remote hooks change on govA must NOT refetch hooks (proves govA's
        // refcount returned to 0 with no leak).
        transportA.calls.clear();
        transportA.emitHubChange('hooks');
        await tester.pump(const Duration(milliseconds: 100));
        expect(_govRpcCalls(transportA), isEmpty);

        // Remote hooks change on govB MUST refetch hooks (govB is active).
        transportB.calls.clear();
        transportB.emitHubChange('hooks');
        await tester.pump(const Duration(milliseconds: 100));
        expect(transportB.calls, contains('hooks'));

        // 3. Unmount -> govB must be deactivated.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        transportB.calls.clear();
        transportB.emitHubChange('hooks');
        await tester.pump(const Duration(milliseconds: 100));
        expect(_govRpcCalls(transportB), isEmpty);

        // 4. In-place BlocProvider.value swap above a const subtree (no
        // didUpdateWidget on HooksStage) must still trigger
        // didChangeDependencies via Inherited dependency and transfer refcounts.
        transportA.calls.clear();
        transportB.calls.clear();
        const constHost = _ConstHooksStageHost();
        Future<void> mountConstWith(
          ConnectionBloc conn,
          GovernanceBloc gov,
        ) async {
          await tester.pumpWidget(
            _wrapWithTheme(govBloc: gov, connBloc: conn, child: constHost),
          );
          await tester.pump();
        }

        await mountConstWith(connA, govA);
        await _until(govA, (s) => s.hooksSlice.hasLoaded);
        transportA.calls.clear();
        transportB.calls.clear();

        await mountConstWith(connB, govB);
        await tester.pump(const Duration(milliseconds: 100));

        // govA must be deactivated even though HooksStage never got didUpdateWidget.
        transportA.calls.clear();
        transportA.emitHubChange('hooks');
        await tester.pump(const Duration(milliseconds: 100));
        expect(_govRpcCalls(transportA), isEmpty);

        // govB must be active and refetch on remote hooks change.
        transportB.calls.clear();
        transportB.emitHubChange('hooks');
        await tester.pump(const Duration(milliseconds: 100));
        expect(transportB.calls, contains('hooks'));

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        sc.dispose();
        unawaited(govA.close());
        unawaited(connA.close());
        unawaited(govB.close());
        unawaited(connB.close());
        await tester.pump();
      },
    );

    testWidgets(
      'SuperAgentGuiApp SourceDisplayScope hydrates from summaryPluginSources and stays in sync after PluginsStage mutation',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _seededTransport();
        final conn = _buildConn(fake);
        final gov = GovernanceBloc(connection: conn);
        final layoutCubit = ShellLayoutCubit();

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:4318',
            token: 'tok',
          ),
        );
        await _until(gov, (s) => s.hasLoaded);

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn,
            governanceBloc: gov,
            layoutCubit: layoutCubit,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        // Initial load: SourceDisplayScope resolves plugin metadata from
        // summaryPluginSources with zero `integrations` RPC calls.
        expect(fake.calls.where((c) => c == 'integrations'), isEmpty);
        final initialCtx = tester.element(
          find.byKey(const Key('shell.centerStageHeader')),
        );
        final initialMeta = SourceDisplayScope.maybeOf(initialCtx)
            ?.resolve('lark');
        expect(initialMeta, isNotNull);
        expect(initialMeta!.label, '飞书');
        expect(initialMeta.avatar, '🐦');
        expect(initialMeta.accentColorHex, '#3370FF');

        // Navigate to PluginsStage -> activates & hydrates integrations slice.
        layoutCubit.selectSection(NavSection.plugins);
        await tester.pump();
        await _until(gov, (s) => s.integrationsSlice.hasLoaded);
        await tester.pump();
        expect(find.byType(PluginsStage), findsOneWidget);
        expect(fake.calls.where((c) => c == 'integrations'), hasLength(1));

        // Mutate the plugin's display metadata while PluginsStage is mounted.
        const updatedPlugin = IntegrationView(
          id: 'lark-bot',
          kind: 'plugin',
          name: 'Lark Bot',
          enabled: true,
          settings: {
            'display': {
              'label': '飞书告警',
              'avatar': '🛰️',
              'accentColor': '#00AA88',
            },
          },
          status: IntegrationRuntimeStatusView(
            state: 'connected',
            pluginMeta: PluginRuntimeMetaView(
              name: 'lark-cli',
              sourceName: 'lark',
              humanChannel: true,
              display: PluginDisplayMetaView(label: 'Lark', avatar: '🐦'),
            ),
          ),
        );
        gov.add(const GovernanceIntegrationSaved(integration: updatedPlugin));
        await _until(
          gov,
          (s) =>
              s.summaryPluginSources?.any(
                (p) => p.source == 'lark' && p.label == '飞书告警',
              ) ??
              false,
        );
        await tester.pump();

        // SourceDisplayScope reflects the updated metadata immediately.
        final updatedCtx = tester.element(find.byType(PluginsStage));
        final updatedMeta = SourceDisplayScope.maybeOf(updatedCtx)
            ?.resolve('lark');
        expect(updatedMeta, isNotNull);
        expect(updatedMeta!.label, '飞书告警');
        expect(updatedMeta.avatar, '🛰️');
        expect(updatedMeta.accentColorHex, '#00AA88');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 500));
        unawaited(layoutCubit.close());
        unawaited(gov.close());
        unawaited(conn.close());
        await tester.pump();
      },
    );
  });
}

class _ConstHooksStageHost extends StatefulWidget {
  const _ConstHooksStageHost();

  @override
  State<_ConstHooksStageHost> createState() => _ConstHooksStageHostState();
}

class _ConstHooksStageHostState extends State<_ConstHooksStageHost> {
  final ScrollController _scrollController = ScrollController();

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return HooksStage(
      conn: const HubConnectionState(),
      gov: const GovernanceState(),
      scrollController: _scrollController,
    );
  }
}
