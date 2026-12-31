import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_accept_hooks_dialog.dart';
import 'package:superagent_gui/features/plans/ui/plan_cancel_dialog.dart';
import 'package:superagent_gui/features/plans/ui/plan_header_actions.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

class _CancelInvocation {
  final Object planRef;
  final bool stopRunningTickets;
  final String? reason;
  final List<String> skipHookIds;
  final List<String> approvedPlanHookIds;

  const _CancelInvocation({
    required this.planRef,
    required this.stopRunningTickets,
    required this.reason,
    required this.skipHookIds,
    required this.approvedPlanHookIds,
  });
}

class _RecordingCancelTransport extends FakeTransport {
  final List<_CancelInvocation> cancelInvocations = [];

  @override
  Future<PlanDetailView> cancelPlan(
    Object planRef, {
    bool stopRunningTickets = false,
    String? reason,
    List<String>? skipHookIds,
    List<String>? approvedPlanHookIds,
  }) async {
    cancelInvocations.add(
      _CancelInvocation(
        planRef: planRef,
        stopRunningTickets: stopRunningTickets,
        reason: reason,
        skipHookIds: List<String>.from(skipHookIds ?? const []),
        approvedPlanHookIds: List<String>.from(approvedPlanHookIds ?? const []),
      ),
    );
    return super.cancelPlan(
      planRef,
      stopRunningTickets: stopRunningTickets,
      reason: reason,
      skipHookIds: skipHookIds,
      approvedPlanHookIds: approvedPlanHookIds,
    );
  }
}

TicketSummary _ticket(String id, TicketPhase phase) => TicketSummary(
  id: id,
  shortName: id.toLowerCase(),
  title: 'Task $id',
  project: 'demo',
  role: 'coder',
  source: 'gui',
  phase: phase,
);

Future<
  ({ConnectionBloc conn, PlansBloc plans, _RecordingCancelTransport transport})
>
_pumpHeaderActions(
  WidgetTester tester, {
  required PlanDetailView plan,
  Size viewport = const Size(1280, 900),
  HubUser user = const HubUser(login: 'alice', admin: true),
}) async {
  SharedPreferences.setMockInitialValues({});
  final storage = ConnectionStorage(await SharedPreferences.getInstance());
  final transport = _RecordingCancelTransport()..user = user;
  transport.currentPlans = [plan];

  final conn = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => transport,
    storage: storage,
  );
  final plans = PlansBloc(connection: conn, pollInterval: null);

  tester.view.physicalSize = viewport;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() async {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    await plans.close();
    await conn.close();
  });

  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.light().copyWith(
        extensions: const [AppVisualTokens.light],
      ),
      home: AppTheme(
        data: systemCjkLightDesktopTheme,
        child: ActionToastHost(
          child: MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: plans),
            ],
            child: Scaffold(
              body: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: PlanHeaderActions(
                    plan: plan,
                    gov: const GovernanceState(),
                    mutating: false,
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

  return (conn: conn, plans: plans, transport: transport);
}

Future<void> _openCancelDialogFromMenu(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('plans.detail.moreMenu')));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(const Key('plans.detail.cancelButton')));
  await tester.pumpAndSettle();
}

