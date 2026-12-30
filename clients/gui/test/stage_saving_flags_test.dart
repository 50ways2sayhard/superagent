import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/decisions_stage.dart';
import 'package:superagent_gui/features/insights/ui/observability_stage.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_hooks_panel.dart';

import 'support/fake_transport.dart';

class _GatedMutationTransport extends FakeTransport {
  Completer<void>? saveHookGate;
  Completer<void>? retryHookRunGate;
  Completer<void>? promoteMemoryGate;
  Completer<void>? dismissPromotionGate;
  Completer<void>? retryHealthGate;
  Completer<void>? dismissHealthGate;
  Completer<void>? setPausedGate;
  Completer<void>? savePlanHookGate;

  @override
  Future<List<HookConfigView>> saveHook(
    HookConfigView hook, {
    String? renameFrom,
  }) async {
    final gate = saveHookGate;
    if (gate != null) {
      await gate.future;
    }
    return super.saveHook(hook, renameFrom: renameFrom);
  }

  @override
  Future<HookRunView> retryHookRun(String runId) async {
    final gate = retryHookRunGate;
    if (gate != null) {
      await gate.future;
    }
    return super.retryHookRun(runId);
  }

  @override
  Future<({MemoryEntryView source, MemoryEntryView promoted})> promoteMemory({
    required int id,
    String? scopeKind,
    String? scopeId,
    String? key,
    String? abstractText,
    String? content,
  }) async {
    final gate = promoteMemoryGate;
    if (gate != null) {
      await gate.future;
    }
    return super.promoteMemory(
      id: id,
      scopeKind: scopeKind,
      scopeId: scopeId,
      key: key,
      abstractText: abstractText,
      content: content,
    );
  }

  @override
  Future<MemoryEntryView> dismissMemoryPromotion(int id) async {
    final gate = dismissPromotionGate;
    if (gate != null) {
      await gate.future;
    }
    return super.dismissMemoryPromotion(id);
  }

  @override
  Future<void> retryHealthItem({required String kind, required int id}) async {
    final gate = retryHealthGate;
    if (gate != null) {
      await gate.future;
    }
    return super.retryHealthItem(kind: kind, id: id);
  }

  @override
  Future<void> dismissHealthItem({
    required String kind,
    required int id,
  }) async {
    final gate = dismissHealthGate;
    if (gate != null) {
      await gate.future;
    }
    return super.dismissHealthItem(kind: kind, id: id);
  }

  @override
  Future<void> setPaused({required bool pause, String? reason}) async {
    final gate = setPausedGate;
    if (gate != null) {
      await gate.future;
    }
    return super.setPaused(pause: pause, reason: reason);
  }

  @override
  Future<({List<ResolvedPlanHookView> hooks})> savePlanHook({
    required Object planRef,
    required String hookId,
    required String kind,
    String? baseHookId,
    String? name,
    bool? enabled,
    List<String>? on,
    int? priority,
    String? command,
    String? cwd,
    int? timeoutMs,
    String? visibility,
    Map<String, String>? vars,
  }) async {
    final gate = savePlanHookGate;
    if (gate != null) {
      await gate.future;
    }
    return super.savePlanHook(
      planRef: planRef,
      hookId: hookId,
      kind: kind,
      baseHookId: baseHookId,
      name: name,
      enabled: enabled,
      on: on,
      priority: priority,
      command: command,
      cwd: cwd,
      timeoutMs: timeoutMs,
      visibility: visibility,
      vars: vars,
    );
  }
}

HookConfigView _sampleHook() => const HookConfigView(
  id: 'clean-tmp',
  name: '清理临时目录',
  enabled: true,
  scope: 'global',
  on: ['plan.completed'],
  action: HookCommandActionView(command: 'rm -rf /tmp/demo'),
);

HookRunView _sampleFailedRun() => const HookRunView(
  id: 'hr_1',
  hookId: 'clean-tmp',
  hookName: '清理临时目录',
  sourceScope: 'global',
  event: 'plan.completed',
  entityId: '7',
  planId: 7,
  planSlug: 'demo-plan',
  command: 'rm -rf /tmp/demo',
  cwd: '/tmp/demo',
  status: 'failed',
  error: 'exit 1',
  logPath: '/tmp/.hooks/hr_1.log',
  durationMs: 1200,
);

