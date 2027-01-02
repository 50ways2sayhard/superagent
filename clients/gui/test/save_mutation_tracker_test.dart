import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/save_mutation_tracker.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/shared/main_session_activation_form.dart';
import 'package:superagent_gui/features/governance/ui/stages/main_session_stage.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/decisions_stage.dart';
import 'package:superagent_gui/features/insights/ui/memory_editor_dialog.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_editor_dialog.dart';
import 'package:superagent_ui/superagent_ui.dart';

import 'support/fake_transport.dart';

class _ControllableResetTransport extends FakeTransport {
  _ControllableResetTransport({
    super.mainSessionConfigurable = true,
    super.initialMainSessionModel,
  }) : super(user: const HubUser(login: 'alice', admin: true));

  Completer<List<HookConfigView>>? pendingSaveHook;
  Completer<PlanDetailView>? pendingCreatePlan;
  Completer<({MemoryEntryView source, MemoryEntryView promoted})>?
  pendingPromoteMemory;
  Completer<DecisionLogEntryView>? pendingUpdateDecision;
  Completer<MemoryEntryView>? pendingSaveMemory;
  Completer<({MainSessionModelView? model, bool configurable})>?
  pendingSaveMainSession;
  Completer<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >?
  pendingActivateMainSession;

  @override
  Future<List<HookConfigView>> saveHook(
    HookConfigView hook, {
    String? renameFrom,
  }) async {
    final pending = pendingSaveHook;
    if (pending != null) {
      pendingSaveHook = null;
      return pending.future;
    }
    return super.saveHook(hook, renameFrom: renameFrom);
  }

