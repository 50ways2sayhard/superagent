import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/cards/inline_plan_card.dart';
import 'package:superagent_gui/features/conversation/ui/cards/inline_plan_notice_card.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_accept_hooks_dialog.dart';

import 'support/fake_transport.dart';

const _sampleCompletedHooks = [
  ResolvedPlanHookView(
    id: 'proj-clean',
    name: '项目清理',
    sourceScope: 'project',
    enabled: true,
    on: ['plan.completed'],
    command: './clean.sh',
    origin: 'user',
    approved: true,
    requiresApproval: false,
  ),
  ResolvedPlanHookView(
    id: 'agent-clean',
    name: 'Agent 清理',
    sourceScope: 'plan',
    enabled: true,
    on: ['plan.completed'],
    command: 'rm -rf /tmp/agent',
    origin: 'agent',
    approved: false,
    requiresApproval: true,
  ),
];

PlanDetailView _makePlan({
  int id = 31,
  String slug = 'hook-gate-plan',
  String title = 'Hook Gate Plan',
  List<ResolvedPlanHookView> hooks = const [],
}) => PlanDetailView(
  id: id,
  slug: slug,
  title: title,
  status: PlanStatus.pendingAcceptance,
  initiator: 'alice',
  stepCount: 1,
  expandedStepCount: 1,
  completedTaskCount: 1,
  totalTaskCount: 1,
  updatedAt: 9000,
  hooks: hooks,
);

class _AcceptGateTransport extends FakeTransport {
  int planDetailCallCount = 0;
  Object? planDetailError;
  Completer<PlanDetailView>? planDetailCompleter;
  final List<
    ({
      Object planRef,
      List<String> skipHookIds,
      List<String> approvedPlanHookIds,
    })
  >
  acceptedCalls = [];

  @override
  Future<PlanDetailView> planDetail(
    Object planRef, {
    bool includeArtifactBodies = false,
  }) async {
    planDetailCallCount++;
    if (planDetailError != null) {
      throw planDetailError!;
    }
    if (planDetailCompleter != null) {
      return planDetailCompleter!.future;
    }
    return super.planDetail(
      planRef,
      includeArtifactBodies: includeArtifactBodies,
    );
  }

  @override
  Future<PlanDetailView> acceptPlan(
    Object planRef, {
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  }) async {
    acceptedCalls.add((
      planRef: planRef,
      skipHookIds: List<String>.from(skipHookIds ?? const []),
      approvedPlanHookIds: List<String>.from(approvedPlanHookIds ?? const []),
    ));
    return super.acceptPlan(
      planRef,
      skipHookIds: skipHookIds,
      approvedPlanHookIds: approvedPlanHookIds,
    );
  }
}

Future<
  ({
    ConnectionBloc connBloc,
    PlansBloc plansBloc,
    _AcceptGateTransport transport,
  })
>
_setupConnected({
  required List<PlanDetailView> plans,
  bool isAdmin = true,
  Object? planDetailError,
  Completer<PlanDetailView>? planDetailCompleter,
}) async {
  SharedPreferences.setMockInitialValues({});
  final storage = ConnectionStorage(await SharedPreferences.getInstance());
  final transport = _AcceptGateTransport()
    ..user = HubUser(login: isAdmin ? 'admin' : 'alice', admin: isAdmin)
    ..currentPlans = List<PlanDetailView>.from(plans)
    ..planDetailError = planDetailError
    ..planDetailCompleter = planDetailCompleter;
  final connBloc = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => transport,
    storage: storage,
  );
  final plansBloc = PlansBloc(connection: connBloc);
  connBloc.add(
    ConnectionRequested(
      hubUrl: 'http://127.0.0.1:7788',
      token: isAdmin ? 'admin-token' : 'member-token',
    ),
  );
  return (connBloc: connBloc, plansBloc: plansBloc, transport: transport);
}

Widget _wrapWithProviders({
  required ConnectionBloc connBloc,
  required PlansBloc plansBloc,
  required Widget child,
}) {
  return MaterialApp(
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: MultiBlocProvider(
        providers: [
          BlocProvider.value(value: connBloc),
          BlocProvider.value(value: plansBloc),
        ],
        child: Scaffold(body: Center(child: child)),
      ),
    ),
  );
}