MemoryEntryView _samplePromotionMemory() => const MemoryEntryView(
  id: 42,
  horizon: 'short',
  scopeKind: 'plan',
  scopeId: '7',
  trust: 'agent_note',
  key: 'ci.cache_policy',
  abstractText: 'Use offline pub cache in CI',
  status: 'active',
  sourceKind: 'agent',
  createdBy: 'coder',
  createdAt: 1700000000000,
  updatedAt: 1700000000000,
  promotionProposal: MemoryPromotionProposal(
    targetScopeKind: 'global',
    key: 'ci.cache_policy',
    abstractText: 'Use offline pub cache in CI',
    reason: 'Reusable across plans',
  ),
);

PlanDetailView _samplePlanWithHooks() => PlanDetailView(
  id: 7,
  slug: 'demo-plan',
  title: 'Demo Plan',
  status: PlanStatus.fromWire('active'),
  initiator: 'alice',
  hooks: const [
    ResolvedPlanHookView(
      id: 'plan-clean',
      name: '计划清理',
      sourceScope: 'plan',
      overridden: false,
      enabled: true,
      on: ['plan.completed'],
      priority: 10,
      command: './clean.sh',
      cwd: 'project',
      timeoutMs: 30000,
      visibility: 'summary',
      origin: 'user',
      approved: true,
      requiresApproval: false,
    ),
  ],
  targets: const [
    PlanTargetView(
      id: 1,
      planId: 7,
      key: 'ext-repo',
      path: '/tmp/ext-repo',
      kind: 'workspace',
    ),
  ],
  hookRuns: [_sampleFailedRun()],
);

Future<void> _connectBloc(ConnectionBloc connBloc) async {
  connBloc.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:7788',
      token: 'admin-token',
    ),
  );
  await connBloc.stream.firstWhere((s) => s.isConnected);
}