  @override
  Future<PlanDetailView> createPlan({
    required String title,
    String? slug,
    String? summary,
    String? bodyMarkdown,
    String? project,
    String? orchestratorRoleId,
    String? orchestratorRole,
    bool syncToProjectFile = false,
    List<PlanStepInput>? steps,
  }) async {
    final pending = pendingCreatePlan;
    if (pending != null) {
      pendingCreatePlan = null;
      return pending.future;
    }
    return super.createPlan(
      title: title,
      slug: slug,
      summary: summary,
      bodyMarkdown: bodyMarkdown,
      project: project,
      orchestratorRoleId: orchestratorRoleId,
      orchestratorRole: orchestratorRole,
      syncToProjectFile: syncToProjectFile,
      steps: steps,
    );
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
    final pending = pendingPromoteMemory;
    if (pending != null) {
      pendingPromoteMemory = null;
      return pending.future;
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
  Future<DecisionLogEntryView> updateDecisionLog({
    required int id,
    String? kind,
    String? topic,
    String? quote,
    String? scope,
  }) async {
    final pending = pendingUpdateDecision;
    if (pending != null) {
      pendingUpdateDecision = null;
      return pending.future;
    }
    return super.updateDecisionLog(
      id: id,
      kind: kind,
      topic: topic,
      quote: quote,
      scope: scope,
    );
  }

  @override
  Future<MemoryEntryView> saveMemory({
    int? id,
    String? horizon,
    required String scopeKind,
    String? scopeId,
    String? trust,
    required String key,
    required String abstractText,
    String? content,
  }) async {
    final pending = pendingSaveMemory;
    if (pending != null) {
      pendingSaveMemory = null;
      return pending.future;
    }
    return super.saveMemory(
      id: id,
      horizon: horizon,
      scopeKind: scopeKind,
      scopeId: scopeId,
      trust: trust,
      key: key,
      abstractText: abstractText,
      content: content,
    );
  }

  @override
  Future<({MainSessionModelView? model, bool configurable})>
  saveMainSessionModel(MainSessionModelView model) async {
    final pending = pendingSaveMainSession;
    if (pending != null) {
      pendingSaveMainSession = null;
      return pending.future;
    }
    return super.saveMainSessionModel(model);
  }

  @override
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  activateMainSession({
    required String provider,
    required String modelId,
    String? apiKey,
    String? baseUrl,
    String? api,
    String? thinkingLevel,
  }) async {
    final pending = pendingActivateMainSession;
    if (pending != null) {
      pendingActivateMainSession = null;
      return pending.future;
    }
    return super.activateMainSession(
      provider: provider,
      modelId: modelId,
      apiKey: apiKey,
      baseUrl: baseUrl,
      api: api,
      thinkingLevel: thinkingLevel,
    );
  }
}

Widget _wrapApp(Widget child) {
  return MaterialApp(
    theme: ThemeData(extensions: const [AppVisualTokens.light]),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: ActionToastHost(child: Scaffold(body: child)),
    ),
  );
}

Future<ConnectionStorage> _createStorage() async {
  SharedPreferences.setMockInitialValues({});
  return ConnectionStorage(await SharedPreferences.getInstance());
}

void main() {
  group('SaveMutationTracker unit tests', () {
    test('rejects re-entrant beginSave when already awaiting or busy', () {
      final tracker = SaveMutationTracker();

      expect(
        tracker.beginSave(
          saveSuccessNonce: 1,
          saveErrorNonce: 0,
          isBusy: true,
          expectedAction: 'plan.create',
        ),
        isFalse,
      );
      expect(tracker.isAwaiting, isFalse);

      expect(
        tracker.beginSave(
          saveSuccessNonce: 1,
          saveErrorNonce: 0,
          expectedAction: 'plan.create',
        ),
        isTrue,
      );
      expect(tracker.isAwaiting, isTrue);

      expect(
        tracker.beginSave(
          saveSuccessNonce: 1,
          saveErrorNonce: 0,
          expectedAction: 'plan.create',
        ),
        isFalse,
      );
    });

    test('returns succeeded and clears state on matching success advance', () {
      final tracker = SaveMutationTracker();
      expect(
        tracker.beginSave(
          saveSuccessNonce: 2,
          saveErrorNonce: 1,
          expectedAction: 'memory.save',
          expectedTargetId: '42',
          startedLoaded: true,
        ),
        isTrue,
      );

      final outcome = tracker.evaluate(
        saveSuccessNonce: 3,
        saveErrorNonce: 1,
        lastSaveAction: 'memory.save',
        lastSaveTargetId: '42',
        hasLoaded: true,
      );

      expect(outcome, SaveMutationOutcome.succeeded);
      expect(tracker.isAwaiting, isFalse);
      expect(tracker.scopedError, isNull);
    });

    test(
      'returns failed and records scopedError on matching error advance',
      () {
        final tracker = SaveMutationTracker();
        tracker.beginSave(
          saveSuccessNonce: 2,
          saveErrorNonce: 1,
          expectedAction: 'plan.update',
          expectedTargetId: '7',
          startedLoaded: true,
        );

        final outcome = tracker.evaluate(
          saveSuccessNonce: 2,
          saveErrorNonce: 2,
          lastSaveAction: 'plan.update',
          lastSaveTargetId: '7',
          saveError: 'Server rejected update',
          hasLoaded: true,
        );

        expect(outcome, SaveMutationOutcome.failed);
        expect(tracker.isAwaiting, isFalse);
        expect(tracker.scopedError, 'Server rejected update');
      },
    );

    test('advances cursors and stays awaiting on unrelated success/error mutations', () {
      final tracker = SaveMutationTracker();
      tracker.beginSave(
        saveSuccessNonce: 1,
        saveErrorNonce: 1,
        expectedAction: 'memory.promote',
        expectedTargetId: '10',
        startedLoaded: true,
      );

      expect(
        tracker.evaluate(
          saveSuccessNonce: 2,
          saveErrorNonce: 1,
          lastSaveAction: 'memory.save',
          lastSaveTargetId: '10',
          hasLoaded: true,
        ),
        SaveMutationOutcome.none,
      );
      expect(tracker.isAwaiting, isTrue);

      expect(
        tracker.evaluate(
          saveSuccessNonce: 2,
          saveErrorNonce: 2,
          lastSaveAction: 'memory.promote',
          lastSaveTargetId: '99',
          saveError: 'Other memory failed',
          hasLoaded: true,
        ),
        SaveMutationOutcome.none,
      );
      expect(tracker.isAwaiting, isTrue);
      expect(tracker.scopedError, isNull);

      expect(
        tracker.evaluate(
          saveSuccessNonce: 2,
          saveErrorNonce: 3,
          lastSaveAction: 'memory.promote',
          lastSaveTargetId: '10',
          saveError: null,
          hasLoaded: true,
        ),
        SaveMutationOutcome.none,
      );
      expect(tracker.isAwaiting, isTrue);

      expect(
        tracker.evaluate(
          saveSuccessNonce: 2,
          saveErrorNonce: 3,
          lastSaveAction: 'memory.promote',
          lastSaveTargetId: '10',
          saveError: 'Stale error',
          hasLoaded: true,
        ),
        SaveMutationOutcome.none,
      );
      expect(tracker.isAwaiting, isTrue);

      expect(
        tracker.evaluate(
          saveSuccessNonce: 3,
          saveErrorNonce: 3,
          lastSaveAction: 'memory.promote',
          lastSaveTargetId: '10',
          hasLoaded: true,
        ),
        SaveMutationOutcome.succeeded,
      );
      expect(tracker.isAwaiting, isFalse);
    });

    test('clears scopedError via clearScopedErrorIfCleared and evaluate when BLoC clears error', () {
      final tracker = SaveMutationTracker();
      tracker.beginSave(
        saveSuccessNonce: 0,
        saveErrorNonce: 0,
        expectedAction: 'decision.update',
        expectedTargetId: '5',
      );
      tracker.evaluate(
        saveSuccessNonce: 0,
        saveErrorNonce: 1,
        lastSaveAction: 'decision.update',
        lastSaveTargetId: '5',
        saveError: 'Conflict',
      );
      expect(tracker.scopedError, 'Conflict');

      expect(tracker.clearScopedErrorIfCleared('Conflict'), isFalse);
      expect(tracker.scopedError, 'Conflict');

      expect(tracker.clearScopedErrorIfCleared(null), isTrue);
      expect(tracker.scopedError, isNull);
      expect(tracker.clearScopedErrorIfCleared(null), isFalse);

      tracker.beginSave(
        saveSuccessNonce: 0,
        saveErrorNonce: 1,
        expectedAction: 'decision.update',
        expectedTargetId: '5',
      );
      tracker.evaluate(
        saveSuccessNonce: 0,
        saveErrorNonce: 2,
        lastSaveAction: 'decision.update',
        lastSaveTargetId: '5',
        saveError: 'Second failure',
      );
      expect(tracker.scopedError, 'Second failure');
      expect(
        tracker.evaluate(
          saveSuccessNonce: 0,
          saveErrorNonce: 2,
          saveError: null,
        ),
        SaveMutationOutcome.none,
      );
      expect(tracker.scopedError, isNull);
    });

    test('detects reset on isReset, nonce regression, and loaded drop', () {
      final t1 = SaveMutationTracker();
      t1.beginSave(
        saveSuccessNonce: 0,
        saveErrorNonce: 0,
        expectedAction: 'hook.save',
      );
      expect(
        t1.evaluate(saveSuccessNonce: 0, saveErrorNonce: 0, isReset: true),
        SaveMutationOutcome.reset,
      );
      expect(t1.isAwaiting, isFalse);
      expect(t1.scopedError, isNull);

      final t2 = SaveMutationTracker();
      t2.beginSave(
        saveSuccessNonce: 3,
        saveErrorNonce: 0,
        expectedAction: 'hook.save',
      );
      expect(
        t2.evaluate(
          saveSuccessNonce: 0,
          saveErrorNonce: 0,
          lastSaveAction: 'hook.save',
        ),
        SaveMutationOutcome.reset,
      );
      expect(t2.isAwaiting, isFalse);

      final t3 = SaveMutationTracker();
      t3.beginSave(
        saveSuccessNonce: 0,
        saveErrorNonce: 2,
        expectedAction: 'hook.save',
      );
      expect(
        t3.evaluate(
          saveSuccessNonce: 0,
          saveErrorNonce: 0,
          lastSaveAction: 'hook.save',
          saveError: 'stale',
        ),
        SaveMutationOutcome.reset,
      );
      expect(t3.isAwaiting, isFalse);
      expect(t3.scopedError, isNull);

      final t4 = SaveMutationTracker();
      t4.beginSave(
        saveSuccessNonce: 0,
        saveErrorNonce: 0,
        expectedAction: 'hook.save',
        startedLoaded: true,
      );
      expect(
        t4.evaluate(saveSuccessNonce: 0, saveErrorNonce: 0, hasLoaded: false),
        SaveMutationOutcome.reset,
      );
      expect(t4.isAwaiting, isFalse);
    });
  });

  group('Mid-save disconnect reset recovery across all seven surfaces', () {
    testWidgets(
      'GovernanceEditorDialog recovers from const GovernanceState() reset mid-save',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControllableResetTransport();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final scrollCtrl = ScrollController();
        addTearDown(() {
          scrollCtrl.dispose();
          gov.close();
          conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, connState) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, govState) => HooksStage(
                        conn: connState,
                        gov: govState,
                        scrollController: scrollCtrl,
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

        // Advance saveSuccessNonce to non-zero first so disconnect regresses it to 0.
        gov.add(const GovernanceCronJobRunNow('nightly'));
        await tester.pumpAndSettle();
        expect(gov.state.saveSuccessNonce, greaterThan(0));

        await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('hooks.editor.id')),
          'reset-hook',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.name')),
          'Reset Hook',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.command')),
          'echo ok',
        );
        await tester.pump();

        fake.pendingSaveHook = Completer<List<HookConfigView>>();
        await tester.tap(find.byKey(const Key('hooks.editor.save')));
        await tester.pump();

        conn.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();

        expect(gov.state, const GovernanceState());
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);
        expect(find.byKey(const Key('hooks.editor.error')), findsNothing);
        expect(find.text('reset-hook'), findsOneWidget);
      },
    );

