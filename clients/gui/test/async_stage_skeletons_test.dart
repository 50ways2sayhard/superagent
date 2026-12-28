import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/async_state_widgets.dart';
import 'package:superagent_gui/core/widgets/motion_preferences.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/governance/ui/stages/skills_stage.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/observability_stage.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

class _ControlledInsightsTransport extends FakeTransport {
  Future<List<DecisionLogEntryView>> Function()? onDecisionLog;
  Future<DebugDoctorView> Function()? onDebugDoctor;

  @override
  Future<List<DecisionLogEntryView>> decisionLog({
    String? scope,
    String? topic,
  }) async {
    if (onDecisionLog != null) return onDecisionLog!();
    return super.decisionLog(scope: scope, topic: topic);
  }

  @override
  Future<DebugDoctorView> debugDoctor() async {
    if (onDebugDoctor != null) return onDebugDoctor!();
    return super.debugDoctor();
  }
}

Future<S> _until<S>(BlocBase<S> bloc, bool Function(S state) predicate) {
  if (predicate(bloc.state)) return Future.value(bloc.state);
  return bloc.stream.firstWhere(predicate).timeout(const Duration(seconds: 5));
}

Widget _wrapThemed({
  required Widget child,
  bool dark = false,
  bool disableAnimations = false,
}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: dark ? Brightness.dark : Brightness.light,
      extensions: [dark ? AppVisualTokens.dark : AppVisualTokens.light],
    ),
    builder: (context, content) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(disableAnimations: disableAnimations),
      child: FTheme(
        data: dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme,
        child: ActionToastHost(child: content!),
      ),
    ),
    home: Scaffold(body: child),
  );
}

const _adminConn = HubConnectionState(
  phase: HubConnectionPhase.connected,
  hubUrl: 'http://localhost:7788',
  token: 'tok-alice',
  user: HubUser(login: 'alice', admin: true),
  hubStatus: HubStatus(code: 0, items: []),
  hubReachable: true,
);