void main() {
  group('PlanHeaderActions & confirmAndCancelPlan', () {
    testWidgets(
      'opens confirmation modal instead of dispatching PlanCancelled immediately, and dismissing records zero RPC calls',
      (tester) async {
        final plan = PlanDetailView(
          id: 31,
          slug: 'active-plan',
          title: 'Active Execution Plan',
          status: PlanStatus.executing,
          initiator: 'alice',
          tasks: [
            _ticket('T-1', TicketPhase.working),
            _ticket('T-2', TicketPhase.workingQueued),
            _ticket('T-3', TicketPhase.ended),
          ],
        );

        final (:conn, :plans, :transport) = await _pumpHeaderActions(
          tester,
          plan: plan,
        );

        await _openCancelDialogFromMenu(tester);

        expect(find.byKey(const Key('plans.cancel.dialog')), findsOneWidget);
        expect(find.text('取消计划「Active Execution Plan」？'), findsOneWidget);
        expect(find.textContaining('当前有 2 个未结束的工单'), findsOneWidget);
        expect(transport.cancelInvocations, isEmpty);
        expect(
          transport.calls.where((c) => c.startsWith('plans/cancel')),
          isEmpty,
        );

        // Dismiss via dismiss button.
        await tester.tap(find.byKey(const Key('plans.cancel.dismiss')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.cancel.dialog')), findsNothing);
        expect(transport.cancelInvocations, isEmpty);
        expect(transport.currentPlans.first.status, PlanStatus.executing);

        // Re-open and dismiss via Escape key.
        await _openCancelDialogFromMenu(tester);
        expect(find.byKey(const Key('plans.cancel.dialog')), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('plans.cancel.dialog')), findsNothing);
        expect(transport.cancelInvocations, isEmpty);
        expect(transport.currentPlans.first.status, PlanStatus.executing);
      },
    );

    testWidgets(
      'defaults stopRunningTickets to true when running tickets exist, and sends false when unchecked with trimmed reason',
      (tester) async {
        final plan = PlanDetailView(
          id: 32,
          slug: 'running-tickets-plan',
          title: 'Running Tickets Plan',
          status: PlanStatus.executing,
          initiator: 'alice',
          tasks: [
            _ticket('T-1', TicketPhase.working),
            _ticket('T-2', TicketPhase.working),
            _ticket('T-3', TicketPhase.idle),
          ],
        );

        final (:conn, :plans, :transport) = await _pumpHeaderActions(
          tester,
          plan: plan,
        );

        await _openCancelDialogFromMenu(tester);

        final stopCheckbox = tester.widget<SaCheckbox>(
          find.byKey(const Key('plans.cancel.stopRunningTickets')),
        );
        expect(stopCheckbox.value, isTrue);
        expect(find.text('同时停止这 3 个未结束的工单'), findsOneWidget);

        // Uncheck stopRunningTickets and enter a padded reason.
        await tester.tap(
          find.byKey(const Key('plans.cancel.stopRunningTickets')),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('plans.cancel.reason')),
          '  需求已变更  ',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('plans.cancel.confirm')));
        await tester.pumpAndSettle();

        expect(transport.cancelInvocations, hasLength(1));
        final call = transport.cancelInvocations.single;
        expect(call.planRef, 32);
        expect(call.stopRunningTickets, isFalse);
        expect(call.reason, '需求已变更');
        expect(call.skipHookIds, isEmpty);
        expect(call.approvedPlanHookIds, isEmpty);
      },
    );

    testWidgets(
      'filters enabled plan.cancelled hooks, defaults requiresApproval unchecked, and sends accurate skipHookIds & approvedPlanHookIds',
      (tester) async {
        final plan = PlanDetailView(
          id: 33,
          slug: 'cancel-hooks-plan',
          title: 'Cancel Hooks Plan',
          status: PlanStatus.executing,
          initiator: 'alice',
          tasks: [_ticket('T-1', TicketPhase.working)],
          hooks: const [
            ResolvedPlanHookView(
              id: 'proj-cleanup',
              name: '清理临时资源',
              sourceScope: 'project',
              enabled: true,
              on: ['plan.cancelled'],
              command: './scripts/cleanup.sh',
              origin: 'user',
              approved: true,
              requiresApproval: false,
            ),
            ResolvedPlanHookView(
              id: 'agent-teardown',
              name: 'Agent 销毁沙箱',
              sourceScope: 'plan',
              enabled: true,
              on: ['plan.completed', 'plan.cancelled'],
              command: 'rm -rf /tmp/sandbox',
              origin: 'agent',
              approved: false,
              requiresApproval: true,
            ),
            ResolvedPlanHookView(
              id: 'disabled-cancel-hook',
              name: '已停用取消钩子',
              sourceScope: 'project',
              enabled: false,
              on: ['plan.cancelled'],
              command: './disabled.sh',
              origin: 'user',
              approved: true,
              requiresApproval: false,
            ),
            ResolvedPlanHookView(
              id: 'completed-only-hook',
              name: '仅验收钩子',
              sourceScope: 'project',
              enabled: true,
              on: ['plan.completed'],
              command: './deploy.sh',
              origin: 'user',
              approved: true,
              requiresApproval: false,
            ),
          ],
        );

        final (:conn, :plans, :transport) = await _pumpHeaderActions(
          tester,
          plan: plan,
        );

        await _openCancelDialogFromMenu(tester);

        expect(
          find.byKey(const Key('plans.cancel.hook.proj-cleanup')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('plans.cancel.hook.agent-teardown')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('plans.cancel.hook.disabled-cancel-hook')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('plans.cancel.hook.completed-only-hook')),
          findsNothing,
        );
        expect(find.text('Agent 提议 · 需确认'), findsOneWidget);
        expect(find.text('./scripts/cleanup.sh'), findsOneWidget);
        expect(find.text('rm -rf /tmp/sandbox'), findsOneWidget);

        // Uncheck standard hook and approve agent-proposed hook.
        await tester.tap(find.text('清理临时资源'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Agent 销毁沙箱'));
        await tester.pumpAndSettle();

        // Enter whitespace-only reason to confirm it normalizes to null.
        await tester.enterText(
          find.byKey(const Key('plans.cancel.reason')),
          '   ',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('plans.cancel.confirm')));
        await tester.pumpAndSettle();

        expect(transport.cancelInvocations, hasLength(1));
        final call = transport.cancelInvocations.single;
        expect(call.planRef, 33);
        expect(call.stopRunningTickets, isTrue);
        expect(call.reason, isNull);
        expect(call.skipHookIds, ['proj-cleanup']);
        expect(call.approvedPlanHookIds, ['agent-teardown']);
      },
    );

    testWidgets(
      'omits running-ticket checkbox and hook checklist when plan has neither, while still requiring confirmation',
      (tester) async {
        const plan = PlanDetailView(
          id: 34,
          slug: 'idle-plan',
          title: 'Draft Idle Plan',
          status: PlanStatus.pendingReview,
          initiator: 'alice',
        );

        final (:conn, :plans, :transport) = await _pumpHeaderActions(
          tester,
          plan: plan,
        );

        await _openCancelDialogFromMenu(tester);

        expect(find.byKey(const Key('plans.cancel.dialog')), findsOneWidget);
        expect(find.text('取消计划「Draft Idle Plan」？'), findsOneWidget);
        expect(
          find.byKey(const Key('plans.cancel.stopRunningTickets')),
          findsNothing,
        );
        expect(find.byType(PlanHookPreviewChecklist), findsNothing);
        expect(find.byKey(const Key('plans.cancel.reason')), findsOneWidget);
        expect(transport.cancelInvocations, isEmpty);

        await tester.tap(find.byKey(const Key('plans.cancel.confirm')));
        await tester.pumpAndSettle();

        expect(transport.cancelInvocations, hasLength(1));
        final call = transport.cancelInvocations.single;
        expect(call.planRef, 34);
        expect(call.stopRunningTickets, isFalse);
        expect(call.reason, isNull);
        expect(call.skipHookIds, isEmpty);
        expect(call.approvedPlanHookIds, isEmpty);
      },
    );

    testWidgets(
      'counts non-working live tickets (person/*, idle) matching backend onlyLive semantics and defaults stopRunningTickets to true',
      (tester) async {
        final plan = PlanDetailView(
          id: 36,
          slug: 'live-non-working-plan',
          title: 'Live Non-Working Plan',
          status: PlanStatus.executing,
          initiator: 'alice',
          tasks: [
            _ticket('T-1', TicketPhase.personReview),
            _ticket('T-2', TicketPhase.personFailed),
            _ticket('T-3', TicketPhase.idle),
            _ticket('T-4', TicketPhase.ended),
            _ticket('T-5', TicketPhase.archived),
          ],
        );

        final (:conn, :plans, :transport) = await _pumpHeaderActions(
          tester,
          plan: plan,
        );

        await _openCancelDialogFromMenu(tester);

        expect(find.textContaining('当前有 3 个未结束的工单'), findsOneWidget);
        final stopCheckbox = tester.widget<SaCheckbox>(
          find.byKey(const Key('plans.cancel.stopRunningTickets')),
        );
        expect(stopCheckbox.value, isTrue);
        expect(find.text('同时停止这 3 个未结束的工单'), findsOneWidget);

        await tester.tap(find.byKey(const Key('plans.cancel.confirm')));
        await tester.pumpAndSettle();

        expect(transport.cancelInvocations, hasLength(1));
        expect(transport.cancelInvocations.single.stopRunningTickets, isTrue);
      },
    );

    testWidgets(
      'disables requiresApproval hook checkbox for non-admin plan initiator and never sends approvedPlanHookIds',
      (tester) async {
        final plan = PlanDetailView(
          id: 37,
          slug: 'non-admin-cancel-hooks',
          title: 'Non-Admin Cancel Hooks Plan',
          status: PlanStatus.executing,
          initiator: 'alice',
          tasks: [_ticket('T-1', TicketPhase.working)],
          hooks: const [
            ResolvedPlanHookView(
              id: 'proj-cleanup',
              name: '清理临时资源',
              sourceScope: 'project',
              enabled: true,
              on: ['plan.cancelled'],
              command: './scripts/cleanup.sh',
              origin: 'user',
              approved: true,
              requiresApproval: false,
            ),
            ResolvedPlanHookView(
              id: 'agent-teardown',
              name: 'Agent 销毁沙箱',
              sourceScope: 'plan',
              enabled: true,
              on: ['plan.cancelled'],
              command: 'rm -rf /tmp/sandbox',
              origin: 'agent',
              approved: false,
              requiresApproval: true,
            ),
          ],
        );

        final (:conn, :plans, :transport) = await _pumpHeaderActions(
          tester,
          plan: plan,
          user: const HubUser(login: 'alice', admin: false),
        );

        await _openCancelDialogFromMenu(tester);

        final agentCheckbox = tester.widget<SaCheckbox>(
          find.byKey(const Key('plans.cancel.hook.agent-teardown.checkbox')),
        );
        expect(agentCheckbox.enabled, isFalse);
        expect(agentCheckbox.value, isFalse);
        expect(
          find.byKey(
            const Key('plans.cancel.hook.agent-teardown.adminOnlyHint'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('仅管理员可审批'), findsOneWidget);

        // Tapping the disabled agent hook must not toggle it on.
        await tester.tap(find.text('Agent 销毁沙箱'));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('plans.cancel.confirm')));
        await tester.pumpAndSettle();

        expect(transport.cancelInvocations, hasLength(1));
        final call = transport.cancelInvocations.single;
        expect(call.skipHookIds, ['agent-teardown']);
        expect(call.approvedPlanHookIds, isEmpty);
      },
    );

    for (final viewport in const [Size(390, 600), Size(420, 500)]) {
      testWidgets(
        'keeps cancel dialog scrollable and within compact viewport $viewport with long hook lists',
        (tester) async {
          final plan = PlanDetailView(
            id: 35,
            slug: 'compact-hooks-plan',
            title: 'Compact Viewport Plan',
            status: PlanStatus.executing,
            initiator: 'alice',
            tasks: [_ticket('T-1', TicketPhase.working)],
            hooks: [
              for (var i = 0; i < 8; i++)
                ResolvedPlanHookView(
                  id: 'hook-$i',
                  name: '清理钩子 #$i',
                  sourceScope: i.isEven ? 'project' : 'plan',
                  enabled: true,
                  on: const ['plan.cancelled'],
                  command: './scripts/cleanup-$i.sh --force',
                  origin: i.isOdd ? 'agent' : 'user',
                  approved: i.isEven,
                  requiresApproval: i.isOdd,
                ),
            ],
          );

          SharedPreferences.setMockInitialValues({});
          final storage = ConnectionStorage(
            await SharedPreferences.getInstance(),
          );
          final transport = _RecordingCancelTransport()..currentPlans = [plan];
          final conn = ConnectionBloc(
            clientFactory: ({required baseUrl, required token}) => transport,
            storage: storage,
          );
          final plans = PlansBloc(connection: conn, pollInterval: null);

          tester.view.physicalSize = viewport;
          tester.view.devicePixelRatio = 1.0;
          tester.platformDispatcher.accessibilityFeaturesTestValue =
              const FakeAccessibilityFeatures(disableAnimations: true);
          addTearDown(() async {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
            tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
            await plans.close();
            await conn.close();
          });

          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.light().copyWith(
                extensions: const [AppVisualTokens.light],
              ),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: BlocProvider.value(
                  value: plans,
                  child: Scaffold(
                    body: Builder(
                      builder: (ctx) => Center(
                        child: SaButton.custom(
                          key: const Key('test.openCancel'),
                          onPressed: () => confirmAndCancelPlan(ctx, plan),
                          child: const Text('Open'),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();

          await tester.tap(find.byKey(const Key('test.openCancel')));
          await tester.pumpAndSettle();

          expect(tester.takeException(), isNull);
          final dialogRect = tester.getRect(find.byType(SaDialog));
          expect(dialogRect.left, greaterThanOrEqualTo(0.0));
          expect(dialogRect.right, lessThanOrEqualTo(viewport.width + 0.01));
          expect(dialogRect.top, greaterThanOrEqualTo(0.0));
          expect(dialogRect.bottom, lessThanOrEqualTo(viewport.height + 0.01));

          final confirmRect = tester.getRect(
            find.byKey(const Key('plans.cancel.confirm')),
          );
          expect(confirmRect.bottom, lessThanOrEqualTo(viewport.height + 0.01));
        },
      );
    }
  });
}
