import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/state/async_data_slice.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_detail_view.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_entry_model.dart';
import 'package:superagent_gui/features/governance/ui/shared/plan_selector_field.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/chrome/banners.dart';

import 'support/fake_transport.dart';

PlanDetailView _plan({
  required int id,
  required String title,
  required String slug,
  PlanStatus status = PlanStatus.executing,
  int updatedAt = 1000,
}) {
  return PlanDetailView(
    id: id,
    slug: slug,
    title: title,
    status: status,
    createdAt: updatedAt,
    updatedAt: updatedAt,
  );
}

void main() {
  group('PlanSelectorField', () {
    testWidgets(
      'filters by title, slug, and numeric ID, shows status and #ID, and preserves deleted/archived IDs',
      (tester) async {
        int? selected = 99; // deleted plan ID not in list
        final plans = [
          _plan(
            id: 15,
            title: 'Q3 发布自动化',
            slug: 'q3-release-auto',
            status: PlanStatus.executing,
            updatedAt: 3000,
          ),
          _plan(
            id: 22,
            title: '每日安全巡检',
            slug: 'nightly-sec-scan',
            status: PlanStatus.pendingAcceptance,
            updatedAt: 2000,
          ),
          _plan(
            id: 31,
            title: '旧版归档计划',
            slug: 'legacy-archive',
            status: PlanStatus.archived,
            updatedAt: 1000,
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: 340,
                    child: StatefulBuilder(
                      builder: (context, setState) => PlanSelectorField(
                        key: const Key('test.planSelector'),
                        value: selected,
                        plansOverride: plans,
                        onChanged: (v) => setState(() => selected = v),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        // Fallback deleted plan ID is preserved in the closed field display.
        expect(find.textContaining('#99'), findsOneWidget);

        // Open selector popover.
        await tester.tap(find.byKey(const Key('test.planSelector')));
        await tester.pumpAndSettle();

        // Fallback, active, and archived plans all appear with status & #ID.
        expect(find.byKey(const Key('planSelector.item.99')), findsOneWidget);
        expect(find.byKey(const Key('planSelector.item.15')), findsOneWidget);
        expect(find.byKey(const Key('planSelector.item.22')), findsOneWidget);
        expect(find.byKey(const Key('planSelector.item.31')), findsOneWidget);
        expect(find.text('执行中'), findsOneWidget);
        expect(find.text('待验收'), findsOneWidget);
        expect(find.text('已归档'), findsOneWidget);
        expect(find.text('#15'), findsOneWidget);

        // Search by slug.
        final searchInput = find.byType(EditableText).last;
        await tester.enterText(searchInput, 'nightly-sec');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('planSelector.item.22')), findsOneWidget);
        expect(find.byKey(const Key('planSelector.item.15')), findsNothing);

        // Search by numeric ID with leading #.
        await tester.enterText(searchInput, '#15');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('planSelector.item.15')), findsOneWidget);
        expect(find.byKey(const Key('planSelector.item.22')), findsNothing);

        // Select plan #15.
        await tester.tap(find.byKey(const Key('planSelector.item.15')));
        await tester.pumpAndSettle();
        expect(selected, 15);
      },
    );
  });

  group('CronStage plan picker integration', () {
    testWidgets(
      'displays plan title in job list, selects target plan via PlanSelectorField, and validates with localized copy',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        fake.currentPlans = [
          _plan(
            id: 15,
            title: 'Q3 发布自动化',
            slug: 'q3-release-auto',
            status: PlanStatus.executing,
          ),
          _plan(
            id: 22,
            title: '每日安全巡检',
            slug: 'nightly-sec-scan',
            status: PlanStatus.pendingAcceptance,
          ),
        ];
        fake.currentCronJobs = [
          const CronJobView(
            job: 'daily-release-check',
            enabled: true,
            targetKind: 'plan',
            targetPlanId: 15,
            at: ['09:00'],
          ),
        ];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final plansBloc = PlansBloc(connection: connBloc);
        final scrollCtrl = ScrollController();

        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scrollCtrl.dispose();
          await plansBloc.close();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                    BlocProvider.value(value: plansBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (ctx, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (ctx, gov) => CronStage(
                              conn: conn,
                              gov: gov,
                              scrollController: scrollCtrl,
                            ),
                          ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // Job list resolves plan title instead of raw `Plan #15`.
        expect(find.textContaining('Q3 发布自动化'), findsOneWidget);
        expect(find.textContaining('Plan #15'), findsNothing);

        // Select the job to load it into the editor.
        await tester.tap(
          find.byKey(const Key('shell.cron.item.daily-release-check')),
        );
        await tester.pumpAndSettle();

        // Editor uses PlanSelectorField instead of raw numeric Plan ID field.
        expect(
          find.byKey(const Key('shell.cron.targetPlanIdField')),
          findsOneWidget,
        );
        expect(find.text('Plan ID'), findsNothing);

        // Return to list before creating a new job.
        await tester.tap(find.byKey(const Key('shell.cron.detail.back')));
        await tester.pumpAndSettle();

        // Switch to creating a new job targeting a plan without picking one -> localized error.
        await tester.tap(find.byKey(const Key('shell.cron.newButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.cron.nameField')),
          'sec-check',
        );
        await tester.tap(find.byKey(const Key('shell.cron.targetKindSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('指定计划').last);
        await tester.pumpAndSettle();

        final saveBtn = find.byKey(const Key('shell.cron.saveButton'));
        await tester.ensureVisible(saveBtn);
        await tester.pumpAndSettle();
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(find.text('投递目标为「指定计划」时请选择目标计划'), findsOneWidget);
        expect(find.textContaining('Plan ID'), findsNothing);

        // Pick plan #22 via searchable PlanSelectorField and save.
        final planPicker = find.byKey(
          const Key('shell.cron.targetPlanIdField'),
        );
        await tester.ensureVisible(planPicker);
        await tester.pumpAndSettle();
        await tester.tap(planPicker);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('planSelector.item.22')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(saveBtn);
        await tester.pumpAndSettle();
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        expect(fake.calls, contains('cron/save:sec-check'));
      },
    );

    testWidgets('keeps PlanSelectorField read-only when isAdmin is false', (
      tester,
    ) async {
      final scrollCtrl = ScrollController();
      addTearDown(scrollCtrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: Scaffold(
              body: CronStage(
                conn: const HubConnectionState(
                  phase: HubConnectionPhase.connected,
                  user: HubUser(login: 'viewer', admin: false),
                ),
                gov: const GovernanceState(
                  cronJobsSlice: AsyncDataSlice(
                    data: [
                      CronJobView(
                        job: 'readonly-job',
                        enabled: true,
                        targetKind: 'plan',
                        targetPlanId: 15,
                        at: ['09:00'],
                      ),
                    ],
                    hasLoaded: true,
                  ),
                ),
                scrollController: scrollCtrl,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('shell.cron.item.readonly-job')));
      await tester.pumpAndSettle();

      final selector = tester.widget<PlanSelectorField>(
        find.byKey(const Key('shell.cron.targetPlanIdField')),
      );
      expect(selector.enabled, isFalse);
    });
  });

  group('PluginDetailView plan picker integration', () {
    testWidgets(
      'selecting 指定计划 renders PlanSelectorField and validates with localized copy',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        fake.currentPlans = [
          _plan(
            id: 15,
            title: 'Q3 发布自动化',
            slug: 'q3-release-auto',
            status: PlanStatus.executing,
          ),
        ];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final plansBloc = PlansBloc(connection: connBloc);
        final scrollCtrl = ScrollController();
        IntegrationView? savedIntegration;

        tester.view.physicalSize = const Size(1280, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scrollCtrl.dispose();
          await plansBloc.close();
          await connBloc.close();
        });

        final manifest = InstalledPluginView.fromJson({
          'id': 'notice-bot',
          'name': 'Notice Bot',
          'version': '1.0.0',
          'installMode': 'managed',
          'dir': '/tmp/plugins/notice-bot',
          'entry': {'command': 'node'},
          'capabilities': {'notices': true},
        });
        final entry = PluginListEntry(id: 'notice-bot', manifest: manifest);

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: BlocProvider.value(
                value: plansBloc,
                child: Scaffold(
                  body: PluginDetailView(
                    entry: entry,
                    isAdmin: true,
                    isBusy: false,
                    scrollController: scrollCtrl,
                    watches: const [],
                    onBack: () {},
                    onToggleEnabled: (_) {},
                    onTest: () {},
                    onRemove: () {},
                    onLogin: () {},
                    onLogout: () {},
                    onRecheck: () {},
                    onSave: (integration, _) => savedIntegration = integration,
                  ),
                ),
              ),
            ),
          ),
        );

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // Open advanced settings and select 指定计划.
        await tester.tap(find.text('高级设置'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('仅触发监听'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('指定计划').last);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.plugins.targetPlanIdField')),
          findsOneWidget,
        );
        expect(find.text('计划 ID'), findsNothing);

        // Save without picking a plan -> localized error without `Plan ID`.
        final saveBtn = find.byKey(const Key('shell.plugins.detail.save'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();
        expect(find.text('请选择有效的目标计划'), findsOneWidget);
        expect(find.textContaining('Plan ID'), findsNothing);

        // Pick plan #15 and save.
        final planPicker = find.byKey(
          const Key('shell.plugins.targetPlanIdField'),
        );
        await tester.ensureVisible(planPicker);
        await tester.tap(planPicker);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('planSelector.item.15')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        final policy =
            savedIntegration?.settings['policy'] as Map<String, dynamic>?;
        final defaultTarget = policy?['defaultTarget'] as Map<String, dynamic>?;
        expect(defaultTarget, {'kind': 'plan', 'planId': 15});
      },
    );
  });

  group('ActionToastHost bottom-center stage-aware alignment', () {
    testWidgets(
      'anchors toast at bottom-center clear of top banners and respects directional insets and safe area',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        late BuildContext innerCtx;
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: Column(
                  children: [
                    const PauseBanner(
                      conn: HubConnectionState(
                        phase: HubConnectionPhase.connected,
                        hubStatus: HubStatus(code: 1, items: []),
                      ),
                    ),
                    const HubUnreachableBanner(
                      conn: HubConnectionState(
                        phase: HubConnectionPhase.connected,
                        hubReachable: false,
                        hubUrl: 'http://127.0.0.1:7788',
                      ),
                    ),
                    const ErrorNotificationBanner(message: '网络错误'),
                    Expanded(
                      child: Builder(
                        builder: (ctx) {
                          innerCtx = ctx;
                          return const SizedBox.expand();
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        ActionToastScope.maybeOf(innerCtx)?.showInfo('已保存定时任务');
        await tester.pump();

        final toastRect = tester.getRect(
          find.byKey(const Key('shell.actionToast')),
        );
        final pauseRect = tester.getRect(find.byType(PauseBanner));
        final unreachableRect = tester.getRect(
          find.byType(HubUnreachableBanner),
        );
        final errorRect = tester.getRect(find.byType(ErrorNotificationBanner));

        // Positioned at bottom-center (16px inset from bottom).
        expect(toastRect.center.dx, closeTo(1280 / 2, 1.0));
        expect(toastRect.bottom, closeTo(800 - 16, 1.0));
        expect(toastRect.width, lessThanOrEqualTo(460.0));
        // Completely clear of all three top banners.
        expect(toastRect.overlaps(pauseRect), isFalse);
        expect(toastRect.overlaps(unreachableRect), isFalse);
        expect(toastRect.overlaps(errorRect), isFalse);

        // Verify startInset, endInset, bottomInset, and viewPadding.bottom in LTR.
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(
                size: Size(1280, 800),
                viewPadding: EdgeInsets.only(bottom: 20),
              ),
              child: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: ActionToastHost(
                  bottomInset: 64,
                  startInset: 240,
                  endInset: 320,
                  child: Builder(
                    builder: (ctx) {
                      innerCtx = ctx;
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        ActionToastScope.maybeOf(innerCtx)?.showInfo('已保存定时任务');
        await tester.pump();

        final ltrRect = tester.getRect(
          find.byKey(const Key('shell.actionToast')),
        );
        expect(ltrRect.bottom, closeTo(800 - 16 - 64 - 20, 1.0));
        expect(ltrRect.center.dx, closeTo((240 + (1280 - 320)) / 2, 1.0));
        expect(ltrRect.left, greaterThanOrEqualTo(240 + 16));
        expect(ltrRect.right, lessThanOrEqualTo(1280 - 320 - 16));

        // Verify RTL mirrors startInset/endInset cleanly.
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: ActionToastHost(
                  startInset: 240,
                  endInset: 320,
                  child: Builder(
                    builder: (ctx) {
                      innerCtx = ctx;
                      return const SizedBox.expand();
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        ActionToastScope.maybeOf(innerCtx)?.showInfo('已保存定时任务');
        await tester.pump();

        final rtlRect = tester.getRect(
          find.byKey(const Key('shell.actionToast')),
        );
        expect(rtlRect.center.dx, closeTo((320 + (1280 - 240)) / 2, 1.0));
        expect(rtlRect.left, greaterThanOrEqualTo(320 + 16));
        expect(rtlRect.right, lessThanOrEqualTo(1280 - 240 - 16));
      },
    );

    testWidgets(
      'keeps showUndo persistent by default, respects explicit duration, undo callback, manual dismiss, and timer cleanup',
      (tester) async {
        var undoCalled = false;
        late BuildContext innerCtx;
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: Builder(
                  builder: (ctx) {
                    innerCtx = ctx;
                    return const SizedBox.expand();
                  },
                ),
              ),
            ),
          ),
        );

        ActionToastScope.maybeOf(innerCtx)
            ?.showUndo(message: '已归档工单', onUndo: () => undoCalled = true);
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);

        // Stays visible past 10 seconds by default until acted upon or dismissed.
        await tester.pump(const Duration(seconds: 10));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);

        // Tap undo invokes callback and dismisses.
        await tester.tap(find.byKey(const Key('shell.actionToast.undo')));
        await tester.pump();
        expect(undoCalled, isTrue);
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // Explicit duration still auto-dismisses after the requested window.
        ActionToastScope.maybeOf(innerCtx)?.showUndo(
          message: '已归档工单',
          onUndo: () {},
          duration: const Duration(seconds: 5),
        );
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.pump(const Duration(seconds: 4));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // Disposing while a toast is active cancels the timer cleanly.
        ActionToastScope.maybeOf(innerCtx)?.showInfo('待清理');
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );

    testWidgets(
      'expanded shell centers toast over CenterStagePane and clears top banners, archivedTicketsToggle, and composerSendButton',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
        );
        await tester.pumpAndSettle();

        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.expandedLayout')), findsOneWidget);

        // 1) RightDockPane closed: toast centers horizontally over CenterStagePane
        //    and floats clear of center-stage shell.composerSendButton.
        final centerCtx = tester.element(
          find.byKey(const Key('shell.centerStage')),
        );
        ActionToastScope.maybeOf(centerCtx)?.showInfo('已保存设置');
        await tester.pump();

        final centerRectClosed = tester.getRect(
          find.byKey(const Key('shell.centerStage')),
        );
        final toastRectClosed = tester.getRect(
          find.byKey(const Key('shell.actionToast')),
        );
        final centerSendRect = tester.getRect(
          find.descendant(
            of: find.byKey(const Key('shell.centerStage')),
            matching: find.byKey(const Key('shell.composerSendButton')),
          ),
        );
        expect(
          toastRectClosed.center.dx,
          closeTo(centerRectClosed.center.dx, 1.5),
        );
        expect(
          toastRectClosed.left,
          greaterThanOrEqualTo(centerRectClosed.left),
        );
        expect(
          toastRectClosed.right,
          lessThanOrEqualTo(centerRectClosed.right),
        );
        expect(toastRectClosed.width, lessThanOrEqualTo(460.0));
        expect(toastRectClosed.overlaps(centerSendRect), isFalse);
        expect(toastRectClosed.bottom, lessThan(centerSendRect.top));

        // Dismiss before opening right dock.
        await tester.tap(find.byKey(const Key('shell.actionToast.dismiss')));
        await tester.pumpAndSettle();

        // 2) RightDockPane open + Work stage inline TicketInspectorPane:
        //    archive T-100; undo toast centers over CenterStagePane and does
        //    NOT overlap the inline task detail composerSendButton, and the
        //    send button is immediately clickable.
        await tester.tap(
          find.byKey(const Key('shell.toggleRightInspectorButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.card.T-100')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.rightPanel.archiveTicket')),
        );
        await tester.pumpAndSettle();

        final centerRectOpen = tester.getRect(
          find.byKey(const Key('shell.centerStage')),
        );
        final toastRectDetail = tester.getRect(
          find.byKey(const Key('shell.actionToast')),
        );
        final rightPanelField = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerField')),
        );
        final rightPanelSend = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerSendButton')),
        );
        final rightPanelSendRect = tester.getRect(rightPanelSend);

        expect(
          toastRectDetail.center.dx,
          closeTo(centerRectOpen.center.dx, 1.5),
        );
        expect(toastRectDetail.left, greaterThanOrEqualTo(centerRectOpen.left));
        expect(toastRectDetail.right, lessThanOrEqualTo(centerRectOpen.right));
        expect(toastRectDetail.width, lessThanOrEqualTo(460.0));
        expect(toastRectDetail.overlaps(rightPanelSendRect), isFalse);
        await tester.enterText(rightPanelField, 'follow up while toast open');
        await tester.pump();
        await tester.tap(rightPanelSend);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(fake.calls, contains('reopen:T-100:follow up while toast open'));
      },
    );

    testWidgets(
      'medium shell centers toast inside CenterStagePane bounds when RightDockPane is closed or open',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(900, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
        );
        await tester.pumpAndSettle();

        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.mediumLayout')), findsOneWidget);

        // RightDockPane closed.
        final centerCtx = tester.element(
          find.byKey(const Key('shell.centerStage')),
        );
        ActionToastScope.maybeOf(centerCtx)?.showInfo('中等视口提示');
        await tester.pump();

        final centerRect = tester.getRect(
          find.byKey(const Key('shell.centerStage')),
        );
        final toastRectClosed = tester.getRect(
          find.byKey(const Key('shell.actionToast')),
        );
        expect(toastRectClosed.center.dx, closeTo(centerRect.center.dx, 1.5));
        expect(toastRectClosed.left, greaterThanOrEqualTo(centerRect.left));
        expect(toastRectClosed.right, lessThanOrEqualTo(centerRect.right));
        expect(toastRectClosed.width, lessThanOrEqualTo(460.0));

        // Open overlay RightDockPane on medium layout.
        await tester.tap(
          find.byKey(const Key('shell.toggleRightInspectorButton')),
        );
        await tester.pumpAndSettle();

        final toastRectOpen = tester.getRect(
          find.byKey(const Key('shell.actionToast')),
        );
        expect(toastRectOpen.center.dx, closeTo(centerRect.center.dx, 1.5));
        expect(toastRectOpen.left, greaterThanOrEqualTo(centerRect.left));
        expect(toastRectOpen.right, lessThanOrEqualTo(centerRect.right));
        expect(toastRectOpen.width, lessThanOrEqualTo(460.0));
      },
    );

    testWidgets(
      'compact shell anchors toast centered above _CompactBottomNav and active composer without clipping',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layoutCubit),
        );
        await tester.pumpAndSettle();

        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.compactLayout')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.bottomNavigationBar')),
          findsOneWidget,
        );

        // 1) Workbench section (both _CompactBottomNav and WorkbenchComposer active).
        final centerCtx = tester.element(
          find.byKey(const Key('shell.centerStage')),
        );
        ActionToastScope.maybeOf(centerCtx)
            ?.showUndo(message: '已归档工单', onUndo: () {});
        await tester.pump();

        final bottomNavRect = tester.getRect(
          find.byKey(const Key('shell.bottomNavigationBar')),
        );
        final compactComposerSendRect = tester.getRect(
          find.byKey(const Key('shell.composerSendButton')),
        );
        final compactToastWorkbench = tester.getRect(
          find.byKey(const Key('shell.actionToast')),
        );

        expect(compactToastWorkbench.center.dx, closeTo(390 / 2, 1.5));
        expect(compactToastWorkbench.left, greaterThanOrEqualTo(16.0));
        expect(compactToastWorkbench.right, lessThanOrEqualTo(390 - 16.0));
        expect(compactToastWorkbench.width, lessThanOrEqualTo(460.0));
        expect(compactToastWorkbench.overlaps(bottomNavRect), isFalse);
        expect(compactToastWorkbench.bottom, lessThan(bottomNavRect.top));
        expect(
          compactToastWorkbench.overlaps(compactComposerSendRect),
          isFalse,
        );
        expect(
          compactToastWorkbench.bottom,
          lessThan(compactComposerSendRect.top),
        );

        // 2) Switch to Work section (no center composer, only _CompactBottomNav).
        layoutCubit.selectSection(NavSection.work);
        await tester.pumpAndSettle();

        final compactToastBoard = tester.getRect(
          find.byKey(const Key('shell.actionToast')),
        );
        expect(compactToastBoard.center.dx, closeTo(390 / 2, 1.5));
        expect(compactToastBoard.left, greaterThanOrEqualTo(16.0));
        expect(compactToastBoard.right, lessThanOrEqualTo(390 - 16.0));
        expect(compactToastBoard.overlaps(bottomNavRect), isFalse);
        expect(compactToastBoard.bottom, lessThan(bottomNavRect.top));
      },
    );
  });
}
