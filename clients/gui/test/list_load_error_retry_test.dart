import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/async_state_widgets.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/decisions_stage.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plans_stage.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';

import 'support/fake_transport.dart';

class _ControlledListTransport extends FakeTransport {
  Future<MemoriesResponse> Function()? onMemories;
  Future<List<DecisionLogEntryView>> Function()? onDecisionLog;
  Future<UsageSummaryView> Function()? onUsage;
  Future<List<PlanSummary>> Function({bool includeArchived})? onPlans;

  @override
  Future<MemoriesResponse> memories({
    String? scopeKind,
    String? scopeId,
    String? horizon,
    String? trust,
    String? status,
    String? keyPrefix,
    String? query,
    bool pendingPromotionOnly = false,
    bool includeArchived = false,
    bool includeContent = true,
    int? limit,
  }) async {
    if (onMemories != null) return onMemories!();
    return super.memories(
      scopeKind: scopeKind,
      scopeId: scopeId,
      horizon: horizon,
      trust: trust,
      status: status,
      keyPrefix: keyPrefix,
      query: query,
      pendingPromotionOnly: pendingPromotionOnly,
      includeArchived: includeArchived,
      includeContent: includeContent,
      limit: limit,
    );
  }

  @override
  Future<List<DecisionLogEntryView>> decisionLog({
    String? scope,
    String? topic,
  }) async {
    if (onDecisionLog != null) return onDecisionLog!();
    return super.decisionLog(scope: scope, topic: topic);
  }

  @override
  Future<UsageSummaryView> usage({String? ticketId}) async {
    if (onUsage != null) return onUsage!();
    return super.usage(ticketId: ticketId);
  }

  @override
  Future<List<PlanSummary>> plans({
    String? project,
    String? status,
    bool includeArchived = false,
  }) async {
    if (onPlans != null) return onPlans!(includeArchived: includeArchived);
    return super.plans(
      project: project,
      status: status,
      includeArchived: includeArchived,
    );
  }
}

Future<S> _until<S>(
  StateStreamable<S> bloc,
  bool Function(S state) predicate,
) async {
  if (predicate(bloc.state)) return bloc.state;
  return bloc.stream.firstWhere(predicate).timeout(const Duration(seconds: 5));
}

Widget _wrapThemed({required Widget child, bool dark = false}) {
  return MaterialApp(
    theme: ThemeData(
      brightness: dark ? Brightness.dark : Brightness.light,
      extensions: [dark ? AppVisualTokens.dark : AppVisualTokens.light],
    ),
    builder: (context, content) => AppTheme(
      data: dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme,
      child: ActionToastHost(child: content!),
    ),
    home: Scaffold(body: child),
  );
}

MemoryEntryView _makeMemory({
  required int id,
  required String key,
  required String abstractText,
}) => MemoryEntryView(
  id: id,
  horizon: 'long',
  scopeKind: 'global',
  trust: 'confirmed',
  key: key,
  abstractText: abstractText,
);

DecisionLogEntryView _makeDecision({
  required int id,
  required String topic,
  required String quote,
}) => DecisionLogEntryView(
  id: id,
  kind: 'decided',
  topic: topic,
  quote: quote,
  by: 'alice',
  at: 1700000000000,
);

PlanSummary _makePlan({
  required int id,
  required String slug,
  required String title,
}) => PlanSummary(
  id: id,
  slug: slug,
  title: title,
  summary: '$title 摘要说明',
  status: PlanStatus.executing,
  createdAt: 1700000000000,
  updatedAt: 1700000000000,
);