void main() {
  group('Stage-level saving flags in BLoCs', () {
    test('GovernanceBloc._onHookRunRetried toggles isSaving on success, error, and disconnect', () async {
      final fake = _GatedMutationTransport();
      fake.currentHooks = [_sampleHook()];
      fake.currentHookRuns = [_sampleFailedRun()];
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final gov = GovernanceBloc(connection: conn);
      addTearDown(() async {
        await gov.close();
        await conn.close();
      });

      await _connectBloc(conn);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(gov.state.isSaving, isFalse);

      // 1) Success path
      final successGate = Completer<void>();
      fake.retryHookRunGate = successGate;
      gov.add(const GovernanceHookRunRetried('hr_1'));
      await gov.stream.firstWhere((s) => s.isSaving);
      expect(gov.state.isSaving, isTrue);

      successGate.complete();
      await gov.stream.firstWhere((s) => !s.isSaving);
      expect(gov.state.isSaving, isFalse);

      // 2) Error path
      final errorGate = Completer<void>();
      fake.retryHookRunGate = errorGate;
      gov.add(const GovernanceHookRunRetried('hr_1'));
      await gov.stream.firstWhere((s) => s.isSaving);
      expect(gov.state.isSaving, isTrue);

      errorGate.completeError(
        const SuperAgentApiException(500, 'retry failed'),
      );
      await gov.stream.firstWhere((s) => !s.isSaving);
      expect(gov.state.isSaving, isFalse);

      // 3) Disconnect while in-flight resets isSaving and ignores late resolve
      final disconnectGate = Completer<void>();
      fake.retryHookRunGate = disconnectGate;
      gov.add(const GovernanceHookRunRetried('hr_1'));
      await gov.stream.firstWhere((s) => s.isSaving);
      conn.add(const ConnectionDisconnected());
      await gov.stream.firstWhere((s) => !s.isSaving);
      disconnectGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(gov.state.isSaving, isFalse);
    });

    test('InsightsBloc toggles isSaving for dismissMemoryPromotion, retryHealthItem, and dismissHealthItem', () async {
      final fake = _GatedMutationTransport();
      fake.currentMemories = [_samplePromotionMemory()];
      fake.currentStatus = const HubStatus(
        code: 1,
        items: [
          HubStatusItem(kind: 'effect_gave_up', id: 9, reason: 'failed'),
          HubStatusItem(kind: 'outbox_gave_up', id: 10, reason: 'failed'),
        ],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final insights = InsightsBloc(connection: conn);
      addTearDown(() async {
        await insights.close();
        await conn.close();
      });

      await _connectBloc(conn);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(insights.state.isSaving, isFalse);

      // 1) dismissMemoryPromotion success + error
      final dismissGate = Completer<void>();
      fake.dismissPromotionGate = dismissGate;
      insights.add(const InsightsMemoryPromotionDismissed(42));
      await insights.stream.firstWhere((s) => s.isSaving);
      expect(insights.state.isSaving, isTrue);
      dismissGate.complete();
      await insights.stream.firstWhere((s) => !s.isSaving);
      expect(insights.state.isSaving, isFalse);

      final dismissErrGate = Completer<void>();
      fake.dismissPromotionGate = dismissErrGate;
      insights.add(const InsightsMemoryPromotionDismissed(42));
      await insights.stream.firstWhere((s) => s.isSaving);
      dismissErrGate.completeError(
        const SuperAgentApiException(500, 'dismiss failed'),
      );
      await insights.stream.firstWhere((s) => !s.isSaving);
      expect(insights.state.isSaving, isFalse);

      // 2) retryHealthItem success + error
      final retryGate = Completer<void>();
      fake.retryHealthGate = retryGate;
      insights.add(const InsightsHealthItemRetried(kind: 'effect', id: 9));
      await insights.stream.firstWhere((s) => s.isSaving);
      expect(insights.state.isSaving, isTrue);
      retryGate.complete();
      await insights.stream.firstWhere((s) => !s.isSaving);
      expect(insights.state.isSaving, isFalse);

      final retryErrGate = Completer<void>();
      fake.retryHealthGate = retryErrGate;
      insights.add(const InsightsHealthItemRetried(kind: 'effect', id: 9));
      await insights.stream.firstWhere((s) => s.isSaving);
      retryErrGate.completeError(
        const SuperAgentApiException(500, 'retry failed'),
      );
      await insights.stream.firstWhere((s) => !s.isSaving);
      expect(insights.state.isSaving, isFalse);

      // 3) dismissHealthItem success + error + disconnect
      final dismissHealthGate = Completer<void>();
      fake.dismissHealthGate = dismissHealthGate;
      insights.add(const InsightsHealthItemDismissed(kind: 'outbox', id: 10));
      await insights.stream.firstWhere((s) => s.isSaving);
      expect(insights.state.isSaving, isTrue);
      dismissHealthGate.complete();
      await insights.stream.firstWhere((s) => !s.isSaving);
      expect(insights.state.isSaving, isFalse);

      final dismissHealthErrGate = Completer<void>();
      fake.dismissHealthGate = dismissHealthErrGate;
      insights.add(const InsightsHealthItemDismissed(kind: 'outbox', id: 10));
      await insights.stream.firstWhere((s) => s.isSaving);
      dismissHealthErrGate.completeError(
        const SuperAgentApiException(500, 'dismiss health failed'),
      );
      await insights.stream.firstWhere((s) => !s.isSaving);
      expect(insights.state.isSaving, isFalse);
      expect(insights.state.lastSaveAction, 'health.dismiss');

      final disconnectGate = Completer<void>();
      fake.retryHealthGate = disconnectGate;
      insights.add(const InsightsHealthItemRetried(kind: 'effect', id: 9));
      await insights.stream.firstWhere((s) => s.isSaving);
      conn.add(const ConnectionDisconnected());
      await insights.stream.firstWhere((s) => !s.isSaving);
      disconnectGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(insights.state.isSaving, isFalse);
    });

    test('PlansBloc._onPlanHookRunRetried toggles mutating on success, error, and disconnect', () async {
      final fake = _GatedMutationTransport();
      fake.currentPlans = [_samplePlanWithHooks()];
      fake.currentHookRuns = [_sampleFailedRun()];
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final plans = PlansBloc(connection: conn);
      addTearDown(() async {
        await plans.close();
        await conn.close();
      });

      await _connectBloc(conn);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(plans.state.mutating, isFalse);

      // 1) Success
      final okGate = Completer<void>();
      fake.retryHookRunGate = okGate;
      plans.add(const PlanHookRunRetried(runId: 'hr_1', planId: 7));
      await plans.stream.firstWhere((s) => s.mutating);
      expect(plans.state.mutating, isTrue);
      okGate.complete();
      await plans.stream.firstWhere((s) => !s.mutating);
      expect(plans.state.mutating, isFalse);

      // 2) Error
      final errGate = Completer<void>();
      fake.retryHookRunGate = errGate;
      plans.add(const PlanHookRunRetried(runId: 'hr_1', planId: 7));
      await plans.stream.firstWhere((s) => s.mutating);
      errGate.completeError(const SuperAgentApiException(500, 'boom'));
      await plans.stream.firstWhere((s) => !s.mutating);
      expect(plans.state.mutating, isFalse);

      // 3) Disconnect
      final discGate = Completer<void>();
      fake.retryHookRunGate = discGate;
      plans.add(const PlanHookRunRetried(runId: 'hr_1', planId: 7));
      await plans.stream.firstWhere((s) => s.mutating);
      conn.add(const ConnectionDisconnected());
      await plans.stream.firstWhere((s) => !s.mutating);
      discGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(plans.state.mutating, isFalse);
    });

    test('ConnectionBloc._onPauseToggled toggles isTogglingPause on success, error, duplicate call, and disconnect', () async {
      final fake = _GatedMutationTransport();
      fake.currentStatus = const HubStatus(
        code: 0,
        items: [HubStatusItem(kind: 'hub_paused', by: 'alice')],
      );
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      addTearDown(() async {
        await conn.close();
      });

      await _connectBloc(conn);
      expect(conn.state.isPaused, isTrue);
      expect(conn.state.isTogglingPause, isFalse);

      // 1) Success + duplicate event ignored while in-flight
      final okGate = Completer<void>();
      fake.setPausedGate = okGate;
      conn.add(const ConnectionPauseToggled());
      await conn.stream.firstWhere((s) => s.isTogglingPause);
      expect(conn.state.isTogglingPause, isTrue);
      conn.add(const ConnectionPauseToggled());
      await Future<void>.delayed(const Duration(milliseconds: 10));

      okGate.complete();
      await conn.stream.firstWhere((s) => !s.isTogglingPause);
      expect(conn.state.isTogglingPause, isFalse);
      expect(conn.state.isPaused, isFalse);
      expect(fake.calls.where((c) => c == 'resume').length, 1);

      // 2) Error path
      final errGate = Completer<void>();
      fake.setPausedGate = errGate;
      conn.add(const ConnectionPauseToggled());
      await conn.stream.firstWhere((s) => s.isTogglingPause);
      errGate.completeError(const SuperAgentApiException(500, 'pause failed'));
      await conn.stream.firstWhere((s) => !s.isTogglingPause);
      expect(conn.state.isTogglingPause, isFalse);
      expect(conn.state.errorMessage, isNotNull);

      // 3) Disconnect while in-flight
      final discGate = Completer<void>();
      fake.setPausedGate = discGate;
      conn.add(const ConnectionPauseToggled());
      await conn.stream.firstWhere((s) => s.isTogglingPause);
      conn.add(const ConnectionDisconnected());
      await conn.stream.firstWhere((s) => !s.isConnected);
      expect(conn.state.isTogglingPause, isFalse);
      discGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(conn.state.isTogglingPause, isFalse);
    });
  });

  group('Stage-level busy indicators and disabled buttons in UI', () {
    testWidgets(
      'HooksStage disables mutating buttons and shows spinner while saving, recovering on success and error',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _GatedMutationTransport();
        fake.currentHooks = [_sampleHook()];
        fake.currentHookRuns = [_sampleFailedRun()];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final gov = GovernanceBloc(connection: conn);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await gov.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: conn),
                    BlocProvider.value(value: gov),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, connState) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, govState) => HooksStage(
                              conn: connState,
                              gov: govState,
                              scrollController: scroll,
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        final createKey = const Key('shell.hooks.createButton');
        final testKey = const Key('shell.hooks.card.clean-tmp.test');
        final toggleKey = const Key('shell.hooks.card.clean-tmp.toggle');
        final editKey = const Key('shell.hooks.card.clean-tmp.edit');
        final deleteKey = const Key('shell.hooks.card.clean-tmp.delete');
        final retryKey = const Key('shell.hooks.run.hr_1.retry');
        final indicatorKey = const Key('shell.hooks.savingIndicator');

        expect(find.byKey(indicatorKey), findsNothing);
        expect(
          tester.widget<FButton>(find.byKey(toggleKey)).onPress,
          isNotNull,
        );

        // 1) Toggle hook -> disabled + spinner while in-flight -> recovers on success
        final saveGate = Completer<void>();
        fake.saveHookGate = saveGate;
        await tester.tap(find.byKey(toggleKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(indicatorKey), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(indicatorKey),
            matching: find.byType(FCircularProgress),
          ),
          findsOneWidget,
        );
        expect(tester.widget<FButton>(find.byKey(createKey)).onPress, isNull);
        expect(tester.widget<FButton>(find.byKey(toggleKey)).onPress, isNull);
        expect(tester.widget<FButton>(find.byKey(editKey)).onPress, isNull);
        expect(tester.widget<FButton>(find.byKey(deleteKey)).onPress, isNull);
        expect(tester.widget<FButton>(find.byKey(retryKey)).onPress, isNull);
        // Test button remains controlled by testingHookId, not isSaving.
        expect(tester.widget<FButton>(find.byKey(testKey)).onPress, isNotNull);

        saveGate.complete();
        await tester.pumpAndSettle();

        expect(find.byKey(indicatorKey), findsNothing);
        expect(
          tester.widget<FButton>(find.byKey(createKey)).onPress,
          isNotNull,
        );
        expect(
          tester.widget<FButton>(find.byKey(toggleKey)).onPress,
          isNotNull,
        );
        expect(tester.widget<FButton>(find.byKey(editKey)).onPress, isNotNull);
        expect(
          tester.widget<FButton>(find.byKey(deleteKey)).onPress,
          isNotNull,
        );
        expect(tester.widget<FButton>(find.byKey(retryKey)).onPress, isNotNull);

        // 2) Retry run fails -> disables while in-flight, recovers on error
        final retryErrGate = Completer<void>();
        fake.retryHookRunGate = retryErrGate;
        await tester.tap(find.byKey(retryKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(indicatorKey), findsOneWidget);
        expect(tester.widget<FButton>(find.byKey(retryKey)).onPress, isNull);
        expect(tester.widget<FButton>(find.byKey(toggleKey)).onPress, isNull);

        retryErrGate.completeError(
          const SuperAgentApiException(500, 'retry boom'),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(indicatorKey), findsNothing);
        expect(tester.widget<FButton>(find.byKey(retryKey)).onPress, isNotNull);
        expect(
          tester.widget<FButton>(find.byKey(toggleKey)).onPress,
          isNotNull,
        );
      },
    );

    testWidgets(
      'DecisionsStage disables memory promotion buttons and shows spinner while saving, recovering on success and error',
      (tester) async {
        final fake = _GatedMutationTransport();
        fake.currentMemories = [_samplePromotionMemory()];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(connection: conn);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await insights.close();
          await gov.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: conn),
                  BlocProvider.value(value: gov),
                  BlocProvider.value(value: insights),
                ],
                child: Scaffold(
                  body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                    builder: (_, connState) =>
                        BlocBuilder<GovernanceBloc, GovernanceState>(
                          builder: (_, govState) =>
                              BlocBuilder<InsightsBloc, InsightsState>(
                                builder: (_, insightsState) => DecisionsStage(
                                  conn: connState,
                                  gov: govState,
                                  insights: insightsState,
                                  scrollController: scroll,
                                ),
                              ),
                        ),
                  ),
                ),
              ),
            ),
          ),
        );

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        final createKey = const Key('shell.memories.openEditorButton');
        final dismissKey = const Key('shell.memories.dismissPromotion.42');
        final promoteKey = const Key('shell.memories.promote.42');
        final headerIndicator = const Key('shell.decisions.savingIndicator');
        final sectionIndicator = const Key(
          'shell.memories.pendingPromotions.savingIndicator',
        );

        expect(find.byKey(headerIndicator), findsNothing);
        expect(
          tester.widget<FButton>(find.byKey(dismissKey)).onPress,
          isNotNull,
        );
        expect(
          tester.widget<FButton>(find.byKey(promoteKey)).onPress,
          isNotNull,
        );

        // 1) Error path on dismiss keeps card visible and re-enables buttons
        final errGate = Completer<void>();
        fake.dismissPromotionGate = errGate;
        await tester.tap(find.byKey(dismissKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(headerIndicator), findsOneWidget);
        expect(find.byKey(sectionIndicator), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(headerIndicator),
            matching: find.byType(FCircularProgress),
          ),
          findsOneWidget,
        );
        expect(tester.widget<FButton>(find.byKey(createKey)).onPress, isNull);
        expect(tester.widget<FButton>(find.byKey(dismissKey)).onPress, isNull);
        expect(tester.widget<FButton>(find.byKey(promoteKey)).onPress, isNull);

        errGate.completeError(
          const SuperAgentApiException(500, 'dismiss failed'),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(headerIndicator), findsNothing);
        expect(
          tester.widget<FButton>(find.byKey(createKey)).onPress,
          isNotNull,
        );
        expect(
          tester.widget<FButton>(find.byKey(dismissKey)).onPress,
          isNotNull,
        );
        expect(
          tester.widget<FButton>(find.byKey(promoteKey)).onPress,
          isNotNull,
        );

        // 2) Success path on promote disables while in-flight and clears spinner
        final okGate = Completer<void>();
        fake.promoteMemoryGate = okGate;
        await tester.tap(find.byKey(promoteKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(headerIndicator), findsOneWidget);
        expect(tester.widget<FButton>(find.byKey(promoteKey)).onPress, isNull);

        okGate.complete();
        await tester.pumpAndSettle();

        expect(find.byKey(headerIndicator), findsNothing);
        expect(
          tester.widget<FButton>(find.byKey(createKey)).onPress,
          isNotNull,
        );
      },
    );

    testWidgets(
      'ObservabilityStage disables resume hub, health retry, and dismiss buttons with inline spinners',
      (tester) async {
        final fake = _GatedMutationTransport();
        fake.currentStatus = const HubStatus(
          code: 1,
          items: [
            HubStatusItem(kind: 'hub_paused', by: 'alice', reason: 'maint'),
            HubStatusItem(kind: 'effect_gave_up', id: 9, reason: 'boom'),
          ],
        );
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final insights = InsightsBloc(connection: conn);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await insights.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: conn),
                  BlocProvider.value(value: insights),
                ],
                child: Scaffold(
                  body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                    builder: (_, connState) =>
                        BlocBuilder<InsightsBloc, InsightsState>(
                          builder: (_, insightsState) => ObservabilityStage(
                            conn: connState,
                            insights: insightsState,
                            scrollController: scroll,
                            initialTab: ObservabilitySubTab.health,
                          ),
                        ),
                  ),
                ),
              ),
            ),
          ),
        );

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        final resumeKey = const Key('shell.health.resumeHub');
        final retryKey = const Key('shell.health.retry.9');
        final dismissKey = const Key('shell.health.dismiss.9');
        final healthIndicator = const Key(
          'shell.observability.healthSavingIndicator',
        );

        expect(find.byKey(healthIndicator), findsNothing);
        expect(
          tester.widget<FButton>(find.byKey(resumeKey)).onPress,
          isNotNull,
        );
        expect(tester.widget<FButton>(find.byKey(retryKey)).onPress, isNotNull);
        expect(
          tester.widget<FButton>(find.byKey(dismissKey)).onPress,
          isNotNull,
        );

        // 1) Resume hub error -> disables & shows spinner inside button, then recovers
        final pauseErrGate = Completer<void>();
        fake.setPausedGate = pauseErrGate;
        await tester.tap(find.byKey(resumeKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(tester.widget<FButton>(find.byKey(resumeKey)).onPress, isNull);
        expect(
          find.descendant(
            of: find.byKey(resumeKey),
            matching: find.byType(FCircularProgress),
          ),
          findsOneWidget,
        );
        expect(find.text('恢复中…'), findsOneWidget);

        pauseErrGate.completeError(
          const SuperAgentApiException(500, 'resume failed'),
        );
        await tester.pumpAndSettle();

        expect(
          tester.widget<FButton>(find.byKey(resumeKey)).onPress,
          isNotNull,
        );
        expect(find.text('恢复运行'), findsOneWidget);

        // 2) Health retry error -> disables retry & dismiss + shows section spinner -> recovers
        final retryErrGate = Completer<void>();
        fake.retryHealthGate = retryErrGate;
        await tester.tap(find.byKey(retryKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(healthIndicator), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(healthIndicator),
            matching: find.byType(FCircularProgress),
          ),
          findsOneWidget,
        );
        expect(tester.widget<FButton>(find.byKey(retryKey)).onPress, isNull);
        expect(tester.widget<FButton>(find.byKey(dismissKey)).onPress, isNull);

        retryErrGate.completeError(
          const SuperAgentApiException(500, 'retry failed'),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(healthIndicator), findsNothing);
        expect(tester.widget<FButton>(find.byKey(retryKey)).onPress, isNotNull);
        expect(
          tester.widget<FButton>(find.byKey(dismissKey)).onPress,
          isNotNull,
        );

        // 3) Health retry success -> clears busy indicator
        final retryOkGate = Completer<void>();
        fake.retryHealthGate = retryOkGate;
        await tester.tap(find.byKey(retryKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(healthIndicator), findsOneWidget);
        retryOkGate.complete();
        await tester.pumpAndSettle();

        expect(find.byKey(healthIndicator), findsNothing);
      },
    );

    testWidgets(
      'PlanHooksPanel disables hook, target, and retry buttons and shows spinner while mutating',
      (tester) async {
        final fake = _GatedMutationTransport();
        final samplePlan = _samplePlanWithHooks();
        fake.currentPlans = [samplePlan];
        fake.currentHookRuns = [_sampleFailedRun()];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final plans = PlansBloc(connection: conn);

        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await plans.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: FTheme(
              data: systemCjkLightDesktopTheme,
              child: MultiBlocProvider(
                providers: [
                  BlocProvider.value(value: conn),
                  BlocProvider.value(value: plans),
                ],
                child: Scaffold(
                  body: PlanHooksPanel(
                    plan: samplePlan,
                    onOpenHooksSettings: () {},
                  ),
                ),
              ),
            ),
          ),
        );

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        final indicatorKey = const Key('plans.hooks.savingIndicator');
        final settingsKey = const Key('plans.hooks.openSettings');
        final addHookKey = const Key('plans.hooks.addButton');
        final toggleHookKey = const Key('plans.hooks.toggle.plan-clean');
        final deleteHookKey = const Key('plans.hooks.delete.plan-clean');
        final addTargetKey = const Key('plans.targets.addButton');
        final deleteTargetKey = const Key('plans.targets.delete.ext-repo');
        final retryRunKey = const Key('plans.hooks.run.hr_1.retry');

        expect(find.byKey(indicatorKey), findsNothing);
        expect(
          tester.widget<FButton>(find.byKey(toggleHookKey)).onPress,
          isNotNull,
        );

        // 1) Toggle hook -> disables all mutating controls + shows spinner -> recovers on success
        final saveGate = Completer<void>();
        fake.savePlanHookGate = saveGate;
        await tester.tap(find.byKey(toggleHookKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(indicatorKey), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(indicatorKey),
            matching: find.byType(FCircularProgress),
          ),
          findsOneWidget,
        );
        expect(tester.widget<FButton>(find.byKey(addHookKey)).onPress, isNull);
        expect(
          tester.widget<FButton>(find.byKey(toggleHookKey)).onPress,
          isNull,
        );
        expect(
          tester.widget<FButton>(find.byKey(deleteHookKey)).onPress,
          isNull,
        );
        expect(
          tester.widget<FButton>(find.byKey(addTargetKey)).onPress,
          isNull,
        );
        expect(
          tester.widget<FButton>(find.byKey(deleteTargetKey)).onPress,
          isNull,
        );
        expect(tester.widget<FButton>(find.byKey(retryRunKey)).onPress, isNull);
        // Read-only navigation button stays enabled.
        expect(
          tester.widget<FButton>(find.byKey(settingsKey)).onPress,
          isNotNull,
        );

        saveGate.complete();
        await tester.pumpAndSettle();

        expect(find.byKey(indicatorKey), findsNothing);
        expect(
          tester.widget<FButton>(find.byKey(toggleHookKey)).onPress,
          isNotNull,
        );
        expect(
          tester.widget<FButton>(find.byKey(retryRunKey)).onPress,
          isNotNull,
        );

        // 2) Retry hook run fails -> disables while in-flight, recovers on error
        final retryErrGate = Completer<void>();
        fake.retryHookRunGate = retryErrGate;
        await tester.tap(find.byKey(retryRunKey));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byKey(indicatorKey), findsOneWidget);
        expect(tester.widget<FButton>(find.byKey(retryRunKey)).onPress, isNull);
        expect(
          tester.widget<FButton>(find.byKey(deleteTargetKey)).onPress,
          isNull,
        );

        retryErrGate.completeError(
          const SuperAgentApiException(500, 'retry failed'),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(indicatorKey), findsNothing);
        expect(
          tester.widget<FButton>(find.byKey(retryRunKey)).onPress,
          isNotNull,
        );
        expect(
          tester.widget<FButton>(find.byKey(deleteTargetKey)).onPress,
          isNotNull,
        );
      },
    );
  });
}
