import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/state/async_data_slice.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/async_state_widgets.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/observability_stage.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/context_snapshot_view.dart';

import 'support/fake_transport.dart';

class _ControlledSliceTransport extends FakeTransport {
  Future<({List<HookConfigView> hooks, bool configurable})> Function()? onHooks;
  Future<
    ({
      List<IntegrationView> integrations,
      List<IntegrationDriverView> drivers,
      List<InstalledPluginView> plugins,
      bool configurable,
    })
  >
  Function()?
  onIntegrations;
  Future<({List<CronJobView> jobs, bool configurable})> Function()? onCronJobs;
  Future<UsageSummaryView> Function()? onUsage;
  Future<SessionContextView> Function(String target)? onFetchContext;

  @override
  Future<({List<HookConfigView> hooks, bool configurable})> hooks({
    String? projectId,
    String? project,
  }) async {
    if (onHooks != null) return onHooks!();
    return super.hooks(projectId: projectId, project: project);
  }

  @override
  Future<
    ({
      List<IntegrationView> integrations,
      List<IntegrationDriverView> drivers,
      List<InstalledPluginView> plugins,
      bool configurable,
    })
  >
  integrations() async {
    if (onIntegrations != null) return onIntegrations!();
    return super.integrations();
  }

  @override
  Future<({List<CronJobView> jobs, bool configurable})> cronJobs() async {
    if (onCronJobs != null) return onCronJobs!();
    return super.cronJobs();
  }

  @override
  Future<UsageSummaryView> usage({String? ticketId}) async {
    if (onUsage != null) return onUsage!();
    return super.usage(ticketId: ticketId);
  }

  @override
  Future<SessionContextView> fetchContext({String target = 'main'}) async {
    if (onFetchContext != null) return onFetchContext!(target);
    return super.fetchContext(target: target);
  }
}

Future<S> _until<S>(BlocBase<S> bloc, bool Function(S state) predicate) {
  if (predicate(bloc.state)) return Future.value(bloc.state);
  return bloc.stream.firstWhere(predicate).timeout(const Duration(seconds: 5));
}

Widget _wrapThemed({required Widget child, bool dark = false}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: dark ? Brightness.dark : Brightness.light,
      extensions: [dark ? AppVisualTokens.dark : AppVisualTokens.light],
    ),
    builder: (context, content) => FTheme(
      data: dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme,
      child: ActionToastHost(child: content!),
    ),
    home: Scaffold(body: child),
  );
}

const _sampleHook = HookConfigView(
  id: 'hook-1',
  name: '构建后通知',
  enabled: true,
  scope: 'global',
  on: ['ticket.completed'],
  action: HookCommandActionView(command: 'echo ok'),
);

const _sampleMcp = IntegrationView(
  id: 'mcp-1',
  kind: 'mcp',
  name: 'GitHub MCP',
  enabled: true,
);

const _samplePlugin = IntegrationView(
  id: 'plugin-1',
  kind: 'plugin',
  name: 'Feishu 机器人',
  enabled: true,
);

const _sampleCron = CronJobView(
  job: 'nightly-audit',
  cron: '0 2 * * *',
  prompt: '巡检待办任务',
  enabled: true,
);

const _sampleUsage = UsageSummaryView(
  runs: 6,
  durationMs: 42000,
  inputTokens: 90000,
  outputTokens: 34500,
  costUsd: 0.42,
  tickets: [
    TicketUsageItem(
      ticketId: 't-42',
      title: '修复用量刷新横幅',
      runs: 4,
      durationMs: 28000,
      inputTokens: 60000,
      outputTokens: 22000,
      costUsd: 0.28,
    ),
  ],
);

const _sampleContext = SessionContextView(
  target: 'main',
  modelId: 'claude-sonnet-4-5',
  contextWindow: 200000,
  estimatedTokens: 32000,
  utilizationRatio: 0.16,
  stable: ContextZoneView(
    totalTokens: 12000,
    sections: [
      ContextSectionView(
        id: 'sys',
        label: 'System Prompt',
        tokens: 12000,
        text: 'You are SuperAgent.',
      ),
    ],
  ),
  adaptive: ContextZoneView(
    totalTokens: 20000,
    sections: [
      ContextSectionView(
        id: 'hist',
        label: 'Recent Turns',
        tokens: 20000,
        text: 'Recent conversation summary.',
      ),
    ],
  ),
);