void main() {
  group('InsightsBloc & DecisionsStage list load errors and inline retry', () {
    testWidgets(
      'initial 500 failure renders AsyncErrorCard instead of empty onboarding, and retry shows loading then recovers memories',
      (tester) async {
        var failInitialLoad = true;
        var retryAttempts = 0;
        final retryMemoriesCompleter = Completer<MemoriesResponse>();

        final transport = _ControlledListTransport();
        transport.onMemories = () async {
          if (failInitialLoad) {
            throw const SuperAgentApiException(500, 'internal server error');
          }
          retryAttempts++;
          return retryMemoriesCompleter.future;
        };
        transport.onDecisionLog = () async {
          if (failInitialLoad) {
            throw const SuperAgentApiException(500, 'internal server error');
          }
          return const [];
        };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          unawaited(insights.close());
          unawaited(gov.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(insights, (s) => s.hasLoaded && !s.isLoading);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: insights),
            ],
            child: _wrapThemed(
              child: BlocBuilder<InsightsBloc, InsightsState>(
                builder: (context, state) => DecisionsStage(
                  conn: conn.state,
                  gov: gov.state,
                  insights: state,
                  scrollController: scrollController,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(insights.state.loadError, isNotNull);
        expect(insights.state.memories, isEmpty);
        expect(insights.state.decisionLog, isEmpty);
        expect(
          find.byKey(const Key('shell.memories.loadError')),
          findsOneWidget,
        );
        expect(find.text('加载记忆与定论失败'), findsOneWidget);
        expect(find.byKey(const Key('shell.memories.retry')), findsOneWidget);
        expect(find.text('当前暂无记忆或定论'), findsNothing);

        final errorCard = tester.widget<AsyncErrorCard>(
          find.byKey(const Key('shell.memories.loadError')),
        );
        expect(errorCard.inlineAction, isFalse);

        // Tapping retry dispatches InsightsRefreshRequested and shows loading state.
        failInitialLoad = false;
        await tester.tap(find.byKey(const Key('shell.memories.retry')));
        await tester.pump();
        await tester.pump();

        expect(insights.state.isLoading, isTrue);
        expect(insights.state.loadError, isNull);
        expect(find.byType(AsyncLoadingIndicator), findsOneWidget);

        // Complete retry with memories -> error clears and memories render.
        retryMemoriesCompleter.complete(
          MemoriesResponse(
            memories: [
              _makeMemory(
                id: 101,
                key: 'verify.device',
                abstractText: '统一使用真机验证',
              ),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(retryAttempts, 1);
        expect(insights.state.loadError, isNull);
        expect(insights.state.memories.length, 1);
        expect(find.byKey(const Key('shell.memories.loadError')), findsNothing);
        expect(
          find.byKey(const Key('shell.memories.item.101')),
          findsOneWidget,
        );
        expect(find.text('统一使用真机验证'), findsOneWidget);
      },
    );

    test('usage() failure during _onSynced does not discard fetched memories or decisionLog and keeps loadError null', () async {
      final transport = _ControlledListTransport();
      transport.onUsage = () async {
        throw const SuperAgentApiException(500, 'usage backend failed');
      };
      transport.onMemories = () async => MemoriesResponse(
        memories: [
          _makeMemory(id: 7, key: 'git.policy', abstractText: '禁止 force push'),
        ],
      );
      transport.onDecisionLog = () async => [
        _makeDecision(id: 1, topic: 'Auth', quote: 'Use bearer tokens'),
      ];

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final insights = InsightsBloc(connection: conn);
      addTearDown(() {
        unawaited(insights.close());
        unawaited(conn.close());
      });

      // Activate both DecisionsStage and Observability overview so _onSynced
      // fetches memories, decisionLog, and usage concurrently.
      insights.add(const InsightsDecisionsStageActivated());
      insights.add(
        const InsightsObservabilityTabActivated(ObservabilitySubTab.overview),
      );
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:7788',
          token: 'tok-alice',
        ),
      );
      final state = await _until(insights, (s) => s.hasLoaded && !s.isLoading);

      expect(state.memories.length, 1);
      expect(state.memories.first.key, 'git.policy');
      expect(state.decisionLog.length, 1);
      expect(state.decisionLog.first.topic, 'Auth');
      expect(state.loadError, isNull);
    });

    test('Observability overview tab activation isolates usage() 404/501 silently and reports 500 without setting loadError', () async {
      var usageErrorStatus = 404;
      final transport = _ControlledListTransport();
      transport.onUsage = () async {
        throw SuperAgentApiException(usageErrorStatus, 'usage error');
      };

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final insights = InsightsBloc(connection: conn);
      addTearDown(() {
        unawaited(insights.close());
        unawaited(conn.close());
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:7788',
          token: 'tok-alice',
        ),
      );
      await _until(insights, (s) => s.hasLoaded && !s.isLoading);

      // 404 degrades silently on older Hubs without reporting a connection error.
      insights.add(
        const InsightsObservabilityTabActivated(ObservabilitySubTab.overview),
      );
      final after404 = await _until(
        insights,
        (s) => s.hasUsageLoaded && !s.isUsageLoading,
      );
      expect(after404.loadError, isNull);
      expect(conn.state.errorMessage, isNull);

      // Reconnect and test 500: leaves hasUsageLoaded false so retry can happen,
      // keeps loadError null, and reports the formatted usage error.
      usageErrorStatus = 500;
      conn.add(const ConnectionDisconnected());
      await _until(insights, (s) => !s.hasLoaded);
      insights.add(const InsightsObservabilityStageDeactivated());
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:7788',
          token: 'tok-alice',
        ),
      );
      await _until(insights, (s) => s.hasLoaded && !s.isLoading);

      insights.add(
        const InsightsObservabilityTabActivated(ObservabilitySubTab.overview),
      );
      await _until(conn, (s) => s.errorMessage != null);
      await _until(insights, (s) => !s.isUsageLoading);
      expect(insights.state.hasUsageLoaded, isFalse);
      expect(insights.state.loadError, isNull);
      expect(conn.state.errorMessage, contains('usage error'));
    });

    test('remote change while DecisionsStage is active preserves updated memories when decisionLog() fails', () async {
      var memoriesVersion = 1;
      var failDecisions = false;
      final transport = _ControlledListTransport();
      transport.onMemories = () async => MemoriesResponse(
        memories: [
          _makeMemory(
            id: 30,
            key: 'release.rule',
            abstractText: 'v$memoriesVersion',
          ),
        ],
      );
      transport.onDecisionLog = () async {
        if (failDecisions) {
          throw const SuperAgentApiException(500, 'decision log failed');
        }
        return const [];
      };

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final insights = InsightsBloc(connection: conn);
      addTearDown(() {
        unawaited(insights.close());
        unawaited(conn.close());
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:7788',
          token: 'tok-alice',
        ),
      );
      await _until(insights, (s) => s.hasLoaded && !s.isLoading);

      insights.add(const InsightsDecisionsStageActivated());
      await _until(
        insights,
        (s) => s.hasDecisionsLoaded && !s.isDecisionsLoading,
      );
      expect(insights.state.memories.single.abstractText, 'v1');

      memoriesVersion = 2;
      failDecisions = true;
      transport.emitHubChange('memory', memoryId: 30);
      final updated = await _until(
        insights,
        (s) => s.memories.isNotEmpty && s.memories.single.abstractText == 'v2',
      );
      expect(updated.memories.single.abstractText, 'v2');
    });

    testWidgets(
      'decisionLog() failure preserves fetched memories and shows compact inline error card above them',
      (tester) async {
        final transport = _ControlledListTransport();
        transport.onDecisionLog = () async {
          throw const SuperAgentApiException(503, 'decision log down');
        };
        transport.onMemories = () async => MemoriesResponse(
          memories: [
            _makeMemory(
              id: 22,
              key: 'ci.checks',
              abstractText: 'PR 必须通过 flutter analyze',
            ),
          ],
        );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          unawaited(insights.close());
          unawaited(gov.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(insights, (s) => s.hasLoaded && !s.isLoading);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: insights),
            ],
            child: _wrapThemed(
              child: BlocBuilder<InsightsBloc, InsightsState>(
                builder: (context, state) => DecisionsStage(
                  conn: conn.state,
                  gov: gov.state,
                  insights: state,
                  scrollController: scrollController,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(insights.state.memories.length, 1);
        expect(insights.state.loadError, isNotNull);
        expect(find.byKey(const Key('shell.memories.item.22')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.memories.loadError')),
          findsOneWidget,
        );
        final errorCard = tester.widget<AsyncErrorCard>(
          find.byKey(const Key('shell.memories.loadError')),
        );
        expect(errorCard.inlineAction, isTrue);
      },
    );

    testWidgets(
      'refresh failure over cached memories preserves items, renders inline AsyncErrorCard, and recovers on retry',
      (tester) async {
        var failNext = false;
        final cachedMemory = _makeMemory(
          id: 55,
          key: 'deploy.window',
          abstractText: '周五不发版',
        );

        final transport = _ControlledListTransport();
        transport.onMemories = () async {
          if (failNext) {
            throw const SuperAgentApiException(503, 'hub restarting');
          }
          return MemoriesResponse(memories: [cachedMemory]);
        };
        transport.onDecisionLog = () async => const [];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          unawaited(insights.close());
          unawaited(gov.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(insights, (s) => s.hasLoaded && !s.isLoading);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: insights),
            ],
            child: _wrapThemed(
              child: BlocBuilder<InsightsBloc, InsightsState>(
                builder: (context, state) => DecisionsStage(
                  conn: conn.state,
                  gov: gov.state,
                  insights: state,
                  scrollController: scrollController,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.memories.item.55')), findsOneWidget);
        expect(find.byKey(const Key('shell.memories.loadError')), findsNothing);

        // Trigger refresh while Hub is transiently down.
        failNext = true;
        insights.add(const InsightsRefreshRequested());
        await _until(insights, (s) => !s.isLoading && s.loadError != null);
        await tester.pumpAndSettle();

        // Cached memory stays visible and inline error card appears above it.
        expect(insights.state.memories.length, 1);
        expect(find.byKey(const Key('shell.memories.item.55')), findsOneWidget);
        final errorCard = tester.widget<AsyncErrorCard>(
          find.byKey(const Key('shell.memories.loadError')),
        );
        expect(errorCard.inlineAction, isTrue);

        // Recover on retry.
        failNext = false;
        await tester.tap(find.byKey(const Key('shell.memories.retry')));
        await tester.pumpAndSettle();

        expect(insights.state.loadError, isNull);
        expect(find.byKey(const Key('shell.memories.loadError')), findsNothing);
        expect(find.byKey(const Key('shell.memories.item.55')), findsOneWidget);
      },
    );

    for (final status in [404, 501]) {
      testWidgets(
        '$status response degrades gracefully to empty onboarding state with loadError null',
        (tester) async {
          final transport = _ControlledListTransport();
          transport.onMemories = () async {
            throw SuperAgentApiException(status, 'unsupported');
          };
          transport.onDecisionLog = () async {
            throw SuperAgentApiException(status, 'unsupported');
          };

          final conn = ConnectionBloc(
            clientFactory: ({required baseUrl, required token}) => transport,
          );
          final gov = GovernanceBloc(connection: conn);
          final insights = InsightsBloc(connection: conn);
          final scrollController = ScrollController();
          addTearDown(() {
            scrollController.dispose();
            unawaited(insights.close());
            unawaited(gov.close());
            unawaited(conn.close());
          });

          conn.add(
            const ConnectionRequested(
              hubUrl: 'http://localhost:7788',
              token: 'tok-alice',
            ),
          );
          await _until(insights, (s) => s.hasLoaded && !s.isLoading);

          expect(insights.state.loadError, isNull);

          await tester.pumpWidget(
            MultiBlocProvider(
              providers: [
                BlocProvider.value(value: conn),
                BlocProvider.value(value: gov),
                BlocProvider.value(value: insights),
              ],
              child: _wrapThemed(
                child: BlocBuilder<InsightsBloc, InsightsState>(
                  builder: (context, state) => DecisionsStage(
                    conn: conn.state,
                    gov: gov.state,
                    insights: state,
                    scrollController: scrollController,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('shell.memories.loadError')),
            findsNothing,
          );
          expect(find.text('当前暂无记忆或定论'), findsOneWidget);
        },
      );
    }
  });

  group('PlansBloc & PlansStage list load errors and inline retry', () {
    testWidgets(
      'initial 500 failure renders AsyncErrorCard instead of 暂无计划, and retry recovers plans',
      (tester) async {
        var plansAttempts = 0;
        final retryCompleter = Completer<List<PlanSummary>>();

        final transport = _ControlledListTransport();
        transport.onPlans = ({includeArchived = false}) async {
          plansAttempts++;
          if (plansAttempts == 1) {
            throw const SuperAgentApiException(500, 'plans query failed');
          }
          return retryCompleter.future;
        };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final plans = PlansBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          unawaited(plans.close());
          unawaited(board.close());
          unawaited(gov.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(plans, (s) => !s.loading && s.loadError != null);

        expect(plans.state.loadError, isNotNull);
        expect(plans.state.plans, isEmpty);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: board),
              BlocProvider.value(value: plans),
            ],
            child: _wrapThemed(
              child: BlocBuilder<PlansBloc, PlansState>(
                builder: (context, plansState) => PlansStage(
                  plans: plansState,
                  gov: gov.state,
                  board: board.state,
                  scrollController: scrollController,
                  onCitePlanInMainSession: (_) {},
                  onDraftPlanInMainSession: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.list.errorCard')), findsOneWidget);
        expect(find.text('加载计划列表失败'), findsOneWidget);
        expect(find.byKey(const Key('plans.list.retry')), findsOneWidget);
        expect(find.text('暂无计划'), findsNothing);

        final errorCard = tester.widget<AsyncErrorCard>(
          find.byKey(const Key('plans.list.errorCard')),
        );
        expect(errorCard.inlineAction, isFalse);

        // Tap retry -> dispatches PlansRequested and shows loading indicator.
        await tester.tap(find.byKey(const Key('plans.list.retry')));
        await tester.pump();
        await tester.pump();

        expect(plans.state.loading, isTrue);
        expect(plans.state.loadError, isNull);
        expect(find.byType(AsyncLoadingIndicator), findsOneWidget);

        // Complete retry with plan list -> renders plans and clears loadError.
        retryCompleter.complete([
          _makePlan(id: 1, slug: 'release-v2', title: 'Release v2'),
        ]);
        await tester.pumpAndSettle();

        expect(plansAttempts, 2);
        expect(plans.state.loadError, isNull);
        expect(plans.state.plans.length, 1);
        expect(find.byKey(const Key('plans.list.errorCard')), findsNothing);
        expect(find.byKey(const Key('plans.item.release-v2')), findsOneWidget);
        expect(find.text('Release v2'), findsOneWidget);
      },
    );

    testWidgets(
      'refresh failure over cached plans keeps items visible, renders inline AsyncErrorCard, and recovers on retry',
      (tester) async {
        var failNext = false;
        final cachedPlan = _makePlan(
          id: 9,
          slug: 'cached-plan',
          title: 'Cached Plan',
        );

        final transport = _ControlledListTransport();
        transport.onPlans = ({includeArchived = false}) async {
          if (failNext) {
            throw const SuperAgentApiException(503, 'hub unavailable');
          }
          return [cachedPlan];
        };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final plans = PlansBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          unawaited(plans.close());
          unawaited(board.close());
          unawaited(gov.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(plans, (s) => s.hasLoaded && !s.loading);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: board),
              BlocProvider.value(value: plans),
            ],
            child: _wrapThemed(
              child: BlocBuilder<PlansBloc, PlansState>(
                builder: (context, plansState) => PlansStage(
                  plans: plansState,
                  gov: gov.state,
                  board: board.state,
                  scrollController: scrollController,
                  onCitePlanInMainSession: (_) {},
                  onDraftPlanInMainSession: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.item.cached-plan')), findsOneWidget);
        expect(find.byKey(const Key('plans.list.errorCard')), findsNothing);

        // Trigger refresh failure while cached plan exists.
        failNext = true;
        plans.add(const PlansRequested());
        await _until(plans, (s) => !s.loading && s.loadError != null);
        await tester.pumpAndSettle();

        expect(plans.state.plans.length, 1);
        expect(find.byKey(const Key('plans.item.cached-plan')), findsOneWidget);
        final errorCard = tester.widget<AsyncErrorCard>(
          find.byKey(const Key('plans.list.errorCard')),
        );
        expect(errorCard.inlineAction, isTrue);

        // Tap retry to recover.
        failNext = false;
        await tester.tap(find.byKey(const Key('plans.list.retry')));
        await tester.pumpAndSettle();

        expect(plans.state.loadError, isNull);
        expect(find.byKey(const Key('plans.list.errorCard')), findsNothing);
        expect(find.byKey(const Key('plans.item.cached-plan')), findsOneWidget);
      },
    );

    for (final status in [404, 501]) {
      testWidgets(
        '$status response degrades gracefully to 暂无计划 with loadError null',
        (tester) async {
          var called = false;
          final transport = _ControlledListTransport();
          transport.onPlans = ({includeArchived = false}) async {
            called = true;
            throw SuperAgentApiException(status, 'not implemented');
          };

          final conn = ConnectionBloc(
            clientFactory: ({required baseUrl, required token}) => transport,
          );
          final gov = GovernanceBloc(connection: conn);
          final board = TicketBoardCubit(connection: conn);
          final plans = PlansBloc(connection: conn);
          final scrollController = ScrollController();
          addTearDown(() {
            scrollController.dispose();
            unawaited(plans.close());
            unawaited(board.close());
            unawaited(gov.close());
            unawaited(conn.close());
          });

          conn.add(
            const ConnectionRequested(
              hubUrl: 'http://localhost:7788',
              token: 'tok-alice',
            ),
          );
          await _until(plans, (s) => called && !s.loading);

          expect(plans.state.loadError, isNull);

          await tester.pumpWidget(
            MultiBlocProvider(
              providers: [
                BlocProvider.value(value: conn),
                BlocProvider.value(value: gov),
                BlocProvider.value(value: board),
                BlocProvider.value(value: plans),
              ],
              child: _wrapThemed(
                child: BlocBuilder<PlansBloc, PlansState>(
                  builder: (context, plansState) => PlansStage(
                    plans: plansState,
                    gov: gov.state,
                    board: board.state,
                    scrollController: scrollController,
                    onCitePlanInMainSession: (_) {},
                    onDraftPlanInMainSession: () {},
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          expect(find.byKey(const Key('plans.list.errorCard')), findsNothing);
          expect(find.text('暂无计划'), findsOneWidget);
        },
      );
    }
  });
}
