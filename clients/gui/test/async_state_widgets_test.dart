import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/async_state_widgets.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/stages/skills_stage.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/observability_stage.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plans_stage.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/dialogs/directory_picker_dialog.dart';
import 'package:superagent_gui/features/shell/ui/settings/settings_stage.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/worker_stream_tab.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

class _ControlledTransport extends FakeTransport {
  Future<PlanDetailView> Function(Object planRef)? onPlanDetail;
  Future<HubStatus> Function()? onStatus;
  Future<SkillFileView> Function(String name, String path)? onReadSkillFile;
  Future<RunStreamChunk> Function(
    String assignmentId,
    int offset,
    int stderrOffset,
  )?
  onRunStreamAsync;
  Future<ConversationSnapshot> Function({int after, int? before, int? limit})?
  onConversation;
  Future<TicketConversation> Function(String ticketId)? onMessages;
  Future<({int autoArchiveDays, String controlConfirmMode})> Function({
    int? autoArchiveDays,
    String? controlConfirmMode,
  })?
  onSaveHubSettings;

  @override
  Future<PlanDetailView> planDetail(
    Object planRef, {
    bool includeArtifactBodies = false,
  }) async {
    if (onPlanDetail != null) return onPlanDetail!(planRef);
    return super.planDetail(
      planRef,
      includeArtifactBodies: includeArtifactBodies,
    );
  }

  @override
  Future<HubStatus> status() async {
    if (onStatus != null) return onStatus!();
    return super.status();
  }

  @override
  Future<SkillFileView> readSkillFile({
    required String name,
    required String path,
  }) async {
    if (onReadSkillFile != null) return onReadSkillFile!(name, path);
    return super.readSkillFile(name: name, path: path);
  }

  @override
  Future<RunStreamChunk> runStream(
    String assignmentId, {
    int offset = 0,
    int stderrOffset = 0,
    int? maxBytes,
    int? maxLines,
  }) async {
    if (onRunStreamAsync != null) {
      return onRunStreamAsync!(assignmentId, offset, stderrOffset);
    }
    return super.runStream(
      assignmentId,
      offset: offset,
      stderrOffset: stderrOffset,
      maxBytes: maxBytes,
      maxLines: maxLines,
    );
  }

  @override
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    int? limit,
    String? to,
    int waitMs = 0,
  }) async {
    if (onConversation != null) {
      return onConversation!(after: after, before: before, limit: limit);
    }
    return super.conversation(
      after: after,
      before: before,
      limit: limit,
      to: to,
      waitMs: waitMs,
    );
  }

  @override
  Future<TicketConversation> messages(String ticketId) async {
    if (onMessages != null) return onMessages!(ticketId);
    return super.messages(ticketId);
  }

  @override
  Future<({int autoArchiveDays, String controlConfirmMode})> saveHubSettings({
    int? autoArchiveDays,
    String? controlConfirmMode,
  }) async {
    if (onSaveHubSettings != null) {
      return onSaveHubSettings!(
        autoArchiveDays: autoArchiveDays,
        controlConfirmMode: controlConfirmMode,
      );
    }
    return super.saveHubSettings(
      autoArchiveDays: autoArchiveDays,
      controlConfirmMode: controlConfirmMode,
    );
  }
}

Future<void> _until<S>(
  StateStreamable<S> bloc,
  bool Function(S state) predicate,
) async {
  if (predicate(bloc.state)) return;
  await bloc.stream.firstWhere(predicate).timeout(const Duration(seconds: 5));
}

