import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/ui_labels.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/owner_watch_chips.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_search_query.dart';
import 'package:superagent_gui/features/governance/ui/cron/cron_watches_tab.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_metadata_strip.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/ticket_inspector_pane.dart';

import 'support/fake_transport.dart';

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

Future<ConnectionStorage> _createStorage() async {
  SharedPreferences.setMockInitialValues({});
  return ConnectionStorage(await SharedPreferences.getInstance());
}

void main() {
  group('Wakeup and watch formatters & search schema', () {
    final fixedNow = DateTime(2026, 12, 29, 20, 0);

    test('watchTriggerModeLabel localizes known trigger modes', () {
      expect(watchTriggerModeLabel('once'), '单次触发');
      expect(watchTriggerModeLabel('continuous'), '持续监听');
      expect(watchTriggerModeLabel('recurring'), '持续监听');
      expect(watchTriggerModeLabel('custom'), 'custom');
    });

    test('formatWakeupEtaCompact and formatWakeupSchedule handle ranges', () {
      expect(formatWakeupEtaCompact(0, now: fixedNow), '');
      expect(formatWakeupSchedule(0, now: fixedNow), '待定');

      final dueNow = fixedNow.millisecondsSinceEpoch;
      expect(formatWakeupEtaCompact(dueNow, now: fixedNow), '即将触发');

      final in30s = fixedNow
          .add(const Duration(seconds: 30))
          .millisecondsSinceEpoch;
      expect(formatWakeupEtaCompact(in30s, now: fixedNow), '< 1 分钟');

      final in21m = fixedNow
          .add(const Duration(minutes: 21))
          .millisecondsSinceEpoch;
      expect(formatWakeupEtaCompact(in21m, now: fixedNow), '21 分钟后');
      expect(formatWakeupSchedule(in21m, now: fixedNow), '21 分钟后（20:21）');

      final in2h15m = fixedNow
          .add(const Duration(hours: 2, minutes: 15))
          .millisecondsSinceEpoch;
      expect(formatWakeupEtaCompact(in2h15m, now: fixedNow), '2 小时 15 分后');
      expect(formatWakeupSchedule(in2h15m, now: fixedNow), '2 小时 15 分后（22:15）');

      final in8h = fixedNow
          .add(const Duration(hours: 8))
          .millisecondsSinceEpoch;
      expect(formatWakeupEtaCompact(in8h, now: fixedNow), '8 小时后');
      expect(formatWakeupSchedule(in8h, now: fixedNow), '8 小时后（12-30 04:00）');

      final in3d = fixedNow.add(const Duration(days: 3)).millisecondsSinceEpoch;
      expect(formatWakeupEtaCompact(in3d, now: fixedNow), '01-01 20:00');
      expect(formatWakeupSchedule(in3d, now: fixedNow), '将于 01-01 20:00 触发');
    });

    test('kWatchWakeupSearchSchema matches qualifiers and computes facets', () {
      const wakeups = [
        ScheduledWakeupView(
          id: 'wu-1',
          ownerKind: 'plan',
          ownerId: '20',
          wakeKey: 's15-ci5-watch',
          about: 'CI #5 still compiling',
          wakeAt: 1798547000000,
        ),
      ];
      const watches = [
        ExternalWatchView(
          id: 'w-1',
          ownerKind: 'plan',
          ownerId: '20',
          integrationId: 'gitlab-main',
          mode: 'webhook',
          label: 'MR #101',
          triggerMode: 'once',
          status: 'active',
        ),
        ExternalWatchView(
          id: 'w-2',
          ownerKind: 'ticket',
          ownerId: 'T-9',
          integrationId: 'mcp-gh',
          mode: 'mcp_poll',
          label: 'PR #42',
          triggerMode: 'continuous',
          status: 'active',
        ),
      ];

      final wakeupQuery = parseWatchWakeupSearchQuery('type:wakeup owner:plan');
      expect(
        matchesWakeupSearchQuery(
          wakeupQuery,
          wakeups.single,
          ownerTitle: 'Release Plan',
        ),
        isTrue,
      );
      expect(matchesWatchSearchQuery(wakeupQuery, watches[0]), isFalse);

      final pollQuery = parseWatchWakeupSearchQuery('type:定时轮询 owner:工单');
      expect(matchesWakeupSearchQuery(pollQuery, wakeups.single), isFalse);
      expect(matchesWatchSearchQuery(pollQuery, watches[0]), isFalse);
      expect(matchesWatchSearchQuery(pollQuery, watches[1]), isTrue);

      final titleQuery = parseWatchWakeupSearchQuery('Release Plan');
      expect(
        matchesWakeupSearchQuery(
          titleQuery,
          wakeups.single,
          ownerTitle: 'Release Plan',
        ),
        isTrue,
      );

      final facets = buildWatchWakeupSearchFacets(wakeups, watches);
      expect(facets.valuesFor('type').map((f) => (f.value, f.count)).toSet(), {
        ('wakeup', 1),
        ('webhook', 1),
        ('mcp_poll', 1),
      });
      expect(facets.valuesFor('owner').map((f) => (f.value, f.count)).toSet(), {
        ('plan', 2),
        ('ticket', 1),
      });
    });
  });

  group('PluginsStage wakeup removal', () {
    testWidgets('hides summary card when only wakeups exist', (tester) async {
      final storage = await _createStorage();
      final conn = ConnectionBloc(
        storage: storage,
        clientFactory: ({required baseUrl, required token}) => FakeTransport(),
      );
      final gov = GovernanceBloc(connection: conn);
      final scroll = ScrollController();
      addTearDown(() {
        scroll.dispose();
        gov.close();
        conn.close();
      });

      await tester.pumpWidget(
        BlocProvider.value(
          value: gov,
          child: _wrapForui(
            PluginsStage(
              conn: const HubConnectionState(
                user: HubUser(login: 'admin', admin: true),
              ),
              gov: const GovernanceState(
                wakeups: [
                  ScheduledWakeupView(
                    id: 'wu-only',
                    ownerKind: 'plan',
                    ownerId: '20',
                    wakeKey: 's15-ci5-watch',
                    about: 'recheck pipeline',
                    wakeAt: 1798547000000,
                    status: 'pending',
                  ),
                ],
              ),
              scrollController: scroll,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.integrations.watchesSummary')),
        findsNothing,
      );
      expect(find.textContaining('s15-ci5-watch'), findsNothing);
    });

    testWidgets(
      'shows only active non-mcp watches and excludes wakeups when both exist',
      (tester) async {
        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final gov = GovernanceBloc(connection: conn);
        final scroll = ScrollController();
        addTearDown(() {
          scroll.dispose();
          gov.close();
          conn.close();
        });

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              PluginsStage(
                conn: const HubConnectionState(
                  user: HubUser(login: 'admin', admin: true),
                ),
                gov: const GovernanceState(
                  watches: [
                    ExternalWatchView(
                      id: 'w-webhook',
                      ownerKind: 'plan',
                      ownerId: '20',
                      integrationId: 'gitlab',
                      mode: 'webhook',
                      label: 'MR #20 pipeline',
                      status: 'active',
                    ),
                    ExternalWatchView(
                      id: 'w-cancelled',
                      ownerKind: 'plan',
                      ownerId: '20',
                      integrationId: 'gitlab',
                      mode: 'webhook',
                      label: 'Old cancelled watch',
                      status: 'cancelled',
                    ),
                  ],
                  wakeups: [
                    ScheduledWakeupView(
                      id: 'wu-20',
                      ownerKind: 'plan',
                      ownerId: '20',
                      wakeKey: 's15-ci5-watch',
                      about: 'recheck pipeline',
                      wakeAt: 1798547000000,
                      status: 'pending',
                    ),
                  ],
                ),
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.integrations.watchesSummary')),
          findsOneWidget,
        );
        expect(find.text('活跃监听（1）'), findsOneWidget);
        expect(find.textContaining('MR #20 pipeline'), findsOneWidget);
        expect(find.textContaining('Old cancelled watch'), findsNothing);
        expect(find.textContaining('s15-ci5-watch'), findsNothing);
      },
    );
  });

  group('CronStage Option A redesign', () {
    testWidgets(
      'switches between 周期任务 and 临时复查与监听 tabs, disables all jobs, and drills into detail view',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final storage = await _createStorage();
        final fake = FakeTransport()
          ..currentCronJobs = [
            const CronJobView(
              job: 'daily-digest',
              enabled: true,
              prompt: 'Summarize PRs',
              at: ['09:00'],
            ),
          ]
          ..currentWakeups = [
            const ScheduledWakeupView(
              id: 'wu-20',
              ownerKind: 'plan',
              ownerId: '20',
              wakeKey: 's15-ci5-watch',
              about: 'CI #5 still compiling',
              wakeAt: 1798547000000,
              status: 'pending',
              canCancel: true,
            ),
          ]
          ..currentWatches = [
            const ExternalWatchView(
              id: 'w-20',
              ownerKind: 'plan',
              ownerId: '20',
              integrationId: 'gitlab',
              mode: 'webhook',
              label: 'Pipeline 754',
              triggerMode: 'once',
              status: 'active',
              canCancel: true,
            ),
          ];

        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final plans = PlansBloc(connection: conn);
        final layout = ShellLayoutCubit(storage: storage);
        final scroll = ScrollController();
        addTearDown(() async {
          scroll.dispose();
          await layout.close();
          await plans.close();
          await gov.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: plans),
              BlocProvider.value(value: layout),
            ],
            child: _wrapForui(
              BlocBuilder<GovernanceBloc, GovernanceState>(
                builder: (ctx, govState) => CronStage(
                  conn: conn.state,
                  gov: govState,
                  scrollController: scroll,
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

        // Tab badge reflects pending wakeup + active watch (2).
        expect(
          find.byKey(const Key('shell.cron.watchesBadge')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.cron.watchesBadge')),
            matching: find.text('2'),
          ),
          findsOneWidget,
        );

        // Open detail view and return via back button.
        await tester.tap(find.byKey(const Key('shell.cron.item.daily-digest')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.cron.detail.daily-digest')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.cron.detail.back')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.cron.item.daily-digest')),
          findsOneWidget,
        );

        // Overflow menu disables all enabled jobs after confirmation with one summary toast.
        await tester.tap(find.byKey(const Key('shell.cron.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.menu.disableAll')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('cron/save:daily-digest'));
        expect(gov.state.cronJobs.single.enabled, isFalse);
        expect(find.text('已停用全部定时任务'), findsOneWidget);

        // Switch to 临时复查与监听 tab.
        await tester.tap(find.byKey(const Key('shell.cron.tab.watches')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.cron.watchesTab')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.cron.wakeup.wu-20')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.cron.watch.w-20')), findsOneWidget);
        // Primary creation CTA is hidden on Tab 2.
        expect(find.byKey(const Key('shell.cron.newButton')), findsNothing);

        // Cancel wakeup and watch -> confirmation dialog -> confirmed toasts emitted.
        await tester.tap(
          find.byKey(const Key('shell.cron.wakeup.cancel.wu-20')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.cron.wakeup.wu-20')), findsNothing);
        expect(find.text('已取消定时复查'), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.cron.watch.cancel.w-20')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.cron.watch.w-20')), findsNothing);
        expect(
          find.byKey(const Key('shell.cron.watches.empty')),
          findsOneWidget,
        );
        expect(find.text('已取消外部监听'), findsOneWidget);
      },
    );

    testWidgets(
      'CronWatchesTab filters by type/owner, clears filters, and jumps to Plan & Ticket owners',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final storage = await _createStorage();
        final fake = FakeTransport()
          ..currentPlans = [
            const PlanDetailView(
              id: 20,
              slug: 'ci-rollout',
              title: 'CI 灰度发布计划',
              status: PlanStatus.executing,
            ),
          ];

        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final plans = PlansBloc(connection: conn);
        final layout = ShellLayoutCubit(storage: storage);
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        final refNow = DateTime(2026, 12, 29, 20, 0);
        var refreshed = false;

        addTearDown(() async {
          await detailBloc.close();
          await board.close();
          await layout.close();
          await plans.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: plans),
              BlocProvider.value(value: layout),
              BlocProvider.value(value: detailBloc),
            ],
            child: _wrapForui(
              SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: CronWatchesTab(
                  now: refNow,
                  wakeups: [
                    ScheduledWakeupView(
                      id: 'wu-plan',
                      ownerKind: 'plan',
                      ownerId: '20',
                      wakeKey: 's15-ci5-watch',
                      about: 'Recheck pipeline 754',
                      wakeAt: refNow
                          .add(const Duration(minutes: 21))
                          .millisecondsSinceEpoch,
                      autoChainCount: 2,
                    ),
                  ],
                  watches: const [
                    ExternalWatchView(
                      id: 'w-ticket',
                      ownerKind: 'ticket',
                      ownerId: 'T-42',
                      integrationId: 'gitlab-mcp',
                      mode: 'mcp_poll',
                      label: 'MR #42 status',
                      triggerMode: 'continuous',
                      intervalSec: 30,
                      lastError: 'HTTP 502',
                    ),
                  ],
                  onRefresh: () => refreshed = true,
                  onCancelWakeup: (_) {},
                  onCancelWatch: (_) {},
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

        expect(find.text('活跃中 · 2'), findsOneWidget);
        expect(find.textContaining('21 分钟后（20:21）'), findsOneWidget);
        expect(find.text('第 2 轮'), findsOneWidget);
        expect(find.text('计划：CI 灰度发布计划'), findsOneWidget);
        expect(find.text('最近异常：HTTP 502'), findsOneWidget);

        // Refresh button calls callback.
        await tester.tap(find.byKey(const Key('shell.cron.watches.refresh')));
        await tester.pumpAndSettle();
        expect(refreshed, isTrue);

        // Search filters by owner:ticket.
        await tester.enterText(
          find.byKey(const Key('shell.cron.watches.search')),
          'owner:ticket',
        );
        await tester.pumpAndSettle();
        expect(find.text('活跃中 · 1 / 2'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.cron.watch.w-ticket')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.cron.wakeup.wu-plan')),
          findsNothing,
        );

        // Empty filtered state & clear button.
        await tester.enterText(
          find.byKey(const Key('shell.cron.watches.search')),
          'no-match-xyz',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.cron.watches.emptyFiltered')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.cron.watches.clearFilters')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.cron.wakeup.wu-plan')),
          findsOneWidget,
        );

        // Jump to Plan owner.
        await tester.tap(
          find.byKey(const Key('shell.cron.wakeup.openOwner.wu-plan')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.section, NavSection.work);
        expect(layout.state.boardViewMode, 'plans');
        expect(plans.state.selectedPlanId, 20);

        // Jump to Ticket owner.
        await tester.tap(
          find.byKey(const Key('shell.cron.watch.openOwner.w-ticket')),
        );
        await tester.pumpAndSettle();
        expect(detailBloc.state.openTicketId, 'T-42');
      },
    );
  });

  group('Local context watch/wakeup chips', () {
    testWidgets('OwnerWatchChips and PlanMetadataStrip render wakeup ETA', (
      tester,
    ) async {
      final refNow = DateTime(2026, 12, 29, 20, 0);
      final wakeAt = refNow
          .add(const Duration(minutes: 21))
          .millisecondsSinceEpoch;
      String? cancelledWatch;
      String? cancelledWakeup;

      await tester.pumpWidget(
        _wrapForui(
          OwnerWatchChips(
            now: refNow,
            stripKey: const Key('test.ownerWatchChips'),
            watches: const [
              ExternalWatchView(
                id: 'w-1',
                ownerKind: 'plan',
                ownerId: '7',
                integrationId: 'gh',
                mode: 'mcp_poll',
                label: 'PR #42',
                canCancel: true,
              ),
            ],
            wakeups: [
              ScheduledWakeupView(
                id: 'wu-1',
                ownerKind: 'plan',
                ownerId: '7',
                wakeKey: 'ci-check',
                about: 'Check CI',
                wakeAt: wakeAt,
                canCancel: true,
              ),
            ],
            cancelWatchKeyPrefix: 'test.cancelWatch',
            cancelWakeupKeyPrefix: 'test.cancelWakeup',
            onCancelWatch: (id) => cancelledWatch = id,
            onCancelWakeup: (id) => cancelledWakeup = id,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('监听: PR #42'), findsOneWidget);
      expect(find.text('复查: ci-check · 21 分钟后'), findsOneWidget);

      await tester.tap(find.byKey(const Key('test.cancelWatch.w-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
      await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('test.cancelWakeup.wu-1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
      await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
      await tester.pumpAndSettle();
      expect(cancelledWatch, 'w-1');
      expect(cancelledWakeup, 'wu-1');

      const plan = PlanDetailView(
        id: 7,
        slug: 'watch-plan',
        title: 'Watch Plan',
        summary: 'Summary',
        bodyMarkdown: '# Watch Plan',
        status: PlanStatus.executing,
      );
      await tester.pumpWidget(
        _wrapForui(
          PlanMetadataStrip(
            plan: plan,
            gov: GovernanceState(
              wakeups: [
                ScheduledWakeupView(
                  id: 'wu-plan',
                  ownerKind: 'plan',
                  ownerId: '7',
                  wakeKey: 'ci-check',
                  about: 'Check CI',
                  wakeAt: DateTime.now()
                      .add(const Duration(minutes: 15))
                      .millisecondsSinceEpoch,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('plans.detail.watches.7')), findsOneWidget);
      expect(find.textContaining('复查: ci-check · '), findsOneWidget);
    });

    testWidgets(
      'TicketInspectorPane displays and cancels ticket-owned watches and wakeups',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final storage = await _createStorage();
        final fake = FakeTransport()
          ..currentWatches = [
            const ExternalWatchView(
              id: 'w-t1',
              ownerKind: 'ticket',
              ownerId: 'T-1',
              integrationId: 'gitlab',
              mode: 'webhook',
              label: 'MR #1 pipeline',
              status: 'active',
              canCancel: true,
            ),
          ]
          ..currentWakeups = [
            ScheduledWakeupView(
              id: 'wu-t1',
              ownerKind: 'ticket',
              ownerId: 'T-1',
              wakeKey: 'retry-check',
              about: 'Recheck after deploy',
              wakeAt: DateTime.now()
                  .add(const Duration(minutes: 10))
                  .millisecondsSinceEpoch,
              status: 'pending',
              canCancel: true,
            ),
          ];

        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        final session = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detailBloc,
        );
        final layout = ShellLayoutCubit(storage: storage);

        addTearDown(() async {
          await layout.close();
          await session.close();
          await detailBloc.close();
          await board.close();
          await gov.close();
          await conn.close();
        });

        const ticket = TicketSummary(
          id: 'T-1',
          shortName: 'deploy-fix',
          title: 'Fix deploy pipeline',
          phase: TicketPhase.working,
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: session),
              BlocProvider.value(value: layout),
            ],
            child: _wrapForui(
              BlocBuilder<GovernanceBloc, GovernanceState>(
                builder: (ctx, govState) => TicketInspectorPane(
                  inspectorTab: layout.state.inspectorTab,
                  monoFontFamily: layout.state.monoFontFamily,
                  monoFontSize: layout.state.monoFontSize,
                  gov: govState,
                  detail: const TicketDetailState(
                    openTicketId: 'T-1',
                    ticket: ticket,
                  ),
                  isAdmin: true,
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
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(const Key('tickets.inspector.watches.T-1')),
          findsOneWidget,
        );
        expect(find.text('监听: MR #1 pipeline'), findsOneWidget);
        expect(find.textContaining('复查: retry-check · '), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('tickets.inspector.cancelWatch.w-t1')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('watches/cancel:watch:w-t1'));
        expect(find.text('监听: MR #1 pipeline'), findsNothing);

        await tester.tap(
          find.byKey(const Key('tickets.inspector.cancelWakeup.wu-t1')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('watches/cancel:wakeup:wu-t1'));
        expect(
          find.byKey(const Key('tickets.inspector.watches.T-1')),
          findsNothing,
        );
      },
    );
  });
}