    testWidgets(
      'PlanEditorDialog recovers from const PlansState() reset mid-save',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControllableResetTransport();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final plans = PlansBloc(connection: conn);
        addTearDown(() {
          plans.close();
          conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: plans),
            ],
            child: _wrapApp(
              Builder(
                builder: (ctx) => SaButton.custom(
                  key: const Key('open.planEditor'),
                  onPressed: () => showPlanEditorDialog(
                    ctx,
                    projects: const [],
                    roles: const [],
                  ),
                  child: const Text('Open'),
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

        // Advance saveSuccessNonce to non-zero first.
        plans.add(const PlanCreated(title: 'Seed Plan'));
        await tester.pumpAndSettle();
        expect(plans.state.saveSuccessNonce, greaterThan(0));

        await tester.tap(find.byKey(const Key('open.planEditor')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('plans.editor.titleField')),
          'Unsaved Plan Draft',
        );
        await tester.pump();

        fake.pendingCreatePlan = Completer<PlanDetailView>();
        await tester.tap(find.byKey(const Key('plans.editor.saveButton')));
        await tester.pump();

        conn.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();

        expect(plans.state, const PlansState());
        expect(find.byKey(const Key('plans.editor.dialog')), findsOneWidget);
        expect(find.byKey(const Key('plans.editor.error')), findsNothing);
        expect(find.text('Unsaved Plan Draft'), findsOneWidget);

        // Cancel is unlocked after reset.
        await tester.tap(find.byKey(const Key('plans.editor.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.editor.dialog')), findsNothing);
      },
    );

    testWidgets(
      'PromoteMemoryDialog recovers from const InsightsState() reset mid-save',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControllableResetTransport();
        fake.currentMemories = const [
          MemoryEntryView(
            id: 77,
            horizon: 'short',
            scopeKind: 'plan',
            scopeId: '10',
            trust: 'note',
            key: 'verify.device',
            abstractText: 'Initial short abstract',
            status: 'active',
            createdBy: 'coder',
            createdAt: 1700000000000,
            updatedAt: 1700000000000,
            promotionProposal: MemoryPromotionProposal(
              targetScopeKind: 'global',
              targetScopeId: '',
              key: 'verify.device',
              abstractText: 'Proposed abstract',
              proposedBy: 'coder',
              proposedAt: 1700000000100,
            ),
          ),
        ];
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(connection: conn);
        final scrollCtrl = ScrollController();
        addTearDown(() {
          scrollCtrl.dispose();
          insights.close();
          gov.close();
          conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: insights),
            ],
            child: _wrapApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, connState) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, govState) =>
                          BlocBuilder<InsightsBloc, InsightsState>(
                            builder: (_, insightsState) => DecisionsStage(
                              conn: connState,
                              gov: govState,
                              insights: insightsState,
                              scrollController: scrollCtrl,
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
        insights.add(const InsightsDecisionsStageActivated());
        await tester.pumpAndSettle();

        // Advance saveSuccessNonce to non-zero first.
        insights.add(
          const InsightsDecisionUpdated(
            id: 1,
            kind: 'decided',
            topic: 'seed',
            quote: 'seed quote',
          ),
        );
        await tester.pumpAndSettle();
        expect(insights.state.saveSuccessNonce, greaterThan(0));

        final promotable = insights.state.memories.firstWhere(
          (m) => m.id == 77,
        );
        final memoryMenu = find.byKey(
          Key('shell.memories.moreMenu.${promotable.id}'),
        );
        await tester.ensureVisible(memoryMenu);
        await tester.tap(memoryMenu);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(Key('shell.memories.openPromote.${promotable.id}')),
        );
        await tester.pumpAndSettle();

        fake.pendingPromoteMemory =
            Completer<({MemoryEntryView source, MemoryEntryView promoted})>();
        await tester.tap(
          find.descendant(
            of: find.byKey(
              Key('shell.memories.promoteDialog.${promotable.id}'),
            ),
            matching: find.text('确认提炼'),
          ),
        );
        await tester.pump();

        conn.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();

        expect(insights.state, const InsightsState());
        expect(
          find.byKey(Key('shell.memories.promoteDialog.${promotable.id}')),
          findsOneWidget,
        );
        expect(
          find.byKey(Key('shell.memories.promoteError.${promotable.id}')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'LegacyDecisionEditorDialog recovers from const InsightsState() reset mid-save',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControllableResetTransport();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(connection: conn);
        final scrollCtrl = ScrollController();
        addTearDown(() {
          scrollCtrl.dispose();
          insights.close();
          gov.close();
          conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: insights),
            ],
            child: _wrapApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, connState) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, govState) =>
                          BlocBuilder<InsightsBloc, InsightsState>(
                            builder: (_, insightsState) => DecisionsStage(
                              conn: connState,
                              gov: govState,
                              insights: insightsState,
                              scrollController: scrollCtrl,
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
        insights.add(const InsightsDecisionsStageActivated());
        await tester.pumpAndSettle();

        // Advance saveSuccessNonce to non-zero first.
        insights.add(
          const InsightsDecisionUpdated(
            id: 1,
            kind: 'decided',
            topic: 'seed-topic',
            quote: 'seed-quote',
          ),
        );
        await tester.pumpAndSettle();
        expect(insights.state.saveSuccessNonce, greaterThan(0));

        final target = insights.state.decisionLog.first;
        await tester.ensureVisible(
          find.byKey(Key('shell.decisions.edit.${target.id}')),
        );
        await tester.tap(find.byKey(Key('shell.decisions.edit.${target.id}')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('shell.decisions.topicField')),
          'Edited Topic Draft',
        );
        await tester.pump();

        fake.pendingUpdateDecision = Completer<DecisionLogEntryView>();
        await tester.tap(
          find.byKey(const Key('shell.decisions.addDecidedButton')),
        );
        await tester.pump();

        conn.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();

        expect(insights.state, const InsightsState());
        expect(
          find.byKey(const Key('shell.decisions.legacyEditorDialog')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.decisions.formError')),
          findsNothing,
        );
        expect(find.text('Edited Topic Draft'), findsOneWidget);

        // Cancel is unlocked after reset.
        await tester.tap(
          find.byKey(const Key('shell.decisions.cancelEditButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.decisions.legacyEditorDialog')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'MainSessionSection recovers from const GovernanceState() reset mid-save',
      (tester) async {
        final fake = _ControllableResetTransport(
          mainSessionConfigurable: true,
          initialMainSessionModel: const MainSessionModelView(
            provider: 'anthropic',
            modelId: 'claude-sonnet-4-5',
          ),
        );
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() {
          gov.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        await gov.stream.firstWhere((s) => s.hasLoaded);

        const adminConn = HubConnectionState(
          phase: HubConnectionPhase.connected,
          user: HubUser(login: 'alice', admin: true),
        );

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapApp(
              BlocBuilder<GovernanceBloc, GovernanceState>(
                builder: (_, govState) => SingleChildScrollView(
                  child: MainSessionSection(conn: adminConn, gov: govState),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Advance saveSuccessNonce to non-zero first.
        gov.add(const GovernanceCronJobRunNow('nightly'));
        await tester.pumpAndSettle();
        expect(gov.state.saveSuccessNonce, greaterThan(0));

        await tester.tap(
          find.byKey(const Key('shell.mainSession.thinkingSelect')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('高 (high)').last);
        await tester.pumpAndSettle();

        fake.pendingSaveMainSession =
            Completer<({MainSessionModelView? model, bool configurable})>();
        await tester.tap(find.byKey(const Key('shell.mainSession.saveButton')));
        await tester.pump();

        conn.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();

        expect(gov.state, const GovernanceState());
        expect(find.text('主会话模型已更新并生效'), findsNothing);
        expect(
          find.byKey(const Key('shell.mainSession.formError')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'MainSessionActivationForm recovers from const GovernanceState() reset mid-save',
      (tester) async {
        final fake = _ControllableResetTransport(
          mainSessionConfigurable: false,
        );
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() {
          gov.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        await gov.stream.firstWhere((s) => s.hasLoaded);

        var activatedCount = 0;

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapApp(
              BlocBuilder<GovernanceBloc, GovernanceState>(
                builder: (_, govState) => SingleChildScrollView(
                  child: MainSessionActivationForm(
                    gov: govState,
                    keyPrefix: 'shell.readiness.modelForm',
                    onActivated: () => activatedCount += 1,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Advance saveSuccessNonce to non-zero first.
        gov.add(const GovernanceCronJobRunNow('nightly'));
        await tester.pumpAndSettle();
        expect(gov.state.saveSuccessNonce, greaterThan(0));

        const apiKey = 'sk-ant-reset-keep-key';
        await tester.enterText(
          find.descendant(
            of: find.byKey(const Key('shell.readiness.modelForm.apiKeyField')),
            matching: find.byType(EditableText),
          ),
          apiKey,
        );
        await tester.pump();

        fake.pendingActivateMainSession =
            Completer<
              ({
                MainSessionModelView? model,
                bool configurable,
                ModelCatalogView? models,
              })
            >();
        await tester.tap(
          find.byKey(const Key('shell.readiness.modelForm.activateButton')),
        );
        await tester.pump();

        conn.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();

        expect(gov.state, const GovernanceState());
        expect(activatedCount, 0);
        expect(find.text('主会话模型已启用'), findsNothing);
        expect(
          find.byKey(const Key('shell.readiness.modelForm.activateError')),
          findsNothing,
        );
        final editable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.readiness.modelForm.apiKeyField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(editable.controller.text, apiKey);
      },
    );

    testWidgets(
      'MemoryEditorDialog ignores unrelated mutations and recovers from const InsightsState() reset mid-save',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final fake = _ControllableResetTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final insights = InsightsBloc(connection: conn);
        addTearDown(() {
          insights.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);

        // Advance saveSuccessNonce to non-zero first.
        insights.add(
          const InsightsMemorySaved(
            horizon: 'long_term',
            scopeKind: 'global',
            key: 'seed.memory',
            abstractText: 'seed abstract',
          ),
        );
        await insights.stream.firstWhere((s) => s.saveSuccessNonce > 0);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: insights),
            ],
            child: _wrapApp(
              Builder(
                builder: (ctx) => SaButton.custom(
                  key: const Key('open.memoryEditor'),
                  onPressed: () => showMemoryEditorDialog(
                    ctx,
                    projects: const [],
                    roles: const [],
                    profiles: const [],
                  ),
                  child: const Text('New Memory'),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('open.memoryEditor')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.memories.keyField')),
          'git.reset_policy',
        );
        await tester.enterText(
          find.byKey(const Key('shell.memories.abstractField')),
          'Keep draft on disconnect',
        );
        await tester.pump();

        fake.pendingSaveMemory = Completer<MemoryEntryView>();
        await tester.tap(find.byKey(const Key('shell.memories.saveButton')));
        await tester.pump();

        // Unrelated mutation while memory.save is in flight must not pop the dialog.
        insights.add(
          const InsightsDecisionUpdated(
            id: 1,
            kind: 'decided',
            topic: 'concurrent',
            quote: 'unrelated',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );

        // Hub disconnect resets InsightsBloc -> dialog stays open, no false error,
        // user draft preserved, and guarded close is unlocked.
        conn.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();

        expect(insights.state, const InsightsState());
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.memories.formError')), findsNothing);
        expect(find.text('git.reset_policy'), findsOneWidget);

        // Guarded close is unlocked (prompts discard because form is dirty).
        await tester.tap(find.byKey(const Key('shell.memories.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsNothing,
        );
      },
    );
  });
}