PlanDetailView _makePlanDetail({
  required int id,
  required String slug,
  required String title,
}) {
  return PlanDetailView(
    id: id,
    slug: slug,
    title: title,
    summary: '$title 摘要说明',
    status: PlanStatus.executing,
    createdAt: 1000,
    updatedAt: 2000,
    bodyMarkdown: '# $title',
    steps: const [],
    tasks: const [],
  );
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

void main() {
  group('Shared AsyncErrorCard & DetailLoadingSkeleton', () {
    testWidgets(
      'meets >= 24x24 minTargetSize in Light and Dark themes for both error and warning tones',
      (tester) async {
        for (final dark in [false, true]) {
          var retryTaps = 0;
          var backTaps = 0;
          await tester.pumpWidget(
            _wrapThemed(
              dark: dark,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AsyncErrorCard(
                    key: const Key('test.warningCard'),
                    tone: AsyncCardTone.warning,
                    inlineAction: true,
                    title: '暂无法获取系统健康状态',
                    message: '无法连接到 Hub，请检查服务是否正在运行',
                    retryLabel: '重新检查',
                    retryButtonKey: const Key('test.warningRetry'),
                    onRetry: () => retryTaps++,
                  ),
                  const SizedBox(height: 12),
                  AsyncErrorCard(
                    key: const Key('test.errorCard'),
                    title: '加载计划详情失败',
                    message: '请求超时，Hub 暂未响应，请稍后重试',
                    retryLabel: '重试',
                    retryButtonKey: const Key('test.errorRetry'),
                    onRetry: () => retryTaps++,
                    secondaryActionLabel: '返回列表',
                    secondaryButtonKey: const Key('test.errorBack'),
                    onSecondaryAction: () => backTaps++,
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: DetailLoadingSkeleton(
                      key: const Key('test.skeleton'),
                      title: '架构重构计划 #14',
                      backButtonKey: const Key('test.skeletonBack'),
                      onBack: () => backTaps++,
                    ),
                  ),
                ],
              ),
            ),
          );
          await tester.pumpAndSettle();

          for (final key in const [
            Key('test.warningRetry'),
            Key('test.errorRetry'),
            Key('test.errorBack'),
            Key('test.skeletonBack'),
          ]) {
            final size = tester.getSize(find.byKey(key));
            expect(
              size.width,
              greaterThanOrEqualTo(AppVisualTokens.minTargetSize),
            );
            expect(
              size.height,
              greaterThanOrEqualTo(AppVisualTokens.minTargetSize),
            );
          }

          await tester.tap(find.byKey(const Key('test.warningRetry')));
          await tester.tap(find.byKey(const Key('test.errorRetry')));
          await tester.tap(find.byKey(const Key('test.errorBack')));
          await tester.tap(find.byKey(const Key('test.skeletonBack')));
          await tester.pumpAndSettle();

          expect(retryTaps, 2);
          expect(backTaps, 2);

          // AsyncErrorCard announces error/warning copy via LiveStatusRegion alert.
          final alertRegions = tester
              .widgetList<LiveStatusRegion>(find.byType(LiveStatusRegion))
              .where((r) => r.kind == LiveStatusKind.alert)
              .toList();
          expect(alertRegions.length, 2);
          expect(
            alertRegions.map((r) => r.label),
            containsAll([
              '暂无法获取系统健康状态：无法连接到 Hub，请检查服务是否正在运行',
              '加载计划详情失败：请求超时，Hub 暂未响应，请稍后重试',
            ]),
          );
        }
      },
    );
  });

  group('PlansBloc & PlansStage async loading and error recovery', () {
    testWidgets(
      'switching plans clears stale detail, shows skeleton while loading, shows formatted error on failure, and recovers on retry',
      (tester) async {
        final planA = _makePlanDetail(id: 1, slug: 'plan-a', title: 'Plan A');
        final planB = _makePlanDetail(id: 2, slug: 'plan-b', title: 'Plan B');

        final planBCompleter = Completer<PlanDetailView>();
        var planBAttempts = 0;

        final transport = _ControlledTransport()
          ..currentPlans = [planA, planB]
          ..onPlanDetail = (planRef) async {
            if (planRef == 1 || planRef == 'plan-a') return planA;
            planBAttempts++;
            if (planBAttempts == 1) {
              return planBCompleter.future;
            }
            return planB;
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(
          connection: conn,
          board: board,
          pollInterval: null,
        );
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
          pollInterval: null,
        );
        final gov = GovernanceBloc(connection: conn);
        final plans = PlansBloc(connection: conn);
        final layout = ShellLayoutCubit();
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          unawaited(layout.close());
          unawaited(plans.close());
          unawaited(gov.close());
          unawaited(mainSession.close());
          unawaited(detail.close());
          unawaited(board.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(plans, (s) => s.hasLoaded && s.plans.length == 2);

        // Open Plan A first.
        plans.add(const PlanSelected(1));
        await _until(plans, (s) => s.detail?.id == 1 && !s.loadingDetail);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: mainSession),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: plans),
              BlocProvider.value(value: layout),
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

        expect(find.byKey(const Key('plans.detail.plan-a')), findsOneWidget);

        // Switch to Plan B while Plan B's fetch is pending.
        plans.add(const PlanSelected(2));
        await tester.pump();
        await tester.pump();

        // Stale Plan A must be cleared immediately; skeleton with back button shown.
        expect(plans.state.detail, isNull);
        expect(plans.state.loadingDetail, isTrue);
        expect(find.byKey(const Key('plans.detail.plan-a')), findsNothing);
        expect(find.byKey(const Key('plans.detail.loading')), findsOneWidget);
        expect(
          find.byKey(const Key('plans.detail.loading.back')),
          findsOneWidget,
        );

        // Fail Plan B's initial load with a timeout exception.
        planBCompleter.completeError(
          const SuperAgentApiException(408, 'timed out'),
        );
        await tester.pumpAndSettle();

        expect(plans.state.loadingDetail, isFalse);
        expect(plans.state.detailError, '请求超时，Hub 暂未响应，请稍后重试');
        expect(find.byKey(const Key('plans.detail.errorCard')), findsOneWidget);
        expect(find.text('加载计划详情失败'), findsOneWidget);
        expect(find.text('请求超时，Hub 暂未响应，请稍后重试'), findsOneWidget);
        expect(find.byKey(const Key('plans.detail.retry')), findsOneWidget);
        expect(find.byKey(const Key('plans.detail.back')), findsOneWidget);

        // Tap Retry -> succeeds and renders Plan B detail.
        await tester.tap(find.byKey(const Key('plans.detail.retry')));
        await tester.pumpAndSettle();

        expect(planBAttempts, 2);
        expect(plans.state.detail?.id, 2);
        expect(plans.state.detailError, isNull);
        expect(find.byKey(const Key('plans.detail.plan-b')), findsOneWidget);
        expect(find.byKey(const Key('plans.detail.errorCard')), findsNothing);
      },
    );

    testWidgets(
      'tapping back button on plan error card clears selection and returns to list',
      (tester) async {
        final planA = _makePlanDetail(id: 10, slug: 'plan-x', title: 'Plan X');
        final transport = _ControlledTransport()
          ..currentPlans = [planA]
          ..onPlanDetail = (_) async =>
              throw const SuperAgentApiException(503, 'network error: failed');

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final gov = GovernanceBloc(connection: conn);
        final plans = PlansBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          unawaited(plans.close());
          unawaited(gov.close());
          unawaited(board.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(plans, (s) => s.hasLoaded);

        plans.add(const PlanSelected(10));
        await _until(plans, (s) => s.detailError != null);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: gov),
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

        expect(find.byKey(const Key('plans.detail.errorCard')), findsOneWidget);
        await tester.tap(find.byKey(const Key('plans.detail.back')));
        await tester.pumpAndSettle();

        expect(plans.state.selectedPlanId, isNull);
        expect(plans.state.selectedPlanRef, isNull);
        expect(plans.state.detailError, isNull);
        expect(find.byKey(const Key('shell.plansStage')), findsOneWidget);
      },
    );

    testWidgets(
      'selecting a String slug clears stale selectedPlanId, displays slug title, and retries with the slug',
      (tester) async {
        final planA = _makePlanDetail(id: 1, slug: 'plan-a', title: 'Plan A');
        final planB = _makePlanDetail(id: 2, slug: 'plan-b', title: 'Plan B');

        final requestedRefs = <Object>[];
        final planBCompleter = Completer<PlanDetailView>();
        var planBAttempts = 0;

        final transport = _ControlledTransport()
          // Only Plan A is in the cached list so 'plan-b' is an uncached slug.
          ..currentPlans = [planA]
          ..onPlanDetail = (planRef) async {
            requestedRefs.add(planRef);
            if (planRef == 1 || planRef == 'plan-a') return planA;
            if (planRef == 'plan-b') {
              planBAttempts++;
              if (planBAttempts == 1) return planBCompleter.future;
              return planB;
            }
            throw StateError('Unexpected planRef: $planRef');
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(
          connection: conn,
          board: board,
          pollInterval: null,
        );
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
          pollInterval: null,
        );
        final gov = GovernanceBloc(connection: conn);
        final plans = PlansBloc(connection: conn);
        final layout = ShellLayoutCubit();
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          unawaited(layout.close());
          unawaited(plans.close());
          unawaited(gov.close());
          unawaited(mainSession.close());
          unawaited(detail.close());
          unawaited(board.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(plans, (s) => s.hasLoaded && s.plans.length == 1);

        // Open Plan A first (selectedPlanId == 1).
        plans.add(const PlanSelected(1));
        await _until(plans, (s) => s.detail?.id == 1 && !s.loadingDetail);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: mainSession),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: plans),
              BlocProvider.value(value: layout),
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

        expect(find.byKey(const Key('plans.detail.plan-a')), findsOneWidget);

        // Dispatch PlanSelected with String slug 'plan-b'.
        plans.add(const PlanSelected('plan-b'));
        await tester.pump();
        await tester.pump();

        // Stale selectedPlanId (1) must be cleared; skeleton shows slug title, NOT Plan A.
        expect(plans.state.selectedPlanId, isNull);
        expect(plans.state.selectedPlanRef, 'plan-b');
        expect(plans.state.detail, isNull);
        expect(find.byKey(const Key('plans.detail.loading')), findsOneWidget);
        expect(find.text('计划 plan-b'), findsOneWidget);
        expect(find.text('Plan A #1'), findsNothing);

        // Fail initial slug load; error card must show slug title and retry with 'plan-b'.
        planBCompleter.completeError(
          const SuperAgentApiException(408, 'timed out'),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.detail.errorCard')), findsOneWidget);
        expect(find.text('计划 plan-b'), findsOneWidget);
        expect(find.text('Plan A #1'), findsNothing);

        // Tap Retry -> must request 'plan-b' (not 1) and render Plan B detail.
        await tester.tap(find.byKey(const Key('plans.detail.retry')));
        await tester.pumpAndSettle();

        expect(requestedRefs, [1, 'plan-b', 'plan-b']);
        expect(plans.state.selectedPlanId, 2);
        expect(plans.state.detail?.slug, 'plan-b');
        expect(find.byKey(const Key('plans.detail.plan-b')), findsOneWidget);
      },
    );

    test('PlanCreated(openAfterCreate: true) invalidates in-flight PlanSelected and clears loadingDetail', () async {
      final planA = _makePlanDetail(id: 1, slug: 'plan-a', title: 'Plan A');
      final pendingSelect = Completer<PlanDetailView>();
      final transport = _ControlledTransport()
        ..currentPlans = [planA]
        ..onPlanDetail = (planRef) => pendingSelect.future;

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final plans = PlansBloc(connection: conn);
      addTearDown(() {
        unawaited(plans.close());
        unawaited(conn.close());
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:7788',
          token: 'tok-alice',
        ),
      );
      await _until(plans, (s) => s.hasLoaded);

      // Start selecting Plan A; its detail request remains in-flight.
      plans.add(const PlanSelected(1));
      await _until(plans, (s) => s.loadingDetail && s.selectedPlanId == 1);

      // Create and open a new plan while Plan A's detail load is still pending.
      plans.add(
        const PlanCreated(
          title: 'Newly Created Plan',
          slug: 'new-plan',
          openAfterCreate: true,
        ),
      );
      await _until(plans, (s) => !s.mutating && s.detail?.slug == 'new-plan');

      expect(plans.state.loadingDetail, isFalse);
      expect(plans.state.selectedPlanId, 2);
      expect(plans.state.selectedPlanRef, 2);
      expect(plans.state.detail?.id, 2);
      expect(plans.state.detailError, isNull);

      // Late resolution of the superseded PlanSelected(1) must be ignored.
      pendingSelect.complete(planA);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(plans.state.selectedPlanId, 2);
      expect(plans.state.selectedPlanRef, 2);
      expect(plans.state.detail?.id, 2);
      expect(plans.state.detail?.slug, 'new-plan');
      expect(plans.state.loadingDetail, isFalse);
    });
  });

  group('ObservabilityStage unavailable health status and retry', () {
    testWidgets(
      'renders unavailable warning card instead of healthyCard when hubStatus is null and recovers on retry',
      (tester) async {
        var statusCalls = 0;
        final transport = _ControlledTransport()
          ..onStatus = () async {
            statusCalls++;
            return HubStatus(code: statusCalls == 1 ? 1 : 0, items: const []);
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final insights = InsightsBloc(connection: conn);
        final layout = ShellLayoutCubit();
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          unawaited(layout.close());
          unawaited(insights.close());
          unawaited(detail.close());
          unawaited(board.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(conn, (s) => s.isConnected);
        await _until(insights, (s) => !s.isLoading);

        final initialStatusCalls = statusCalls;
        final initialSyncGen = conn.state.syncGeneration;
        // Simulate hubStatus == null (with an unrelated errorMessage from
        // another BLoC) before retry, then reveal live hubStatus once
        // ConnectionHealthCheckTicked completes.
        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: insights),
              BlocProvider.value(value: layout),
            ],
            child: _wrapThemed(
              child: BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (context, connState) {
                  final effectiveConn = statusCalls == initialStatusCalls
                      ? HubConnectionState(
                          phase: connState.phase,
                          hubUrl: connState.hubUrl,
                          token: connState.token,
                          user: connState.user,
                          hubStatus: null,
                          hubReachable: true,
                          errorMessage: '无关的工单保存失败',
                        )
                      : connState;
                  return BlocBuilder<InsightsBloc, InsightsState>(
                    builder: (context, insightsState) => ObservabilityStage(
                      conn: effectiveConn,
                      insights: insightsState,
                      scrollController: scrollController,
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.observability.tab.health')),
        );
        await tester.pumpAndSettle();

        // Must NOT render healthyCard or leak unrelated conn.errorMessage.
        expect(
          find.byKey(const Key('shell.observability.healthyCard')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.observability.unavailableCard')),
          findsOneWidget,
        );
        expect(find.text('暂无法获取系统健康状态'), findsOneWidget);
        expect(find.text('无关的工单保存失败'), findsNothing);
        expect(
          find.byKey(const Key('shell.observability.retryHealth')),
          findsOneWidget,
        );

        // Tap retry -> dispatches ConnectionHealthCheckTicked -> status() runs
        // without triggering a full syncGeneration reload and recovers.
        await tester.tap(
          find.byKey(const Key('shell.observability.retryHealth')),
        );
        await tester.pumpAndSettle();

        expect(statusCalls, greaterThan(initialStatusCalls));
        expect(conn.state.syncGeneration, initialSyncGen);
        expect(
          find.byKey(const Key('shell.observability.unavailableCard')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.observability.healthyCard')),
          findsOneWidget,
        );
      },
    );
  });

  group('SkillsStage inline error card and retry', () {
    testWidgets(
      'formats file load error via formatHubError and retries on button tap',
      (tester) async {
        var readAttempts = 0;
        final transport = _ControlledTransport()
          ..currentSkills = const [
            LocalSkillSummaryView(
              name: 'demo-skill',
              version: '1.0.0',
              description: 'Demo skill',
              files: ['SKILL.md'],
            ),
          ]
          ..onReadSkillFile = (name, path) async {
            readAttempts++;
            if (readAttempts == 1) {
              throw const SuperAgentApiException(
                503,
                'network error: SocketException: Connection refused',
              );
            }
            return const SkillFileView(
              name: 'demo-skill',
              path: 'SKILL.md',
              content: '# Demo Skill Loaded',
            );
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          unawaited(gov.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(gov, (s) => s.skills.isNotEmpty);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapThemed(
              child: SkillsStage(
                conn: conn.state,
                gov: gov.state,
                scrollController: scrollController,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(readAttempts, 1);
        expect(
          find.byKey(const Key('shell.skills.fileErrorCard')),
          findsOneWidget,
        );
        expect(find.text('无法连接到 Hub，请检查服务是否正在运行'), findsOneWidget);
        expect(find.textContaining('SuperAgentApiException'), findsNothing);
        expect(find.textContaining('SocketException'), findsNothing);

        await tester.tap(find.byKey(const Key('shell.skills.fileRetry')));
        await tester.pumpAndSettle();

        expect(readAttempts, 2);
        expect(
          find.byKey(const Key('shell.skills.fileErrorCard')),
          findsNothing,
        );
        expect(find.textContaining('Demo Skill Loaded'), findsOneWidget);
      },
    );
  });

  group('WorkerStreamTab inline error card and retry', () {
    testWidgets(
      'renders AsyncErrorCard with inline retry button and recovers stream output',
      (tester) async {
        var streamAttempts = 0;
        final transport = _ControlledTransport()
          ..onRunStreamAsync = (assignmentId, offset, stderrOffset) async {
            streamAttempts++;
            if (streamAttempts == 1) {
              throw TimeoutException('stream timeout');
            }
            return const RunStreamChunk(
              assignmentId: 'A-err',
              events: [
                RunStreamLine(
                  seq: 1,
                  kind: 'assistant',
                  summary: 'Recovered worker output',
                  raw: '{}',
                ),
              ],
              stderr: '',
              nextOffset: 10,
              nextStderrOffset: 0,
              running: false,
            );
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(
          connection: conn,
          board: board,
          pollInterval: null,
        );
        addTearDown(() {
          unawaited(detailBloc.close());
          unawaited(board.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(conn, (s) => s.isConnected);

        const ticket = TicketSummary(
          id: 'T-stream',
          shortName: 't-stream',
          title: 'Stream error recovery',
          phase: TicketPhase.working,
        );
        transport.currentTickets = [ticket];
        transport.ticketTraces['T-stream'] = const [
          TraceEntryView(
            seq: 1,
            at: 1000,
            kind: 'assignment.started',
            assignmentId: 'A-err',
            data: {'assignmentId': 'A-err'},
          ),
        ];

        detailBloc.add(const TicketExecutionVisibilityChanged(true));
        detailBloc.add(const TicketPanelOpened('T-stream'));
        await _until(
          detailBloc,
          (s) => s.openTicketId == 'T-stream' && s.trace.isNotEmpty,
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detailBloc),
            ],
            child: _wrapThemed(
              child: BlocBuilder<TicketDetailBloc, TicketDetailState>(
                builder: (context, detailState) => WorkerStreamTab(
                  ticket: ticket,
                  detail: detailState,
                  initialAssignmentId: 'A-err',
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(streamAttempts, 1);
        expect(
          find.byKey(const Key('shell.execution.stream.errorCard')),
          findsOneWidget,
        );
        expect(find.text('网络请求超时，请稍后重试'), findsOneWidget);
        expect(find.textContaining('TimeoutException'), findsNothing);

        await tester.tap(find.byKey(const Key('shell.execution.stream.retry')));
        await tester.pumpAndSettle();

        expect(streamAttempts, 2);
        expect(
          find.byKey(const Key('shell.execution.stream.errorCard')),
          findsNothing,
        );
        expect(find.textContaining('Recovered worker output'), findsOneWidget);
      },
    );
  });

  group('Unified formatHubError across catch blocks', () {
    test('MainSessionBloc formats sync and older-history errors via formatHubError', () async {
      var callCount = 0;
      final transport = _ControlledTransport()
        ..onConversation = ({after = 0, before, limit}) async {
          callCount++;
          if (before != null) {
            throw TimeoutException('older page timed out');
          }
          if (callCount == 1) {
            throw const SuperAgentApiException(
              503,
              'network error: SocketException: Connection refused',
            );
          }
          return const ConversationSnapshot(
            items: [
              ConversationItemView(
                id: 50,
                speaker: 'person',
                author: 'alice',
                text: 'hello',
                at: 1000,
              ),
            ],
            cursor: 50,
            hasMore: true,
            remainingOlder: 5,
          );
        };

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(
        connection: conn,
        board: board,
        pollInterval: null,
      );
      final mainSession = MainSessionBloc(
        connection: conn,
        board: board,
        detail: detail,
        pollInterval: null,
      );
      addTearDown(() {
        unawaited(mainSession.close());
        unawaited(detail.close());
        unawaited(board.close());
        unawaited(conn.close());
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://localhost:7788',
          token: 'tok-alice',
        ),
      );
      await _until(conn, (s) => s.errorMessage == '无法连接到 Hub，请检查服务是否正在运行');
      expect(
        conn.state.errorMessage,
        isNot(contains('SuperAgentApiException')),
      );
      expect(conn.state.errorMessage, isNot(contains('SocketException')));

      // Second sync succeeds so we can trigger older-page failure.
      conn.add(const ConnectionRefreshed());
      await _until(
        mainSession,
        (s) =>
            s.initialLoaded && s.hasMoreOlder && s.conversationItems.isNotEmpty,
      );

      mainSession.add(const MainSessionOlderRequested());
      await _until(conn, (s) => s.errorMessage == '网络请求超时，请稍后重试');
      expect(conn.state.errorMessage, isNot(contains('TimeoutException')));
    });

    test(
      'TicketDetailBloc formats _onSynced errors via formatHubError',
      () async {
        var failMessages = false;
        final transport = _ControlledTransport()
          ..currentTickets = const [
            TicketSummary(
              id: 'T-sync',
              shortName: 't-sync',
              title: 'Sync error test',
              phase: TicketPhase.working,
            ),
          ]
          ..onMessages = (ticketId) async {
            if (failMessages) {
              throw const SuperAgentApiException(408, 'timed out');
            }
            return const TicketConversation(
              messages: [],
              inputs: [],
              activity: [],
            );
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(
          connection: conn,
          board: board,
          pollInterval: null,
        );
        addTearDown(() {
          unawaited(detail.close());
          unawaited(board.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(conn, (s) => s.isConnected);

        detail.add(const TicketPanelOpened('T-sync'));
        await _until(detail, (s) => s.openTicketId == 'T-sync');

        failMessages = true;
        conn.add(const ConnectionRefreshed());
        await _until(conn, (s) => s.errorMessage == '请求超时，Hub 暂未响应，请稍后重试');
        expect(
          conn.state.errorMessage,
          isNot(contains('SuperAgentApiException')),
        );
      },
    );

    testWidgets(
      'DirectoryPickerDialog formats non-API errors via formatHubError',
      (tester) async {
        await tester.pumpWidget(
          _wrapThemed(
            child: Builder(
              builder: (context) => SaButton.custom(
                key: const Key('open.dirPicker'),
                onPressed: () => showDirectoryPickerDialog(
                  context: context,
                  listDirectories: ({path, showHidden = false}) async {
                    throw TimeoutException('fs/dirs timed out');
                  },
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('open.dirPicker')));
        await tester.pumpAndSettle();

        expect(find.text('网络请求超时，请稍后重试'), findsOneWidget);
        expect(find.textContaining('TimeoutException'), findsNothing);
      },
    );

    testWidgets(
      'SettingsStage formats saveHubSettings errors via formatHubError',
      (tester) async {
        final transport = _ControlledTransport()
          ..onSaveHubSettings = ({autoArchiveDays, controlConfirmMode}) async {
            throw const SuperAgentApiException(401, 'unauthorized');
          };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
        );
        final gov = GovernanceBloc(connection: conn);
        final layout = ShellLayoutCubit();
        final scrollController = ScrollController();
        addTearDown(() {
          scrollController.dispose();
          unawaited(layout.close());
          unawaited(gov.close());
          unawaited(conn.close());
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://localhost:7788',
            token: 'tok-alice',
          ),
        );
        await _until(conn, (s) => s.isConnected);
        await _until(gov, (s) => !s.isLoading);
        layout.selectSection(NavSection.hubService);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: layout),
            ],
            child: _wrapThemed(
              child: SettingsStage(
                layout: layout.state,
                conn: conn.state,
                gov: gov.state,
                sizeClass: WindowSizeClass.expanded,
                scrollControllerFor: (_) => scrollController,
                onStartChatWithProject: (_) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open confirm-mode select and choose strict mode, which throws 401.
        final selectFinder = find.byKey(
          const Key('shell.settings.confirmModeSelect'),
        );
        expect(selectFinder, findsOneWidget);
        await tester.ensureVisible(selectFinder);
        await tester.tap(selectFinder);
        await tester.pumpAndSettle();

        final strictOption = find.text('严格模式（全部需确认）');
        expect(strictOption, findsOneWidget);
        await tester.tap(strictOption);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));

        expect(find.text('登录凭证已失效 (401)，请重新连接 Hub'), findsOneWidget);
        expect(find.textContaining('SuperAgentApiException'), findsNothing);

        // Verify error-severity toast styling and LiveStatusKind.alert semantics.
        final toastFinder = find.byKey(const Key('shell.actionToast'));
        expect(toastFinder, findsOneWidget);
        final toastContainer = tester.widget<Container>(toastFinder);
        final decoration = toastContainer.decoration! as BoxDecoration;
        expect(decoration.color, AppVisualTokens.light.dangerSurface);
        expect(
          find.descendant(
            of: toastFinder,
            matching: find.byIcon(LucideIcons.triangleAlert),
          ),
          findsOneWidget,
        );
        final liveRegion = tester.widget<LiveStatusRegion>(
          find.descendant(
            of: toastFinder,
            matching: find.byType(LiveStatusRegion),
          ),
        );
        expect(liveRegion.kind, LiveStatusKind.alert);
        expect(liveRegion.label, '登录凭证已失效 (401)，请重新连接 Hub');

        // Pump past ActionToastHost's auto-dismiss timer so no pending timers remain.
        await tester.pump(const Duration(seconds: 7));
      },
    );

    testWidgets(
      'HubServiceSettingsStage shows loading state, hides static default badges on fetchHubSettings failure, and recovers to editable selectors on retry',
      (tester) async {
        final firstLoad =
            Completer<
              ({
                int autoArchiveDays,
                String controlConfirmMode,
                bool configurable,
              })
            >();
        var attempts = 0;
        final fake = FakeTransport(
          user: const HubUser(login: 'admin', admin: true),
        );
        fake.autoArchiveConfigurable = true;
        fake.onHubSettings = () {
          attempts += 1;
          if (attempts == 1) {
            return firstLoad.future;
          }
          return Future.value((
            autoArchiveDays: 14,
            controlConfirmMode: 'strict',
            configurable: true,
          ));
        };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final layout = ShellLayoutCubit();
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await layout.close();
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-admin',
          ),
        );
        await _until(conn, (s) => s.isConnected);
        await _until(gov, (s) => !s.isLoading);
        layout.selectSection(NavSection.hubService);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: layout),
            ],
            child: _wrapThemed(
              child: SettingsStage(
                layout: layout.state,
                conn: conn.state,
                gov: gov.state,
                sizeClass: WindowSizeClass.expanded,
                scrollControllerFor: (_) => scrollController,
                onStartChatWithProject: (_) {},
              ),
            ),
          ),
        );
        await tester.pump();

        // While initial fetch is pending, loading indicator renders instead of default badges.
        expect(
          find.byKey(const Key('shell.settings.hubSettingsLoading')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.settings.autoArchiveBadge')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.settings.confirmModeBadge')),
          findsNothing,
        );

        // Fail initial fetch -> inline AsyncErrorCard appears and static default badges stay hidden.
        firstLoad.completeError(
          const SuperAgentApiException(
            503,
            'network error: connection refused',
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.settings.hubSettingsError')),
          findsOneWidget,
        );
        expect(find.byType(AsyncErrorCard), findsOneWidget);
        expect(find.text('无法连接到 Hub，请检查服务是否正在运行'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.settings.autoArchiveBadge')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.settings.confirmModeBadge')),
          findsNothing,
        );

        // Retry succeeds -> editable admin FSelect controls appear.
        await tester.tap(
          find.byKey(const Key('shell.settings.hubSettingsRetry')),
        );
        await tester.pumpAndSettle();

        expect(attempts, 2);
        expect(
          find.byKey(const Key('shell.settings.hubSettingsError')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.settings.autoArchiveSelect')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.settings.confirmModeSelect')),
          findsOneWidget,
        );
      },
    );
  });
}