void main() {
  group('InsightsBloc hasLoaded lifecycle', () {
    test(
      'defaults to false, flips to true after sync, and resets on disconnect',
      () async {
        final transport = _ControlledInsightsTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final insights = InsightsBloc(connection: conn);
        addTearDown(() async {
          await insights.close();
          await conn.close();
        });

        expect(insights.state.hasLoaded, isFalse);

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        final loaded = await _until(
          insights,
          (s) => s.hasLoaded && !s.isLoading,
        );
        expect(loaded.hasLoaded, isTrue);

        conn.add(const ConnectionDisconnected());
        final reset = await _until(insights, (s) => !s.hasLoaded);
        expect(reset.hasLoaded, isFalse);
        expect(reset.isLoading, isFalse);
      },
    );

    test('keeps hasLoaded false when initial sync fails and flips to true after retry succeeds', () async {
      var shouldFail = true;
      final transport = _ControlledInsightsTransport()
        ..onDecisionLog = () async {
          if (shouldFail) {
            throw const SuperAgentApiException(503, 'hub unavailable');
          }
          return const [];
        };
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final insights = InsightsBloc(connection: conn);
      addTearDown(() async {
        await insights.close();
        await conn.close();
      });

      final loadingStarted = _until(insights, (s) => s.isLoading);
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:7788',
          token: 'tok-alice',
        ),
      );
      await loadingStarted;
      final failed = await _until(insights, (s) => !s.isLoading);
      expect(failed.hasLoaded, isFalse);
      expect(failed.isLoading, isFalse);

      // Retry after initial failure: should flip to hasLoaded: true on success.
      shouldFail = false;
      conn.add(const ConnectionRefreshed());
      final recovered = await _until(
        insights,
        (s) => s.hasLoaded && !s.isLoading,
      );
      expect(recovered.hasLoaded, isTrue);
      expect(recovered.isLoading, isFalse);
    });
  });

  group('Shared skeleton primitives & reduced motion', () {
    testWidgets(
      'AsyncListSection switches between skeleton, empty, and preserved data without pumpAndSettle timeout under reduced motion',
      (tester) async {
        debugAllowRepeatingMotionInTests = true;
        addTearDown(() => debugAllowRepeatingMotionInTests = false);

        Widget buildSubject({
          required bool isLoading,
          required bool isEmpty,
          bool dark = false,
        }) {
          return _wrapThemed(
            dark: dark,
            disableAnimations: true,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const KpiValueSkeleton(key: Key('test.kpiSkeleton')),
                const SizedBox(height: 12),
                AsyncListSection(
                  isLoading: isLoading,
                  isEmpty: isEmpty,
                  skeletonKey: const Key('test.listSkeleton'),
                  emptyBuilder: (_) =>
                      const Text('Empty state', key: Key('test.empty')),
                  contentBuilder: (_) =>
                      const Text('Loaded row', key: Key('test.content')),
                ),
              ],
            ),
          );
        }

        // Initial loading (empty + loading -> skeleton, no empty text)
        await tester.pumpWidget(buildSubject(isLoading: true, isEmpty: true));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('test.kpiSkeleton')), findsOneWidget);
        expect(find.byKey(const Key('test.listSkeleton')), findsOneWidget);
        expect(find.byKey(const Key('test.empty')), findsNothing);
        expect(find.byKey(const Key('test.content')), findsNothing);

        // Loaded empty (empty + not loading -> empty state)
        await tester.pumpWidget(
          buildSubject(isLoading: false, isEmpty: true, dark: true),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('test.listSkeleton')), findsNothing);
        expect(find.byKey(const Key('test.empty')), findsOneWidget);

        // Background refresh with existing data preserves content
        await tester.pumpWidget(buildSubject(isLoading: true, isEmpty: false));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('test.listSkeleton')), findsNothing);
        expect(find.byKey(const Key('test.empty')), findsNothing);
        expect(find.byKey(const Key('test.content')), findsOneWidget);
      },
    );

    testWidgets(
      'StageListSkeleton renders without overflow in ultra-narrow containers',
      (tester) async {
        await tester.pumpWidget(
          _wrapThemed(
            child: const SingleChildScrollView(
              child: SizedBox(
                width: 120,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    StageListSkeleton(
                      key: Key('test.narrowNormal'),
                      itemCount: 2,
                      dense: false,
                    ),
                    SizedBox(height: 12),
                    StageListSkeleton(
                      key: Key('test.narrowDense'),
                      itemCount: 2,
                      dense: true,
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('test.narrowNormal')), findsOneWidget);
        expect(find.byKey(const Key('test.narrowDense')), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Governance stages loading skeletons', () {
    late ConnectionBloc conn;
    late GovernanceBloc govBloc;
    late ScrollController scrollController;

    setUp(() {
      conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      govBloc = GovernanceBloc(connection: conn);
      scrollController = ScrollController();
    });

    tearDown(() async {
      scrollController.dispose();
      await govBloc.close();
      await conn.close();
    });

    Widget wrapGovernance(Widget stage) {
      return MultiBlocProvider(
        providers: [
          BlocProvider.value(value: conn),
          BlocProvider.value(value: govBloc),
        ],
        child: _wrapThemed(child: stage),
      );
    }

    testWidgets(
      'HooksStage shows skeleton while loading, empty card when loaded empty, and preserves data on refresh',
      (tester) async {
        await tester.pumpWidget(
          wrapGovernance(
            HooksStage(
              conn: _adminConn,
              gov: const GovernanceState(isLoading: true),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.hooks.loading')), findsOneWidget);
        expect(find.byKey(const Key('shell.hooks.empty')), findsNothing);
        expect(find.text('暂未配置 Hook'), findsNothing);

        await tester.pumpWidget(
          wrapGovernance(
            HooksStage(
              conn: _adminConn,
              gov: const GovernanceState(isLoading: false, hasLoaded: true),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.hooks.loading')), findsNothing);
        expect(find.byKey(const Key('shell.hooks.empty')), findsOneWidget);
        expect(find.text('暂未配置 Hook'), findsOneWidget);

        await tester.pumpWidget(
          wrapGovernance(
            HooksStage(
              conn: _adminConn,
              gov: const GovernanceState(
                isLoading: true,
                hasLoaded: true,
                hooks: [
                  HookConfigView(
                    id: 'h1',
                    name: '清理脚本',
                    enabled: true,
                    scope: 'global',
                    on: ['plan.completed'],
                    action: HookCommandActionView(command: './clean.sh'),
                  ),
                ],
              ),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.hooks.loading')), findsNothing);
        expect(find.byKey(const Key('shell.hooks.card.h1')), findsOneWidget);
      },
    );

    testWidgets(
      'CronStage shows skeleton while loading, empty text when loaded empty, and preserves jobs on refresh',
      (tester) async {
        await tester.pumpWidget(
          wrapGovernance(
            CronStage(
              conn: _adminConn,
              gov: const GovernanceState(isLoading: true),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.cron.loading')), findsOneWidget);
        expect(find.textContaining('暂无定时任务'), findsNothing);

        await tester.pumpWidget(
          wrapGovernance(
            CronStage(
              conn: _adminConn,
              gov: const GovernanceState(isLoading: false, hasLoaded: true),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.cron.loading')), findsNothing);
        expect(find.textContaining('暂无定时任务'), findsOneWidget);

        await tester.pumpWidget(
          wrapGovernance(
            CronStage(
              conn: _adminConn,
              gov: const GovernanceState(
                isLoading: true,
                hasLoaded: true,
                cronJobs: [
                  CronJobView(
                    job: 'nightly-sync',
                    cron: '0 2 * * *',
                    prompt: 'Run nightly sync',
                  ),
                ],
              ),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.cron.loading')), findsNothing);
        expect(
          find.byKey(const Key('shell.cron.item.nightly-sync')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'McpStage shows skeleton while loading, empty card when loaded empty, and preserves servers on refresh',
      (tester) async {
        await tester.pumpWidget(
          wrapGovernance(
            McpStage(
              conn: _adminConn,
              gov: const GovernanceState(isLoading: true),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.mcps.loading')), findsOneWidget);
        expect(find.text('暂无 MCP 服务'), findsNothing);

        await tester.pumpWidget(
          wrapGovernance(
            McpStage(
              conn: _adminConn,
              gov: const GovernanceState(isLoading: false, hasLoaded: true),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.mcps.loading')), findsNothing);
        expect(find.text('暂无 MCP 服务'), findsOneWidget);

        await tester.pumpWidget(
          wrapGovernance(
            McpStage(
              conn: _adminConn,
              gov: const GovernanceState(
                isLoading: true,
                hasLoaded: true,
                integrations: [
                  IntegrationView(
                    id: 'mcp-1',
                    kind: 'mcp',
                    name: 'mcp-1',
                    enabled: true,
                  ),
                ],
              ),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.mcps.loading')), findsNothing);
        expect(find.text('暂无 MCP 服务'), findsNothing);
        expect(find.text('mcp-1'), findsOneWidget);
      },
    );

    testWidgets(
      'PluginsStage shows skeleton while loading, empty card when loaded empty, and preserves plugins on refresh',
      (tester) async {
        await tester.pumpWidget(
          wrapGovernance(
            PluginsStage(
              conn: _adminConn,
              gov: const GovernanceState(isLoading: true),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.plugins.loading')), findsOneWidget);
        expect(find.text('暂无已安装插件'), findsNothing);

        await tester.pumpWidget(
          wrapGovernance(
            PluginsStage(
              conn: _adminConn,
              gov: const GovernanceState(isLoading: false, hasLoaded: true),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.plugins.loading')), findsNothing);
        expect(find.text('暂无已安装插件'), findsOneWidget);

        await tester.pumpWidget(
          wrapGovernance(
            PluginsStage(
              conn: _adminConn,
              gov: const GovernanceState(
                isLoading: true,
                hasLoaded: true,
                installedPlugins: [
                  InstalledPluginView(
                    id: 'github',
                    name: 'GitHub',
                    version: '1.0.0',
                    command: 'node',
                  ),
                ],
              ),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.plugins.loading')), findsNothing);
        expect(find.text('暂无已安装插件'), findsNothing);
        expect(find.text('GitHub'), findsOneWidget);
      },
    );

    testWidgets(
      'SkillsStage shows skeleton while loading, empty text when loaded empty, and preserves skills on refresh',
      (tester) async {
        await tester.pumpWidget(
          wrapGovernance(
            SkillsStage(
              conn: _adminConn,
              gov: const GovernanceState(isLoading: true),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.skills.loading')), findsOneWidget);
        expect(find.textContaining('当前未配置本地 Skills'), findsNothing);

        await tester.pumpWidget(
          wrapGovernance(
            SkillsStage(
              conn: _adminConn,
              gov: const GovernanceState(isLoading: false, hasLoaded: true),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.skills.loading')), findsNothing);
        expect(find.textContaining('当前未配置本地 Skills'), findsOneWidget);

        await tester.pumpWidget(
          wrapGovernance(
            SkillsStage(
              conn: _adminConn,
              gov: const GovernanceState(
                isLoading: true,
                hasLoaded: true,
                skills: [
                  LocalSkillSummaryView(
                    name: 'code-review',
                    version: '1.0.0',
                    description: 'Review helper',
                    files: ['SKILL.md'],
                  ),
                ],
              ),
              scrollController: scrollController,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.skills.loading')), findsNothing);
        expect(
          find.byKey(const Key('shell.skills.item.code-review')),
          findsOneWidget,
        );
      },
    );
  });

  group('ObservabilityStage KPI skeletons and _DoctorCard states', () {
    Widget wrapObservability({
      required ConnectionBloc conn,
      required TicketBoardCubit board,
      required TicketDetailBloc detail,
      required InsightsBloc insightsBloc,
      required ScrollController scrollController,
      required InsightsState state,
    }) {
      return MultiBlocProvider(
        providers: [
          BlocProvider.value(value: conn),
          BlocProvider.value(value: board),
          BlocProvider.value(value: detail),
          BlocProvider.value(value: insightsBloc),
        ],
        child: _wrapThemed(
          child: ObservabilityStage(
            conn: _adminConn,
            insights: state,
            scrollController: scrollController,
          ),
        ),
      );
    }

    testWidgets(
      'renders KPI skeletons before initial load, formatted values after load, and preserves values on background refresh',
      (tester) async {
        final transport = _ControlledInsightsTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final insightsBloc = InsightsBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await insightsBloc.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        // Initial load: isLoading: true, hasLoaded: false -> skeletons, no zeros
        await tester.pumpWidget(
          wrapObservability(
            conn: conn,
            board: board,
            detail: detail,
            insightsBloc: insightsBloc,
            scrollController: scrollController,
            state: const InsightsState(isLoading: true, hasLoaded: false),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.usageSummary')),
          findsOneWidget,
        );
        expect(find.byType(KpiValueSkeleton), findsNWidgets(4));
        expect(find.text('0 次'), findsNothing);
        expect(find.text('\$0.0000'), findsNothing);

        // Loaded state: formatted values visible, no skeletons
        const loadedUsage = UsageSummaryView(
          runs: 12,
          inputTokens: 4500,
          outputTokens: 1200,
          costUsd: 0.1234,
          durationMs: 42000,
        );
        await tester.pumpWidget(
          wrapObservability(
            conn: conn,
            board: board,
            detail: detail,
            insightsBloc: insightsBloc,
            scrollController: scrollController,
            state: const InsightsState(
              isLoading: false,
              hasLoaded: true,
              usage: loadedUsage,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(KpiValueSkeleton), findsNothing);
        expect(find.text('12 次'), findsOneWidget);
        expect(find.text('\$0.1234'), findsOneWidget);

        // Subsequent refresh (isLoading: true, hasLoaded: true) preserves totals
        await tester.pumpWidget(
          wrapObservability(
            conn: conn,
            board: board,
            detail: detail,
            insightsBloc: insightsBloc,
            scrollController: scrollController,
            state: const InsightsState(
              isLoading: true,
              hasLoaded: true,
              usage: loadedUsage,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(KpiValueSkeleton), findsNothing);
        expect(find.text('12 次'), findsOneWidget);
        expect(find.text('\$0.1234'), findsOneWidget);
      },
    );

    testWidgets(
      '_DoctorCard distinguishes loading, unavailable (muted circleDashed + refresh), ok (circleCheck), and failing (triangleAlert)',
      (tester) async {
        final transport = _ControlledInsightsTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final insightsBloc = InsightsBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await insightsBloc.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        final doctorCard = find.byKey(
          const Key('shell.observability.doctorCard'),
        );

        // 1. Loading state: neutral skeleton, no circleCheck
        await tester.pumpWidget(
          wrapObservability(
            conn: conn,
            board: board,
            detail: detail,
            insightsBloc: insightsBloc,
            scrollController: scrollController,
            state: const InsightsState(isLoading: true, hasLoaded: false),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.doctorCard.loading')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: doctorCard,
            matching: find.byIcon(FLucideIcons.circleCheck),
          ),
          findsNothing,
        );

        // 2. Unavailable state (doctor: null, isLoading: false): muted circleDashed, never circleCheck
        await tester.pumpWidget(
          wrapObservability(
            conn: conn,
            board: board,
            detail: detail,
            insightsBloc: insightsBloc,
            scrollController: scrollController,
            state: const InsightsState(
              isLoading: false,
              isDebugLoading: false,
              hasLoaded: true,
              debugDoctor: null,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.doctorCard.unavailable')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: doctorCard,
            matching: find.byIcon(FLucideIcons.circleDashed),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: doctorCard,
            matching: find.byIcon(FLucideIcons.circleCheck),
          ),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.observability.doctorRefresh')),
          findsOneWidget,
        );

        // 3. Loaded healthy state (ok: true): displays circleCheck
        await tester.pumpWidget(
          wrapObservability(
            conn: conn,
            board: board,
            detail: detail,
            insightsBloc: insightsBloc,
            scrollController: scrollController,
            state: const InsightsState(
              isLoading: false,
              hasLoaded: true,
              debugDoctor: DebugDoctorView(
                ok: true,
                code: 0,
                okCount: 5,
                warnCount: 0,
                failCount: 0,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: doctorCard,
            matching: find.byIcon(FLucideIcons.circleCheck),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: doctorCard,
            matching: find.byIcon(FLucideIcons.triangleAlert),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: doctorCard,
            matching: find.byIcon(FLucideIcons.circleDashed),
          ),
          findsNothing,
        );

        // 4. Loaded failing state (ok: false): displays triangleAlert
        await tester.pumpWidget(
          wrapObservability(
            conn: conn,
            board: board,
            detail: detail,
            insightsBloc: insightsBloc,
            scrollController: scrollController,
            state: const InsightsState(
              isLoading: false,
              hasLoaded: true,
              debugDoctor: DebugDoctorView(
                ok: false,
                code: 1,
                okCount: 4,
                warnCount: 0,
                failCount: 1,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.descendant(
            of: doctorCard,
            matching: find.byIcon(FLucideIcons.triangleAlert),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: doctorCard,
            matching: find.byIcon(FLucideIcons.circleCheck),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'tapping refresh on unavailable _DoctorCard dispatches InsightsDebugRefreshed and recovers',
      (tester) async {
        var doctorCalls = 0;
        final transport = _ControlledInsightsTransport()
          ..onDebugDoctor = () async {
            doctorCalls++;
            if (doctorCalls == 1) {
              throw const SuperAgentApiException(404, 'not ready');
            }
            return const DebugDoctorView(
              ok: true,
              code: 0,
              okCount: 3,
              warnCount: 0,
              failCount: 0,
            );
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final insightsBloc = InsightsBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await insightsBloc.close();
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
        await _until(insightsBloc, (s) => s.hasLoaded && !s.isLoading);
        expect(insightsBloc.state.debugDoctor, isNull);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: insightsBloc),
            ],
            child: _wrapThemed(
              child: BlocBuilder<InsightsBloc, InsightsState>(
                builder: (context, state) => ObservabilityStage(
                  conn: conn.state,
                  insights: state,
                  scrollController: scrollController,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.doctorRefresh')),
          findsOneWidget,
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.observability.doctorRefresh')),
        );
        await tester.tap(
          find.byKey(const Key('shell.observability.doctorRefresh')),
        );
        await tester.pumpAndSettle();

        expect(doctorCalls, 2);
        expect(insightsBloc.state.debugDoctor?.ok, isTrue);
        final doctorCard = find.byKey(
          const Key('shell.observability.doctorCard'),
        );
        expect(
          find.descendant(
            of: doctorCard,
            matching: find.byIcon(FLucideIcons.circleCheck),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '_DoctorCard loading skeleton renders without overflow in narrow containers',
      (tester) async {
        final transport = _ControlledInsightsTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final insightsBloc = InsightsBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await insightsBloc.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: insightsBloc),
            ],
            child: _wrapThemed(
              child: SizedBox(
                width: 280,
                child: ObservabilityStage(
                  conn: _adminConn,
                  insights: const InsightsState(
                    isLoading: true,
                    hasLoaded: false,
                  ),
                  scrollController: scrollController,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.observability.doctorCard.loading')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });
}