void main() {
  group('confirmAndAcceptPlanById', () {
    testWidgets(
      'reuses bloc.state.detail when planId matches without fetching',
      (tester) async {
        final plan = _makePlan(
          id: 41,
          slug: 'cached-detail',
          hooks: _sampleCompletedHooks,
        );
        final (:connBloc, :plansBloc, :transport) = await _setupConnected(
          plans: [plan],
        );
        addTearDown(() async {
          await plansBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          _wrapWithProviders(
            connBloc: connBloc,
            plansBloc: plansBloc,
            child: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => confirmAndAcceptPlanById(ctx, plan.id),
                child: const Text('ACCEPT'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Load detail into PlansBloc.state.detail first.
        plansBloc.add(PlanSelected(plan.id));
        await tester.pumpAndSettle();
        expect(plansBloc.state.detail?.id, plan.id);
        final callsBefore = transport.planDetailCallCount;

        await tester.tap(find.text('ACCEPT'));
        await tester.pumpAndSettle();

        expect(transport.planDetailCallCount, callsBefore);
        expect(
          find.byKey(const Key('plans.accept.hook.proj-clean')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('plans.accept.confirm')));
        await tester.pumpAndSettle();

        expect(transport.acceptedCalls, hasLength(1));
        expect(transport.acceptedCalls.single.skipHookIds, ['agent-clean']);
        expect(transport.acceptedCalls.single.approvedPlanHookIds, isEmpty);
      },
    );

    testWidgets(
      'deduplicates rapid double-clicks while planDetail fetch is in flight',
      (tester) async {
        final completer = Completer<PlanDetailView>();
        final plan = _makePlan(
          id: 42,
          slug: 'dedup-plan',
          hooks: _sampleCompletedHooks,
        );
        final (:connBloc, :plansBloc, :transport) = await _setupConnected(
          plans: [plan],
          planDetailCompleter: completer,
        );
        addTearDown(() async {
          await plansBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          _wrapWithProviders(
            connBloc: connBloc,
            plansBloc: plansBloc,
            child: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => confirmAndAcceptPlanById(ctx, plan.id),
                child: const Text('ACCEPT'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Tap twice while the first detail fetch is still pending.
        await tester.tap(find.text('ACCEPT'));
        await tester.pump();
        await tester.tap(find.text('ACCEPT'));
        await tester.pump();

        expect(transport.planDetailCallCount, 1);

        completer.complete(plan);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.accept.confirm')), findsOneWidget);
        await tester.tap(find.byKey(const Key('plans.accept.confirm')));
        await tester.pumpAndSettle();
        expect(transport.acceptedCalls, hasLength(1));
      },
    );

    testWidgets(
      'aborts safely if BuildContext unmounts while fetchPlanDetail is pending',
      (tester) async {
        final completer = Completer<PlanDetailView>();
        final plan = _makePlan(
          id: 43,
          slug: 'unmount-plan',
          hooks: _sampleCompletedHooks,
        );
        final (:connBloc, :plansBloc, :transport) = await _setupConnected(
          plans: [plan],
          planDetailCompleter: completer,
        );
        addTearDown(() async {
          await plansBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          _wrapWithProviders(
            connBloc: connBloc,
            plansBloc: plansBloc,
            child: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => confirmAndAcceptPlanById(ctx, plan.id),
                child: const Text('ACCEPT'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('ACCEPT'));
        await tester.pump();

        // Unmount the subtree before the fetch resolves.
        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        completer.complete(plan);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.accept.confirm')), findsNothing);
        expect(transport.acceptedCalls, isEmpty);
      },
    );

    testWidgets(
      'fails closed and reports error when fetchPlanDetail returns null (disconnected)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final transport = _AcceptGateTransport();
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => transport,
          storage: storage,
        );
        final plansBloc = PlansBloc(connection: connBloc);
        addTearDown(() async {
          await plansBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          _wrapWithProviders(
            connBloc: connBloc,
            plansBloc: plansBloc,
            child: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () => confirmAndAcceptPlanById(ctx, 99),
                child: const Text('ACCEPT'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('ACCEPT'));
        await tester.pumpAndSettle();

        expect(connBloc.state.errorMessage, isNotNull);
        expect(connBloc.state.errorMessage, contains('加载计划详情失败'));
        expect(transport.acceptedCalls, isEmpty);
      },
    );
  });

  group('InlinePlanCard accept hook gate', () {
    PlanCardMeta makeCard(PlanDetailView plan) => PlanCardMeta(
      planId: plan.id,
      slug: plan.slug,
      title: plan.title,
      status: PlanStatus.pendingAcceptance,
      version: 1,
      stepCount: 1,
    );

    testWidgets(
      'opens hook preview dialog for hook-enabled plan and forwards skipHookIds & approvedPlanHookIds for admin',
      (tester) async {
        final plan = _makePlan(
          id: 51,
          slug: 'card-hooks-admin',
          hooks: _sampleCompletedHooks,
        );
        final (:connBloc, :plansBloc, :transport) = await _setupConnected(
          plans: [plan],
          isAdmin: true,
        );
        addTearDown(() async {
          await plansBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          _wrapWithProviders(
            connBloc: connBloc,
            plansBloc: plansBloc,
            child: InlinePlanCard(card: makeCard(plan)),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.planCard.accept.card-hooks-admin')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(PlanHookPreviewChecklist), findsOneWidget);
        await tester.tap(find.text('项目清理'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Agent 清理'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.accept.confirm')));
        await tester.pumpAndSettle();

        expect(transport.acceptedCalls, hasLength(1));
        expect(transport.acceptedCalls.single.skipHookIds, ['proj-clean']);
        expect(transport.acceptedCalls.single.approvedPlanHookIds, [
          'agent-clean',
        ]);
      },
    );

    testWidgets(
      'blocks agent hook approval for non-admin user and adds it to skipHookIds',
      (tester) async {
        final plan = _makePlan(
          id: 52,
          slug: 'card-hooks-member',
          hooks: _sampleCompletedHooks,
        );
        final (:connBloc, :plansBloc, :transport) = await _setupConnected(
          plans: [plan],
          isAdmin: false,
        );
        addTearDown(() async {
          await plansBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          _wrapWithProviders(
            connBloc: connBloc,
            plansBloc: plansBloc,
            child: InlinePlanCard(card: makeCard(plan)),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.planCard.accept.card-hooks-member')),
        );
        await tester.pumpAndSettle();

        final agentCheckbox = tester.widget<SaCheckbox>(
          find.byKey(const Key('plans.accept.hook.agent-clean.checkbox')),
        );
        expect(agentCheckbox.enabled, isFalse);
        expect(agentCheckbox.value, isFalse);
        expect(
          find.byKey(const Key('plans.accept.hook.agent-clean.adminOnlyHint')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('plans.accept.confirm')));
        await tester.pumpAndSettle();

        expect(transport.acceptedCalls, hasLength(1));
        expect(transport.acceptedCalls.single.skipHookIds, ['agent-clean']);
        expect(transport.acceptedCalls.single.approvedPlanHookIds, isEmpty);
      },
    );

    testWidgets('passes straight through for hook-free plan without dialog', (
      tester,
    ) async {
      final plan = _makePlan(id: 53, slug: 'card-no-hooks');
      final (:connBloc, :plansBloc, :transport) = await _setupConnected(
        plans: [plan],
      );
      addTearDown(() async {
        await plansBloc.close();
        await connBloc.close();
      });

      await tester.pumpWidget(
        _wrapWithProviders(
          connBloc: connBloc,
          plansBloc: plansBloc,
          child: InlinePlanCard(card: makeCard(plan)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.planCard.accept.card-no-hooks')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PlanHookPreviewChecklist), findsNothing);
      expect(transport.acceptedCalls, hasLength(1));
      expect(transport.acceptedCalls.single.planRef, 53);
    });

    testWidgets('fails closed and reports error when planDetail lookup fails', (
      tester,
    ) async {
      final plan = _makePlan(
        id: 54,
        slug: 'card-detail-fail',
        hooks: _sampleCompletedHooks,
      );
      final (:connBloc, :plansBloc, :transport) = await _setupConnected(
        plans: [plan],
        planDetailError: const SuperAgentApiException(
          503,
          'plan detail unavailable',
        ),
      );
      addTearDown(() async {
        await plansBloc.close();
        await connBloc.close();
      });

      await tester.pumpWidget(
        _wrapWithProviders(
          connBloc: connBloc,
          plansBloc: plansBloc,
          child: InlinePlanCard(card: makeCard(plan)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.planCard.accept.card-detail-fail')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PlanHookPreviewChecklist), findsNothing);
      expect(transport.acceptedCalls, isEmpty);
      expect(connBloc.state.errorMessage, isNotNull);
      expect(connBloc.state.errorMessage, contains('plan detail unavailable'));
    });
  });

  group('InlinePlanNoticeCard accept hook gate', () {
    PlanNoticeMeta makeNotice(PlanDetailView plan) => PlanNoticeMeta(
      planId: plan.id,
      slug: plan.slug,
      title: plan.title,
      status: PlanStatus.pendingAcceptance,
      noticeKind: 'pending_acceptance',
      summary: 'Ready for acceptance',
      completedTaskCount: 1,
      totalTaskCount: 1,
    );

    testWidgets(
      'opens hook preview dialog for hook-enabled plan and forwards skipHookIds & approvedPlanHookIds for admin',
      (tester) async {
        final plan = _makePlan(
          id: 61,
          slug: 'notice-hooks-admin',
          hooks: _sampleCompletedHooks,
        );
        final (:connBloc, :plansBloc, :transport) = await _setupConnected(
          plans: [plan],
          isAdmin: true,
        );
        addTearDown(() async {
          await plansBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          _wrapWithProviders(
            connBloc: connBloc,
            plansBloc: plansBloc,
            child: InlinePlanNoticeCard(notice: makeNotice(plan)),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.planNotice.accept.notice-hooks-admin')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(PlanHookPreviewChecklist), findsOneWidget);
        await tester.tap(find.text('项目清理'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Agent 清理'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.accept.confirm')));
        await tester.pumpAndSettle();

        expect(transport.acceptedCalls, hasLength(1));
        expect(transport.acceptedCalls.single.skipHookIds, ['proj-clean']);
        expect(transport.acceptedCalls.single.approvedPlanHookIds, [
          'agent-clean',
        ]);
      },
    );

    testWidgets(
      'blocks agent hook approval for non-admin user and adds it to skipHookIds',
      (tester) async {
        final plan = _makePlan(
          id: 62,
          slug: 'notice-hooks-member',
          hooks: _sampleCompletedHooks,
        );
        final (:connBloc, :plansBloc, :transport) = await _setupConnected(
          plans: [plan],
          isAdmin: false,
        );
        addTearDown(() async {
          await plansBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          _wrapWithProviders(
            connBloc: connBloc,
            plansBloc: plansBloc,
            child: InlinePlanNoticeCard(notice: makeNotice(plan)),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.planNotice.accept.notice-hooks-member')),
        );
        await tester.pumpAndSettle();

        final agentCheckbox = tester.widget<SaCheckbox>(
          find.byKey(const Key('plans.accept.hook.agent-clean.checkbox')),
        );
        expect(agentCheckbox.enabled, isFalse);
        expect(agentCheckbox.value, isFalse);
        expect(
          find.byKey(const Key('plans.accept.hook.agent-clean.adminOnlyHint')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('plans.accept.confirm')));
        await tester.pumpAndSettle();

        expect(transport.acceptedCalls, hasLength(1));
        expect(transport.acceptedCalls.single.skipHookIds, ['agent-clean']);
        expect(transport.acceptedCalls.single.approvedPlanHookIds, isEmpty);
      },
    );

    testWidgets('passes straight through for hook-free plan without dialog', (
      tester,
    ) async {
      final plan = _makePlan(id: 63, slug: 'notice-no-hooks');
      final (:connBloc, :plansBloc, :transport) = await _setupConnected(
        plans: [plan],
      );
      addTearDown(() async {
        await plansBloc.close();
        await connBloc.close();
      });

      await tester.pumpWidget(
        _wrapWithProviders(
          connBloc: connBloc,
          plansBloc: plansBloc,
          child: InlinePlanNoticeCard(notice: makeNotice(plan)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.planNotice.accept.notice-no-hooks')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PlanHookPreviewChecklist), findsNothing);
      expect(transport.acceptedCalls, hasLength(1));
      expect(transport.acceptedCalls.single.planRef, 63);
    });

    testWidgets('fails closed and reports error when planDetail lookup fails', (
      tester,
    ) async {
      final plan = _makePlan(
        id: 64,
        slug: 'notice-detail-fail',
        hooks: _sampleCompletedHooks,
      );
      final (:connBloc, :plansBloc, :transport) = await _setupConnected(
        plans: [plan],
        planDetailError: const SuperAgentApiException(
          503,
          'notice detail failed',
        ),
      );
      addTearDown(() async {
        await plansBloc.close();
        await connBloc.close();
      });

      await tester.pumpWidget(
        _wrapWithProviders(
          connBloc: connBloc,
          plansBloc: plansBloc,
          child: InlinePlanNoticeCard(notice: makeNotice(plan)),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const Key('shell.planNotice.accept.notice-detail-fail')),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PlanHookPreviewChecklist), findsNothing);
      expect(transport.acceptedCalls, isEmpty);
      expect(connBloc.state.errorMessage, isNotNull);
      expect(connBloc.state.errorMessage, contains('notice detail failed'));
    });
  });

  group('ActivePlansComposerStrip (CenterStagePane) accept hook gate', () {
    Future<({ConnectionBloc conn, _AcceptGateTransport transport})>
    pumpShellApp(
      WidgetTester tester, {
      required PlanDetailView plan,
      bool isAdmin = true,
      Object? planDetailError,
    }) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final transport = _AcceptGateTransport()
        ..user = HubUser(login: isAdmin ? 'admin' : 'alice', admin: isAdmin)
        ..currentPlans = [plan]
        ..planDetailError = planDetailError;
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
        storage: storage,
      );
      addTearDown(conn.close);
      conn.add(
        ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: isAdmin ? 'admin-token' : 'member-token',
        ),
      );
      await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
      await tester.pumpAndSettle();
      return (conn: conn, transport: transport);
    }

    testWidgets(
      'opens hook preview dialog for hook-enabled plan and forwards skipHookIds & approvedPlanHookIds for admin',
      (tester) async {
        final plan = _makePlan(
          id: 71,
          slug: 'strip-hooks-admin',
          hooks: _sampleCompletedHooks,
        );
        final (:conn, :transport) = await pumpShellApp(
          tester,
          plan: plan,
          isAdmin: true,
        );

        await tester.tap(
          find.byKey(
            const Key('shell.composer.activePlan.accept.strip-hooks-admin'),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(PlanHookPreviewChecklist), findsOneWidget);
        await tester.tap(find.text('项目清理'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Agent 清理'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.accept.confirm')));
        await tester.pumpAndSettle();

        expect(conn.state.errorMessage, isNull);
        expect(transport.acceptedCalls, hasLength(1));
        expect(transport.acceptedCalls.single.skipHookIds, ['proj-clean']);
        expect(transport.acceptedCalls.single.approvedPlanHookIds, [
          'agent-clean',
        ]);
      },
    );

    testWidgets(
      'blocks agent hook approval for non-admin user and adds it to skipHookIds',
      (tester) async {
        final plan = _makePlan(
          id: 72,
          slug: 'strip-hooks-member',
          hooks: _sampleCompletedHooks,
        );
        final (:conn, :transport) = await pumpShellApp(
          tester,
          plan: plan,
          isAdmin: false,
        );

        await tester.tap(
          find.byKey(
            const Key('shell.composer.activePlan.accept.strip-hooks-member'),
          ),
        );
        await tester.pumpAndSettle();

        final agentCheckbox = tester.widget<SaCheckbox>(
          find.byKey(const Key('plans.accept.hook.agent-clean.checkbox')),
        );
        expect(agentCheckbox.enabled, isFalse);
        expect(agentCheckbox.value, isFalse);
        expect(
          find.byKey(const Key('plans.accept.hook.agent-clean.adminOnlyHint')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('plans.accept.confirm')));
        await tester.pumpAndSettle();

        expect(conn.state.errorMessage, isNull);
        expect(transport.acceptedCalls, hasLength(1));
        expect(transport.acceptedCalls.single.skipHookIds, ['agent-clean']);
        expect(transport.acceptedCalls.single.approvedPlanHookIds, isEmpty);
      },
    );

    testWidgets('passes straight through for hook-free plan without dialog', (
      tester,
    ) async {
      final plan = _makePlan(id: 73, slug: 'strip-no-hooks');
      final (:conn, :transport) = await pumpShellApp(tester, plan: plan);

      await tester.tap(
        find.byKey(
          const Key('shell.composer.activePlan.accept.strip-no-hooks'),
        ),
      );
      await tester.pumpAndSettle();

      expect(conn.state.errorMessage, isNull);
      expect(find.byType(PlanHookPreviewChecklist), findsNothing);
      expect(transport.acceptedCalls, hasLength(1));
      expect(transport.acceptedCalls.single.planRef, 73);
    });

    testWidgets('fails closed and reports error when planDetail lookup fails', (
      tester,
    ) async {
      final plan = _makePlan(
        id: 74,
        slug: 'strip-detail-fail',
        hooks: _sampleCompletedHooks,
      );
      final (:conn, :transport) = await pumpShellApp(
        tester,
        plan: plan,
        planDetailError: const SuperAgentApiException(
          503,
          'strip detail failed',
        ),
      );

      await tester.tap(
        find.byKey(
          const Key('shell.composer.activePlan.accept.strip-detail-fail'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(PlanHookPreviewChecklist), findsNothing);
      expect(transport.acceptedCalls, isEmpty);
      expect(conn.state.errorMessage, isNotNull);
      expect(conn.state.errorMessage, contains('strip detail failed'));
    });
  });
}
