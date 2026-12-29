import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/ui_labels.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/projects/projects_section.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/decisions_stage.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_header_actions.dart';
import 'package:superagent_gui/features/plans/ui/plans_stage.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

class _ControlledSaveTransport extends FakeTransport {
  Completer<PlanDetailView>? nextCreatePlan;
  Completer<PlanDetailView>? nextUpdatePlan;
  Completer<List<HookConfigView>>? nextSaveHook;
  Completer<
    ({IntegrationView integration, List<IntegrationView> integrations})
  >?
  nextSaveIntegration;
  Completer<({MemoryEntryView source, MemoryEntryView promoted})>?
  nextPromoteMemory;
  bool failNextRunCronJob = false;
  bool failNextSaveMemory = false;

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
    final pending = nextCreatePlan;
    if (pending != null) {
      calls.add('plans/create:$title');
      nextCreatePlan = null;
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
  Future<PlanDetailView> updatePlan(
    Object planRef, {
    String? title,
    String? slug,
    String? summary,
    String? bodyMarkdown,
    String? project,
    bool clearProject = false,
    String? orchestratorRoleId,
    String? orchestratorRole,
    bool clearOrchestratorRole = false,
    bool? syncToProjectFile,
    List<PlanStepInput>? steps,
  }) async {
    final pending = nextUpdatePlan;
    if (pending != null) {
      calls.add('plans/update:$planRef');
      nextUpdatePlan = null;
      return pending.future;
    }
    return super.updatePlan(
      planRef,
      title: title,
      slug: slug,
      summary: summary,
      bodyMarkdown: bodyMarkdown,
      project: project,
      clearProject: clearProject,
      orchestratorRoleId: orchestratorRoleId,
      orchestratorRole: orchestratorRole,
      clearOrchestratorRole: clearOrchestratorRole,
      syncToProjectFile: syncToProjectFile,
      steps: steps,
    );
  }

  @override
  Future<List<HookConfigView>> saveHook(
    HookConfigView hook, {
    String? renameFrom,
  }) async {
    final pending = nextSaveHook;
    if (pending != null) {
      calls.add('hooks/save:${hook.id}');
      nextSaveHook = null;
      return pending.future;
    }
    return super.saveHook(hook, renameFrom: renameFrom);
  }

  @override
  Future<({IntegrationView integration, List<IntegrationView> integrations})>
  saveIntegration(
    IntegrationView integration, {
    String? renameFrom,
    List<String>? clearSecrets,
  }) async {
    final pending = nextSaveIntegration;
    if (pending != null) {
      calls.add('integrations/save:${integration.id}');
      nextSaveIntegration = null;
      return pending.future;
    }
    return super.saveIntegration(
      integration,
      renameFrom: renameFrom,
      clearSecrets: clearSecrets,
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
    final pending = nextPromoteMemory;
    if (pending != null) {
      calls.add('memories/promote:$id');
      nextPromoteMemory = null;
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
  Future<({String triggerId, String job})> runCronJobNow(String job) async {
    if (failNextRunCronJob) {
      failNextRunCronJob = false;
      throw const SuperAgentApiException(500, 'cron boom');
    }
    return super.runCronJobNow(job);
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
    if (failNextSaveMemory) {
      failNextSaveMemory = false;
      throw const SuperAgentApiException(500, 'unrelated memory save boom');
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
}

Widget _wrapForui(Widget child) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const [AppVisualTokens.light],
    ),
    home: FTheme(
      data: systemCjkLightDesktopTheme,
      child: FToaster(
        child: ActionToastHost(child: Scaffold(body: child)),
      ),
    ),
  );
}

ConnectionBloc _makeConnectionBloc(
  ConnectionStorage storage,
  FakeTransport fake,
) {
  return ConnectionBloc(
    storage: storage,
    clientFactory: ({required baseUrl, required token}) => fake,
  );
}

Future<ConnectionStorage> _createStorage() async {
  SharedPreferences.setMockInitialValues({});
  return ConnectionStorage(await SharedPreferences.getInstance());
}

void main() {
  group('PlansBloc saveSuccessNonce and saveError', () {
    test('tracks saveError on create/update failure, clears on PlanSaveErrorCleared, and increments saveSuccessNonce on success', () async {
      final storage = await _createStorage();
      final fake = _ControlledSaveTransport();
      final conn = _makeConnectionBloc(storage, fake);
      final plans = PlansBloc(connection: conn);
      addTearDown(() {
        plans.close();
        conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'admin-token',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(plans.state.saveSuccessNonce, 0);
      expect(plans.state.saveError, isNull);

      // Create failure -> saveError set, nonce unchanged.
      final failedCreate = Completer<PlanDetailView>();
      fake.nextCreatePlan = failedCreate;
      plans.add(const PlanCreated(title: 'Failing Plan'));
      await plans.stream.firstWhere((s) => s.mutating);
      failedCreate.completeError(
        const SuperAgentApiException(400, 'slug already exists'),
      );
      await plans.stream.firstWhere((s) => !s.mutating);
      expect(plans.state.saveSuccessNonce, 0);
      expect(plans.state.saveError, contains('slug already exists'));

      // Explicit clear removes saveError.
      plans.add(const PlanSaveErrorCleared());
      await plans.stream.firstWhere((s) => s.saveError == null);
      expect(plans.state.saveError, isNull);

      // Create success -> saveSuccessNonce increments.
      plans.add(const PlanCreated(title: 'Valid Plan', slug: 'valid-plan'));
      await plans.stream.firstWhere((s) => s.saveSuccessNonce == 1);
      expect(plans.state.saveError, isNull);
      final createdId = plans.state.plans.first.id;

      // Update failure -> saveError set, nonce stays 1.
      final failedUpdate = Completer<PlanDetailView>();
      fake.nextUpdatePlan = failedUpdate;
      plans.add(PlanUpdated(createdId, title: 'Bad Update'));
      await plans.stream.firstWhere((s) => s.mutating);
      failedUpdate.completeError(
        const SuperAgentApiException(500, 'hub unavailable'),
      );
      await plans.stream.firstWhere((s) => !s.mutating);
      expect(plans.state.saveSuccessNonce, 1);
      expect(plans.state.saveError, contains('hub unavailable'));

      // Update success -> saveError cleared, nonce increments to 2.
      plans.add(PlanUpdated(createdId, title: 'Updated Plan'));
      await plans.stream.firstWhere((s) => s.saveSuccessNonce == 2);
      expect(plans.state.saveError, isNull);
    });
  });

  group('PlanEditorDialog saveSuccessNonce lifecycle', () {
    testWidgets(
      'create dialog stays open with inline error and preserved fields/steps on RPC failure, then dismisses on retry success',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControlledSaveTransport();
        final conn = _makeConnectionBloc(storage, fake);
        final gov = GovernanceBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final plans = PlansBloc(connection: conn);
        final scrollCtrl = ScrollController();
        addTearDown(() {
          scrollCtrl.dispose();
          plans.close();
          mainSession.close();
          detail.close();
          board.close();
          gov.close();
          conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: mainSession),
              BlocProvider.value(value: plans),
            ],
            child: _wrapForui(
              BlocBuilder<PlansBloc, PlansState>(
                builder: (ctx, plansState) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (ctx, govState) =>
                          BlocBuilder<TicketBoardCubit, TicketBoardState>(
                            builder: (ctx, boardState) => PlansStage(
                              plans: plansState,
                              gov: govState,
                              board: boardState,
                              scrollController: scrollCtrl,
                              onCitePlanInMainSession: (_) {},
                              onDraftPlanInMainSession: () {},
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

        // Open create plan dialog from PlansStage menu.
        await tester.tap(find.byKey(const Key('plans.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.createButton')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.editor.dialog')), findsOneWidget);

        // Enter title, summary, and add a step.
        await tester.enterText(
          find.byKey(const Key('plans.editor.titleField')),
          'Auth Refactor Plan',
        );
        await tester.enterText(
          find.byKey(const Key('plans.editor.summaryField')),
          'Keep draft intact on timeout',
        );
        await tester.tap(find.byKey(const Key('plans.editor.addStepButton')));
        await tester.pumpAndSettle();
        final stepTitleField = find.widgetWithText(FTextField, '步骤标题 *');
        await tester.enterText(stepTitleField, 'Migrate JWT middleware');
        await tester.pump();

        // Submit with an in-flight RPC.
        final pendingCreate = Completer<PlanDetailView>();
        fake.nextCreatePlan = pendingCreate;
        await tester.tap(find.byKey(const Key('plans.editor.saveButton')));
        await tester.pump();

        // Busy state shown, barrier tap does not dismiss dialog.
        expect(find.text('创建中…'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        expect(find.byKey(const Key('plans.editor.dialog')), findsOneWidget);

        // Reject RPC -> dialog stays open, shows inline error, preserves fields & step.
        pendingCreate.completeError(
          const SuperAgentApiException(400, 'hub rejected plan draft'),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.editor.dialog')), findsOneWidget);
        expect(find.byKey(const Key('plans.editor.error')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('plans.editor.error')),
            matching: find.textContaining('hub rejected plan draft'),
          ),
          findsOneWidget,
        );
        expect(find.text('Auth Refactor Plan'), findsOneWidget);
        expect(find.text('Keep draft intact on timeout'), findsOneWidget);
        expect(find.text('Migrate JWT middleware'), findsOneWidget);

        // Retry -> succeeds and auto-dismisses dialog.
        await tester.tap(find.byKey(const Key('plans.editor.saveButton')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.editor.dialog')), findsNothing);
        expect(plans.state.saveSuccessNonce, 1);
        expect(
          plans.state.plans.any((p) => p.title == 'Auth Refactor Plan'),
          isTrue,
        );
      },
    );

    testWidgets(
      'edit dialog from PlanHeaderActions stays open on failure and dismisses on success',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControlledSaveTransport();
        const existingPlan = PlanDetailView(
          id: 42,
          slug: 'existing-plan',
          title: 'Original Plan Title',
          summary: 'Original summary',
          status: PlanStatus.pendingReview,
          initiator: 'alice',
        );
        fake.currentPlans = [existingPlan];

        final conn = _makeConnectionBloc(storage, fake);
        final gov = GovernanceBloc(connection: conn);
        final plans = PlansBloc(connection: conn);
        addTearDown(() {
          plans.close();
          gov.close();
          conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: plans),
            ],
            child: _wrapForui(
              Center(
                child: BlocBuilder<PlansBloc, PlansState>(
                  builder: (ctx, plansState) =>
                      BlocBuilder<GovernanceBloc, GovernanceState>(
                        builder: (ctx, govState) => PlanHeaderActions(
                          plan: plansState.detail ?? existingPlan,
                          gov: govState,
                          mutating: plansState.mutating,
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

        await tester.tap(find.byKey(const Key('plans.detail.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.detail.editButton')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.editor.dialog')), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('plans.editor.titleField')),
          'Edited Plan Title',
        );
        await tester.pump();

        final pendingUpdate = Completer<PlanDetailView>();
        fake.nextUpdatePlan = pendingUpdate;
        await tester.tap(find.byKey(const Key('plans.editor.saveButton')));
        await tester.pump();
        expect(find.text('保存中…'), findsOneWidget);

        pendingUpdate.completeError(
          const SuperAgentApiException(409, 'plan version conflict'),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.editor.dialog')), findsOneWidget);
        expect(find.textContaining('plan version conflict'), findsOneWidget);
        expect(find.text('Edited Plan Title'), findsOneWidget);

        // Retry succeeds -> auto-dismisses.
        await tester.tap(find.byKey(const Key('plans.editor.saveButton')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.editor.dialog')), findsNothing);
        expect(plans.state.saveSuccessNonce, 1);
      },
    );
  });

  group('HookEditorDialog saveSuccessNonce lifecycle', () {
    testWidgets(
      'from HooksStage stays open with inline error on failure, blocks barrier while saving, and dismisses on retry success',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControlledSaveTransport()
          ..currentProjects = const [
            ProjectView(
              id: 'proj_1',
              name: 'demo',
              kind: 'local',
              path: '/tmp/demo',
            ),
          ];
        final conn = _makeConnectionBloc(storage, fake);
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
            child: _wrapForui(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (ctx, connState) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (ctx, govState) => HooksStage(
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

        await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('hooks.editor.id')),
          'post-accept-audit',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.name')),
          '验收审计钩子',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.command')),
          './scripts/audit.sh --strict',
        );
        await tester.pump();

        final pendingHook = Completer<List<HookConfigView>>();
        fake.nextSaveHook = pendingHook;
        await tester.tap(find.byKey(const Key('hooks.editor.save')));
        await tester.pump();

        expect(find.text('保存中…'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);

        pendingHook.completeError(
          const SuperAgentApiException(400, 'invalid hook command syntax'),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);
        expect(find.byKey(const Key('hooks.editor.error')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('hooks.editor.error')),
            matching: find.textContaining('invalid hook command syntax'),
          ),
          findsOneWidget,
        );
        expect(find.text('post-accept-audit'), findsOneWidget);
        expect(find.text('./scripts/audit.sh --strict'), findsOneWidget);

        // Retry succeeds -> auto-dismisses.
        await tester.tap(find.byKey(const Key('hooks.editor.save')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('hooks.editor.dialog')), findsNothing);
        expect(gov.state.saveSuccessNonce, 1);
        expect(gov.state.hooks.any((h) => h.id == 'post-accept-audit'), isTrue);
      },
    );

    testWidgets(
      'from ProjectsSection stays open on hook save failure and dismisses on success',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControlledSaveTransport()
          ..currentProjects = const [
            ProjectView(
              id: 'proj_1',
              name: 'demo',
              kind: 'local',
              path: '/tmp/demo',
            ),
          ];
        final conn = _makeConnectionBloc(storage, fake);
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() {
          gov.close();
          conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapForui(
              SingleChildScrollView(
                child: BlocBuilder<ConnectionBloc, HubConnectionState>(
                  builder: (ctx, connState) =>
                      BlocBuilder<GovernanceBloc, GovernanceState>(
                        builder: (ctx, govState) => ProjectsSection(
                          conn: connState,
                          gov: govState,
                          onStartChatWithProject: (_) {},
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

        // Tap the project card's "+ 添加 Hook" button.
        await tester.tap(find.byKey(const Key('shell.projects.addHook.demo')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('hooks.editor.id')),
          'proj-hook-1',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.name')),
          '项目清理',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.command')),
          'rm -rf tmp',
        );
        await tester.pump();

        final pendingHook = Completer<List<HookConfigView>>();
        fake.nextSaveHook = pendingHook;
        await tester.tap(find.byKey(const Key('hooks.editor.save')));
        await tester.pump();

        pendingHook.completeError(
          const SuperAgentApiException(500, 'disk full writing hooks.yaml'),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);
        expect(
          find.textContaining('disk full writing hooks.yaml'),
          findsOneWidget,
        );
        expect(find.text('rm -rf tmp'), findsOneWidget);

        await tester.tap(find.byKey(const Key('hooks.editor.save')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('hooks.editor.dialog')), findsNothing);
        expect(gov.state.saveSuccessNonce, 1);
      },
    );
  });

  group('IntegrationEditorDialog saveSuccessNonce lifecycle', () {
    testWidgets(
      'from McpStage keeps dialog open with inline error and preserves command & secret on failure, then dismisses on retry success',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControlledSaveTransport();
        final conn = _makeConnectionBloc(storage, fake);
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
            child: _wrapForui(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (ctx, connState) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (ctx, govState) => McpStage(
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

        // Open add MCP dialog from McpStage overflow menu.
        await tester.tap(find.byKey(const Key('shell.mcps.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.mcps.menu.add')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.integrations.editor.dialog')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('shell.integrations.editor.name')),
          'Linear MCP',
        );
        await tester.enterText(
          find.byKey(const Key('shell.integrations.editor.command')),
          '/usr/local/bin/linear-mcp',
        );

        // Add an env variable row with a secret value to verify secret draft preservation.
        final addEnvButton = find.text('添加');
        await tester.ensureVisible(addEnvButton);
        await tester.tap(addEnvButton);
        await tester.pumpAndSettle();
        final envKeyField = find.byKey(
          const Key('shell.integrations.editor.kvKey.0'),
        );
        final envValField = find.byKey(
          const Key('shell.integrations.editor.kvVal.0'),
        );
        await tester.enterText(envKeyField, 'LINEAR_ENDPOINT_MODE');
        await tester.enterText(envValField, 'staging-placeholder-value');
        await tester.pump();

        final pendingSave =
            Completer<
              ({
                IntegrationView integration,
                List<IntegrationView> integrations,
              })
            >();
        fake.nextSaveIntegration = pendingSave;
        await tester.tap(
          find.byKey(const Key('shell.integrations.editor.save')),
        );
        await tester.pump();

        // Busy state + barrier tap blocked while saving.
        expect(find.text('保存中…'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        expect(
          find.byKey(const Key('shell.integrations.editor.dialog')),
          findsOneWidget,
        );

        // Reject RPC -> dialog stays open, inline error shown, command & secret preserved.
        pendingSave.completeError(
          const SuperAgentApiException(502, 'mcp probe rejected command'),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.integrations.editor.dialog')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.integrations.editor.error')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.integrations.editor.error')),
            matching: find.textContaining('mcp probe rejected command'),
          ),
          findsOneWidget,
        );
        expect(find.text('/usr/local/bin/linear-mcp'), findsOneWidget);
        expect(find.text('staging-placeholder-value'), findsOneWidget);

        // Retry succeeds -> dialog auto-dismisses.
        await tester.tap(
          find.byKey(const Key('shell.integrations.editor.save')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.integrations.editor.dialog')),
          findsNothing,
        );
        expect(gov.state.saveSuccessNonce, 1);
      },
    );
  });

  group('PromoteMemoryDialog saveSuccessNonce lifecycle', () {
    testWidgets(
      'from DecisionsStage stays open with inline memorySaveError and preserves scope/key/abstract on failure, then dismisses on retry success',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControlledSaveTransport();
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

        final conn = _makeConnectionBloc(storage, fake);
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
            child: _wrapForui(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (ctx, connState) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (ctx, govState) =>
                          BlocBuilder<InsightsBloc, InsightsState>(
                            builder: (ctx, insightsState) => DecisionsStage(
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

        // Open promote dialog via the memory item's overflow menu.
        final memoryMenu = find.byKey(const Key('shell.memories.moreMenu.77'));
        await tester.ensureVisible(memoryMenu);
        await tester.tap(memoryMenu);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.memories.openPromote.77')),
        );
        await tester.pumpAndSettle();

        final dialogFinder = find.byKey(
          const Key('shell.memories.promoteDialog.77'),
        );
        expect(dialogFinder, findsOneWidget);

        // Switch scope to project and edit scopeId, key, and abstract.
        await tester.tap(
          find.descendant(of: dialogFinder, matching: find.text('项目')),
        );
        await tester.pumpAndSettle();

        final scopeField = find.descendant(
          of: dialogFinder,
          matching: find.widgetWithText(FTextField, memoryScopeTargetLabel),
        );
        final keyField = find.descendant(
          of: dialogFinder,
          matching: find.widgetWithText(FTextField, 'Key'),
        );
        final abstractField = find.descendant(
          of: dialogFinder,
          matching: find.widgetWithText(FTextField, '精简摘要（≤100 字符）'),
        );

        await tester.enterText(scopeField, 'payments-service');
        await tester.enterText(keyField, 'deploy.canary_rule');
        await tester.enterText(abstractField, 'Always run canary before prod');
        await tester.pump();

        // Confirm with in-flight RPC.
        final pendingPromote =
            Completer<({MemoryEntryView source, MemoryEntryView promoted})>();
        fake.nextPromoteMemory = pendingPromote;
        await tester.tap(
          find.byKey(const Key('shell.memories.promoteConfirm.77')),
        );
        await tester.pump();

        expect(find.text('提炼中…'), findsOneWidget);
        await tester.tapAt(const Offset(10, 10));
        await tester.pump();
        expect(dialogFinder, findsOneWidget);

        // Fail RPC -> stays open, displays memorySaveError inline, preserves edits.
        pendingPromote.completeError(
          const SuperAgentApiException(400, 'invalid promotion scope'),
        );
        await tester.pumpAndSettle();

        expect(dialogFinder, findsOneWidget);
        expect(
          find.byKey(const Key('shell.memories.promoteError.77')),
          findsOneWidget,
        );
        expect(find.textContaining('invalid promotion scope'), findsOneWidget);
        expect(find.text('payments-service'), findsOneWidget);
        expect(find.text('deploy.canary_rule'), findsOneWidget);
        expect(find.text('Always run canary before prod'), findsOneWidget);

        // Retry succeeds -> saveSuccessNonce advances and dialog auto-dismisses.
        await tester.tap(
          find.byKey(const Key('shell.memories.promoteConfirm.77')),
        );
        await tester.pumpAndSettle();

        expect(dialogFinder, findsNothing);
        expect(insights.state.saveSuccessNonce, 1);
      },
    );
  });

  group('PR #75 review regression guards', () {
    test('disconnected _client == null emits explicit error and increments saveErrorNonce across GovernanceBloc, PlansBloc, and InsightsBloc', () async {
      final storage = await _createStorage();
      final fake = _ControlledSaveTransport();
      final conn = _makeConnectionBloc(storage, fake);
      final gov = GovernanceBloc(connection: conn);
      final plans = PlansBloc(connection: conn);
      final insights = InsightsBloc(connection: conn);
      addTearDown(() {
        gov.close();
        plans.close();
        insights.close();
        conn.close();
      });

      // Do NOT connect conn -> _client is null in all three BLoCs.
      gov.add(
        const GovernanceHookSaved(
          hook: HookConfigView(
            id: 'offline-hook',
            name: 'Offline Hook',
            enabled: true,
            scope: 'global',
            on: ['plan.completed'],
            priority: 100,
            action: HookCommandActionView(
              command: 'echo hi',
              cwd: 'project',
              timeoutMs: 60000,
            ),
            visibility: 'summary',
          ),
        ),
      );
      final govHookErr = await gov.stream.firstWhere(
        (s) => s.saveErrorNonce == 1,
      );
      expect(govHookErr.isSaving, isFalse);
      expect(govHookErr.lastSaveAction, 'hook.save');
      expect(govHookErr.lastSaveTargetId, 'offline-hook');
      expect(govHookErr.saveError, contains('未连接到 Hub'));

      gov.add(
        const GovernanceIntegrationSaved(
          integration: IntegrationView(
            id: 'offline-mcp',
            kind: 'mcp',
            name: 'Offline MCP',
            enabled: true,
            settings: {'transport': 'stdio', 'command': 'npx'},
          ),
        ),
      );
      final govIntErr = await gov.stream.firstWhere(
        (s) => s.saveErrorNonce == 2,
      );
      expect(govIntErr.isSaving, isFalse);
      expect(govIntErr.lastSaveAction, 'integration.save');
      expect(govIntErr.lastSaveTargetId, 'offline-mcp');
      expect(govIntErr.saveError, contains('未连接到 Hub'));

      plans.add(const PlanCreated(title: 'Offline Plan'));
      final planCreateErr = await plans.stream.firstWhere(
        (s) => s.saveErrorNonce == 1,
      );
      expect(planCreateErr.mutating, isFalse);
      expect(planCreateErr.lastSaveAction, 'plan.create');
      expect(planCreateErr.saveError, contains('未连接到 Hub'));

      plans.add(const PlanUpdated(42, title: 'Offline Update'));
      final planUpdateErr = await plans.stream.firstWhere(
        (s) => s.saveErrorNonce == 2,
      );
      expect(planUpdateErr.mutating, isFalse);
      expect(planUpdateErr.lastSaveAction, 'plan.update');
      expect(planUpdateErr.lastSaveTargetId, '42');
      expect(planUpdateErr.saveError, contains('未连接到 Hub'));

      insights.add(const InsightsMemoryPromoted(id: 77));
      final promoteErr = await insights.stream.firstWhere(
        (s) => s.saveErrorNonce == 1,
      );
      expect(promoteErr.isSaving, isFalse);
      expect(promoteErr.lastSaveAction, 'memory.promote');
      expect(promoteErr.lastSaveTargetId, '77');
      expect(promoteErr.memorySaveError, contains('未连接到 Hub'));
    });

    testWidgets(
      'HookEditorDialog ignores unrelated cron.run success/error while awaiting hook.save and never leaks unrelated errors',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControlledSaveTransport()
          ..currentProjects = const [
            ProjectView(
              id: 'proj_1',
              name: 'demo',
              kind: 'local',
              path: '/tmp/demo',
            ),
          ];
        final conn = _makeConnectionBloc(storage, fake);
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() {
          gov.close();
          conn.close();
        });

        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapForui(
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

        await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('hooks.editor.id')),
          'scoped-hook',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.name')),
          'Scoped Hook',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.command')),
          'echo scoped',
        );
        await tester.pump();

        // Start hook.save and hold it in flight.
        final pendingSave = Completer<List<HookConfigView>>();
        fake.nextSaveHook = pendingSave;
        await tester.tap(find.byKey(const Key('hooks.editor.save')));
        await tester.pump();

        // 1) Unrelated cron.run succeeds -> saveSuccessNonce advances, but dialog MUST stay open.
        gov.add(const GovernanceCronJobRunNow('nightly-job'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);

        // 2) Unrelated cron.run fails -> saveErrorNonce advances with 'cron boom',
        //    but dialog MUST NOT leak 'cron boom' or drop _awaitingSave.
        fake.failNextRunCronJob = true;
        gov.add(const GovernanceCronJobRunNow('nightly-job'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);
        expect(find.byKey(const Key('hooks.editor.error')), findsNothing);
        expect(find.textContaining('cron boom'), findsNothing);

        // 3) Matching hook.save fails -> dialog surfaces ONLY hook.save error,
        //    and does NOT falsely pop despite earlier saveSuccessNonce advance.
        pendingSave.completeError(
          const SuperAgentApiException(422, 'hook validation failed'),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);
        expect(find.byKey(const Key('hooks.editor.error')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('hooks.editor.error')),
            matching: find.textContaining('hook validation failed'),
          ),
          findsOneWidget,
        );

        // 4) Clicking Cancel while dirty prompts for discard; confirming closes
        //    dialog and clears saveError in BLoC.
        await tester.tap(find.byKey(const Key('hooks.editor.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsNothing);
        expect(gov.state.saveError, isNull);
      },
    );

    testWidgets(
      'PromoteMemoryDialog ignores unrelated InsightsDecisionAdded success and InsightsMemorySaved error',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControlledSaveTransport()
          ..currentMemories = const [
            MemoryEntryView(
              id: 77,
              horizon: 'short',
              scopeKind: 'plan',
              scopeId: '10',
              trust: 'note',
              key: 'deploy.rule',
              abstractText: 'Run checks',
              status: 'active',
              createdBy: 'coder',
              createdAt: 1700000000000,
              updatedAt: 1700000000000,
              promotionProposal: MemoryPromotionProposal(
                targetScopeKind: 'global',
                targetScopeId: '',
                key: 'deploy.rule',
                abstractText: 'Run checks',
                proposedBy: 'coder',
                proposedAt: 1700000000100,
              ),
            ),
          ];
        final conn = _makeConnectionBloc(storage, fake);
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(connection: conn);
        addTearDown(() {
          insights.close();
          gov.close();
          conn.close();
        });

        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: insights),
            ],
            child: _wrapForui(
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

        final memoryMenu = find.byKey(const Key('shell.memories.moreMenu.77'));
        await tester.ensureVisible(memoryMenu);
        await tester.tap(memoryMenu);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.memories.openPromote.77')),
        );
        await tester.pumpAndSettle();

        final dialogFinder = find.byKey(
          const Key('shell.memories.promoteDialog.77'),
        );
        expect(dialogFinder, findsOneWidget);

        // Start memory.promote for id 77 and hold it in flight.
        final pendingPromote =
            Completer<({MemoryEntryView source, MemoryEntryView promoted})>();
        fake.nextPromoteMemory = pendingPromote;
        await tester.tap(
          find.byKey(const Key('shell.memories.promoteConfirm.77')),
        );
        await tester.pump();

        // 1) Unrelated decision.add succeeds -> dialog stays open.
        insights.add(
          const InsightsDecisionAdded(
            kind: 'rule',
            topic: 'ci',
            quote: 'always test',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(dialogFinder, findsOneWidget);

        // 2) Unrelated memory.save fails -> dialog stays busy and does NOT leak error.
        fake.failNextSaveMemory = true;
        insights.add(
          const InsightsMemorySaved(
            horizon: 'long_term',
            scopeKind: 'global',
            key: 'other.key',
            abstractText: 'Other',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(dialogFinder, findsOneWidget);
        expect(
          find.byKey(const Key('shell.memories.promoteError.77')),
          findsNothing,
        );

        // 3) Matching promote completes -> dialog dismisses cleanly.
        pendingPromote.complete((
          source: fake.currentMemories.first,
          promoted: fake.currentMemories.first,
        ));
        await tester.pumpAndSettle();
        expect(dialogFinder, findsNothing);
      },
    );

    testWidgets(
      'PlanEditorDialog prevents rapid double-submit and settles cleanly when disconnected',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControlledSaveTransport();
        final conn = _makeConnectionBloc(storage, fake);
        final gov = GovernanceBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final plans = PlansBloc(connection: conn);
        final scrollCtrl = ScrollController();
        addTearDown(() {
          scrollCtrl.dispose();
          plans.close();
          mainSession.close();
          detail.close();
          board.close();
          gov.close();
          conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: mainSession),
              BlocProvider.value(value: plans),
            ],
            child: _wrapForui(
              BlocBuilder<PlansBloc, PlansState>(
                builder: (ctx, plansState) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (ctx, govState) =>
                          BlocBuilder<TicketBoardCubit, TicketBoardState>(
                            builder: (ctx, boardState) => PlansStage(
                              plans: plansState,
                              gov: govState,
                              board: boardState,
                              scrollController: scrollCtrl,
                              onCitePlanInMainSession: (_) {},
                              onDraftPlanInMainSession: () {},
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

        await tester.tap(find.byKey(const Key('plans.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.createButton')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('plans.editor.titleField')),
          'Double Submit Guard Plan',
        );
        await tester.pump();

        // Rapid double-tap on Save without pumping between taps -> only ONE RPC!
        final pendingCreate = Completer<PlanDetailView>();
        fake.nextCreatePlan = pendingCreate;
        final saveBtn = find.byKey(const Key('plans.editor.saveButton'));
        await tester.tap(saveBtn);
        await tester.tap(saveBtn, warnIfMissed: false);
        await tester.pump();

        expect(
          fake.calls.where((c) => c.startsWith('plans/create:')).length,
          1,
        );

        // Fail first attempt so dialog stays open, then disconnect Hub and retry.
        pendingCreate.completeError(
          const SuperAgentApiException(500, 'transient failure'),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.editor.error')), findsOneWidget);

        conn.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();

        // Submitting while disconnected settles with explicit error (no deadlock).
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.editor.dialog')), findsOneWidget);
        expect(find.textContaining('未连接到 Hub'), findsOneWidget);

        // Cancel is re-enabled and clears saveError.
        await tester.tap(find.byKey(const Key('plans.editor.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.editor.dialog')), findsNothing);
        expect(plans.state.saveError, isNull);
      },
    );

    testWidgets(
      'IntegrationEditorDialog test-connection clears stale saveError so test result banner is visible',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());

        final storage = await _createStorage();
        final fake = _ControlledSaveTransport();
        final conn = _makeConnectionBloc(storage, fake);
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() {
          gov.close();
          conn.close();
        });

        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapForui(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, connState) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, govState) => McpStage(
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

        await tester.tap(find.byKey(const Key('shell.mcps.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.mcps.menu.add')));
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('shell.integrations.editor.name')),
          'Test Clear MCP',
        );
        await tester.enterText(
          find.byKey(const Key('shell.integrations.editor.command')),
          '/usr/local/bin/mcp',
        );
        await tester.pump();

        // Trigger a save error first.
        final pendingSave =
            Completer<
              ({
                IntegrationView integration,
                List<IntegrationView> integrations,
              })
            >();
        fake.nextSaveIntegration = pendingSave;
        await tester.tap(
          find.byKey(const Key('shell.integrations.editor.save')),
        );
        await tester.pump();
        pendingSave.completeError(
          const SuperAgentApiException(500, 'save failed first'),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.integrations.editor.error')),
          findsOneWidget,
        );

        // Now tap 测试连接 -> stale saveError clears and test result banner shows.
        await tester.tap(
          find.byKey(const Key('shell.integrations.editor.test')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.integrations.editor.error')),
          findsNothing,
        );
        expect(gov.state.lastIntegrationTestResult, isNotNull);
        expect(
          find.text(gov.state.lastIntegrationTestResult!.summary),
          findsOneWidget,
        );
      },
    );
  });
}