void main() {
  group('AsyncDataSlice<T> unit tests', () {
    test('initial state has default flags and no error', () {
      const slice = AsyncDataSlice<List<String>>(data: []);
      expect(slice.data, isEmpty);
      expect(slice.isLoading, isFalse);
      expect(slice.hasLoaded, isFalse);
      expect(slice.error, isNull);
      expect(slice.hasError, isFalse);
    });

    test(
      'loading() sets isLoading, clears error, and preserves data & hasLoaded',
      () {
        final loaded = const AsyncDataSlice<List<String>>(data: [])
            .loaded(['a']);
        final failed = loaded.failed('network timeout');
        final reloading = failed.loading();

        expect(reloading.data, ['a']);
        expect(reloading.isLoading, isTrue);
        expect(reloading.hasLoaded, isTrue);
        expect(reloading.error, isNull);
        expect(reloading.hasError, isFalse);
      },
    );

    test(
      'loaded() updates data, sets hasLoaded, clears isLoading and error',
      () {
        final initial = const AsyncDataSlice<int>(data: 0).loading();
        final done = initial.loaded(42);

        expect(done.data, 42);
        expect(done.isLoading, isFalse);
        expect(done.hasLoaded, isTrue);
        expect(done.error, isNull);
      },
    );

    test(
      'failed() records error while preserving empty and stale data semantics',
      () {
        final emptyFailed = const AsyncDataSlice<List<String>>(data: [])
            .loading()
            .failed('500 internal');
        expect(emptyFailed.data, isEmpty);
        expect(emptyFailed.isLoading, isFalse);
        expect(emptyFailed.hasLoaded, isFalse);
        expect(emptyFailed.error, '500 internal');
        expect(emptyFailed.hasError, isTrue);

        final staleFailed = const AsyncDataSlice<List<String>>(data: [])
            .loaded(['cached'])
            .loading()
            .failed('503 unavailable');
        expect(staleFailed.data, ['cached']);
        expect(staleFailed.isLoading, isFalse);
        expect(staleFailed.hasLoaded, isTrue);
        expect(staleFailed.error, '503 unavailable');
        expect(staleFailed.hasError, isTrue);

        final cleared = staleFailed.clearError();
        expect(cleared.error, isNull);
        expect(cleared.data, ['cached']);
        expect(cleared.hasLoaded, isTrue);
      },
    );

    test('Equatable equality compares all fields', () {
      const a = AsyncDataSlice<int>(
        data: 1,
        isLoading: false,
        hasLoaded: true,
        error: 'err',
      );
      const b = AsyncDataSlice<int>(
        data: 1,
        isLoading: false,
        hasLoaded: true,
        error: 'err',
      );
      const c = AsyncDataSlice<int>(
        data: 1,
        isLoading: false,
        hasLoaded: true,
        error: 'other',
      );
      expect(a, equals(b));
      expect(a, isNot(equals(c)));
    });
  });

  group('GovernanceBloc & Governance stages AsyncDataSlice', () {
    test('isolates domain failures during _loadAll and preserves 404/501 feature detection', () async {
      final transport = _ControlledSliceTransport()
        ..onHooks = () async {
          throw const SuperAgentApiException(500, 'hooks boom');
        }
        ..onIntegrations = () async {
          return (
            integrations: const [_sampleMcp, _samplePlugin],
            drivers: const <IntegrationDriverView>[],
            plugins: const <InstalledPluginView>[],
            configurable: true,
          );
        }
        ..onCronJobs = () async {
          throw const SuperAgentApiException(501, 'not implemented');
        };

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final gov = GovernanceBloc(connection: conn);
      addTearDown(() async {
        await gov.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:7788',
          token: 'tok-alice',
        ),
      );
      final state = await _until(gov, (s) => s.hasLoaded && !s.isLoading);

      // Hooks failed with 500 -> recorded on hooksSlice without blocking others.
      expect(state.hooksSlice.hasError, isTrue);
      expect(state.hooksSlice.error, contains('hooks boom'));
      expect(state.hooksSlice.hasLoaded, isFalse);
      expect(state.hooksSupported, isTrue);

      // Integrations succeeded independently.
      expect(state.integrationsSlice.hasError, isFalse);
      expect(state.integrationsSlice.hasLoaded, isTrue);
      expect(state.integrations.length, 2);

      // Cron 501 degrades gracefully to loaded empty without error.
      expect(state.cronJobsSlice.hasError, isFalse);
      expect(state.cronJobsSlice.hasLoaded, isTrue);
      expect(state.cronJobs, isEmpty);
    });

    test(
      'hooks 404 sets hooksSupported false and keeps hooksSlice error-free',
      () async {
        final transport = _ControlledSliceTransport()
          ..onHooks = () async {
            throw const SuperAgentApiException(404, 'not found');
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() async {
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        final state = await _until(gov, (s) => s.hasLoaded && !s.isLoading);

        expect(state.hooksSupported, isFalse);
        expect(state.hooksSlice.hasError, isFalse);
        expect(state.hooksSlice.hasLoaded, isTrue);
        expect(state.hooks, isEmpty);
      },
    );

    testWidgets(
      'HooksStage renders AsyncErrorCard on initial failure, stale warning on refresh failure, and recovers on retry',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        var failHooks = true;
        final transport = _ControlledSliceTransport()
          ..onHooks = () async {
            if (failHooks) {
              throw const SuperAgentApiException(500, 'hooks unavailable');
            }
            return (hooks: const [_sampleHook], configurable: true);
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        final scroll = ScrollController();
        addTearDown(() async {
          scroll.dispose();
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(gov, (s) => s.hasLoaded && !s.isLoading);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapThemed(
              child: BlocBuilder<GovernanceBloc, GovernanceState>(
                builder: (context, state) => HooksStage(
                  conn: conn.state,
                  gov: state,
                  scrollController: scroll,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Initial failure -> stacked AsyncErrorCard, not empty state.
        expect(find.byKey(const Key('shell.hooks.loadError')), findsOneWidget);
        expect(find.byKey(const Key('shell.hooks.empty')), findsNothing);
        expect(find.text('暂未配置钩子'), findsNothing);

        // 2. Tap retry -> recovers hook card.
        failHooks = false;
        await tester.tap(find.byKey(const Key('shell.hooks.retry')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.hooks.loadError')), findsNothing);
        expect(
          find.byKey(const Key('shell.hooks.card.hook-1')),
          findsOneWidget,
        );

        // 3. Refresh failure over cached hooks -> keeps hook card + shows warning banner.
        failHooks = true;
        gov.add(const GovernanceHooksReloadRequested());
        await _until(gov, (s) => s.hooksSlice.hasError);
        await tester.pumpAndSettle();

        final staleBannerFinder = find.byKey(
          const Key('shell.hooks.staleError'),
        );
        expect(staleBannerFinder, findsOneWidget);
        final banner = tester.widget<AsyncErrorCard>(staleBannerFinder);
        expect(banner.tone, AsyncCardTone.warning);
        expect(banner.inlineAction, isTrue);
        expect(
          find.byKey(const Key('shell.hooks.card.hook-1')),
          findsOneWidget,
        );

        // 4. Retry from warning banner -> clears banner and keeps hook card.
        failHooks = false;
        await tester.tap(find.byKey(const Key('shell.hooks.retry')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.hooks.staleError')), findsNothing);
        expect(
          find.byKey(const Key('shell.hooks.card.hook-1')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'McpStage & PluginsStage render AsyncErrorCard on initial failure, stale warning on refresh failure, and recover on retry',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        var failIntegrations = true;
        final transport = _ControlledSliceTransport()
          ..onIntegrations = () async {
            if (failIntegrations) {
              throw const SuperAgentApiException(
                502,
                'integrations gateway error',
              );
            }
            return (
              integrations: const [_sampleMcp, _samplePlugin],
              drivers: const <IntegrationDriverView>[],
              plugins: const <InstalledPluginView>[],
              configurable: true,
            );
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        final scroll = ScrollController();
        addTearDown(() async {
          scroll.dispose();
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(gov, (s) => s.hasLoaded && !s.isLoading);

        // Verify McpStage initial error -> retry recovery -> stale warning.
        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapThemed(
              child: BlocBuilder<GovernanceBloc, GovernanceState>(
                builder: (context, state) => McpStage(
                  conn: conn.state,
                  gov: state,
                  scrollController: scroll,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.mcps.loadError')), findsOneWidget);
        expect(find.byKey(const Key('shell.mcps.empty')), findsNothing);

        failIntegrations = false;
        await tester.tap(find.byKey(const Key('shell.mcps.retry')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.mcps.loadError')), findsNothing);
        expect(find.text('GitHub MCP'), findsOneWidget);

        failIntegrations = true;
        gov.add(const GovernanceIntegrationsReloadRequested());
        await _until(gov, (s) => s.integrationsSlice.hasError);
        await tester.pumpAndSettle();

        final mcpBanner = tester.widget<AsyncErrorCard>(
          find.byKey(const Key('shell.mcps.staleError')),
        );
        expect(mcpBanner.tone, AsyncCardTone.warning);
        expect(mcpBanner.inlineAction, isTrue);
        expect(find.text('GitHub MCP'), findsOneWidget);

        // Verify PluginsStage reflects the same slice with plugin-specific keys and recovers on retry.
        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapThemed(
              child: BlocBuilder<GovernanceBloc, GovernanceState>(
                builder: (context, state) => PluginsStage(
                  conn: conn.state,
                  gov: state,
                  scrollController: scroll,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final pluginBanner = tester.widget<AsyncErrorCard>(
          find.byKey(const Key('shell.plugins.staleError')),
        );
        expect(pluginBanner.tone, AsyncCardTone.warning);
        expect(pluginBanner.inlineAction, isTrue);
        expect(find.text('Feishu 机器人'), findsOneWidget);

        failIntegrations = false;
        await tester.tap(find.byKey(const Key('shell.plugins.retry')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.plugins.staleError')), findsNothing);
        expect(find.text('Feishu 机器人'), findsOneWidget);
      },
    );

    testWidgets(
      'CronStage renders AsyncErrorCard on initial failure, stale warning on refresh failure, and recovers on retry',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        var failCron = true;
        final transport = _ControlledSliceTransport()
          ..onCronJobs = () async {
            if (failCron) {
              throw const SuperAgentApiException(500, 'cron scheduler offline');
            }
            return (jobs: const [_sampleCron], configurable: true);
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        final scroll = ScrollController();
        addTearDown(() async {
          scroll.dispose();
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(gov, (s) => s.hasLoaded && !s.isLoading);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapThemed(
              child: BlocBuilder<GovernanceBloc, GovernanceState>(
                builder: (context, state) => CronStage(
                  conn: conn.state,
                  gov: state,
                  scrollController: scroll,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.cron.loadError')), findsOneWidget);
        expect(find.byKey(const Key('shell.cron.empty')), findsNothing);

        failCron = false;
        await tester.tap(find.byKey(const Key('shell.cron.retry')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.cron.loadError')), findsNothing);
        expect(find.text('nightly-audit'), findsOneWidget);

        failCron = true;
        gov.add(const GovernanceCronReloadRequested());
        await _until(gov, (s) => s.cronJobsSlice.hasError);
        await tester.pumpAndSettle();

        final cronBanner = tester.widget<AsyncErrorCard>(
          find.byKey(const Key('shell.cron.staleError')),
        );
        expect(cronBanner.tone, AsyncCardTone.warning);
        expect(cronBanner.inlineAction, isTrue);
        expect(find.text('nightly-audit'), findsOneWidget);

        failCron = false;
        await tester.tap(find.byKey(const Key('shell.cron.retry')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.cron.staleError')), findsNothing);
        expect(find.text('nightly-audit'), findsOneWidget);
      },
    );
  });

  group('InsightsBloc & ObservabilityStage Overview usageSlice', () {
    testWidgets(
      'initial usage failure renders AsyncErrorCard instead of zeroed KPIs; stale refresh failure keeps KPIs + warning banner and recovers on retry',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        var failUsage = true;
        final transport = _ControlledSliceTransport()
          ..onUsage = () async {
            if (failUsage) {
              throw const SuperAgentApiException(
                503,
                'metrics backend timeout',
              );
            }
            return _sampleUsage;
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final insights = InsightsBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final scroll = ScrollController();
        addTearDown(() async {
          scroll.dispose();
          await board.close();
          await insights.close();
          await conn.close();
        });

        insights.add(
          const InsightsObservabilityTabActivated(ObservabilitySubTab.overview),
        );
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(
          insights,
          (s) => s.usageSlice.hasError && !s.usageSlice.isLoading,
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: insights),
              BlocProvider.value(value: board),
            ],
            child: _wrapThemed(
              child: BlocBuilder<InsightsBloc, InsightsState>(
                builder: (context, state) => ObservabilityStage(
                  conn: conn.state,
                  insights: state,
                  scrollController: scroll,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Initial failure -> stacked AsyncErrorCard, not zeroed KPI cards.
        expect(
          find.byKey(const Key('shell.observability.usageError')),
          findsOneWidget,
        );
        expect(find.text('输入 / 输出 Token'), findsNothing);

        // 2. Tap retry -> loads KPI cards and recent ticket usage row.
        failUsage = false;
        await tester.tap(
          find.byKey(const Key('shell.observability.usageRetry')),
        );
        await _until(
          insights,
          (s) => s.usageSlice.hasLoaded && !s.usageSlice.isLoading,
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.usageError')),
          findsNothing,
        );
        expect(find.text('输入 / 输出 Token'), findsOneWidget);
        expect(find.text('修复用量刷新横幅 (t-42)'), findsOneWidget);

        // 3. Refresh failure over cached usage -> keeps KPI cards + shows inline warning banner.
        failUsage = true;
        insights.add(const InsightsUsageReloadRequested());
        await _until(insights, (s) => s.usageSlice.hasError);
        await tester.pumpAndSettle();

        final staleBannerFinder = find.byKey(
          const Key('shell.observability.usageStaleError'),
        );
        expect(staleBannerFinder, findsOneWidget);
        final banner = tester.widget<AsyncErrorCard>(staleBannerFinder);
        expect(banner.tone, AsyncCardTone.warning);
        expect(banner.inlineAction, isTrue);
        expect(find.text('输入 / 输出 Token'), findsOneWidget);
        expect(find.text('修复用量刷新横幅 (t-42)'), findsOneWidget);

        // 4. Retry from warning banner -> clears banner and keeps KPI cards.
        failUsage = false;
        await tester.tap(
          find.byKey(const Key('shell.observability.usageRetry')),
        );
        await _until(
          insights,
          (s) => !s.usageSlice.hasError && !s.usageSlice.isLoading,
        );
        await tester.pumpAndSettle();

        expect(staleBannerFinder, findsNothing);
        expect(find.text('输入 / 输出 Token'), findsOneWidget);
      },
    );
  });

  group('TicketDetailBloc & ContextSnapshotView contextSnapshotSlice', () {
    testWidgets(
      'initial fetch failure renders AsyncErrorCard instead of idle prompt; refresh failure over cached snapshot shows warning banner and recovers on retry',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);

        var failContext = true;
        final transport = _ControlledSliceTransport()
          ..onFetchContext = (target) async {
            if (failContext) {
              throw const SuperAgentApiException(
                500,
                'context snapshot failed',
              );
            }
            return _sampleContext;
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        addTearDown(() async {
          await detail.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(conn, (s) => s.phase == HubConnectionPhase.connected);

        detail.add(const TicketContextRequested(target: 'main'));
        await _until(
          detail,
          (s) => s.contextSnapshotSlice.hasError && !s.loadingContext,
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: detail),
            ],
            child: _wrapThemed(
              child: BlocBuilder<TicketDetailBloc, TicketDetailState>(
                builder: (context, state) => ContextSnapshotView(
                  selectedTicket: null,
                  contextSnapshotSlice: state.contextSnapshotSlice,
                  contextTarget: state.contextTarget,
                  compactingContext: state.compactingContext,
                  isAdmin: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Initial failure -> stacked AsyncErrorCard, not idle prompt.
        expect(
          find.byKey(const Key('shell.inspector.contextErrorBanner')),
          findsOneWidget,
        );
        expect(find.text('点击右上角刷新按钮加载当前会话上下文分段与 Token 水位。'), findsNothing);

        // 2. Tap retry -> loads snapshot.
        failContext = false;
        await tester.tap(
          find.byKey(const Key('shell.inspector.contextErrorRetry')),
        );
        await _until(
          detail,
          (s) => s.contextSnapshotSlice.hasLoaded && !s.loadingContext,
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.inspector.contextErrorBanner')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.inspector.contextTokenBar')),
          findsOneWidget,
        );
        expect(find.text('Stable · 缓存前缀'), findsOneWidget);

        // 3. Refresh failure over cached snapshot -> keeps snapshot + shows warning banner.
        failContext = true;
        detail.add(const TicketContextRequested(target: 'main'));
        await _until(
          detail,
          (s) => s.contextSnapshotSlice.hasError && !s.loadingContext,
        );
        await tester.pumpAndSettle();

        final staleBannerFinder = find.byKey(
          const Key('shell.inspector.contextStaleError'),
        );
        expect(staleBannerFinder, findsOneWidget);
        final banner = tester.widget<AsyncErrorCard>(staleBannerFinder);
        expect(banner.tone, AsyncCardTone.warning);
        expect(banner.inlineAction, isTrue);
        expect(
          find.byKey(const Key('shell.inspector.contextTokenBar')),
          findsOneWidget,
        );
        expect(find.text('Stable · 缓存前缀'), findsOneWidget);

        // 4. Retry from warning banner -> recovers and dismisses banner.
        failContext = false;
        await tester.tap(
          find.byKey(const Key('shell.inspector.contextErrorRetry')),
        );
        await _until(
          detail,
          (s) => !s.contextSnapshotSlice.hasError && !s.loadingContext,
        );
        await tester.pumpAndSettle();

        expect(staleBannerFinder, findsNothing);
        expect(
          find.byKey(const Key('shell.inspector.contextTokenBar')),
          findsOneWidget,
        );
      },
    );
  });
}
