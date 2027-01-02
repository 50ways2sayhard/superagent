import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/governance/ui/projects/projects_stage.dart';
import 'package:superagent_gui/features/governance/ui/roles/role_editor_card.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_detail_view.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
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
  fake.currentIntegrations = const [
    IntegrationView(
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
    IntegrationView(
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
  });
}
