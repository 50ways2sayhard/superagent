import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/core/widgets/layout_primitives.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/observability_stage.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_hooks_panel.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/board/board_stage.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

Widget _wrapTestApp(Widget child) {
  return MaterialApp(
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
  group('CompactActionCluster', () {
    testWidgets(
      'renders inline buttons on wide widths and collapses secondary actions into accessible FPopoverMenu on narrow widths',
      (tester) async {
        var primaryTaps = 0;
        var toggleTaps = 0;
        var disabledTaps = 0;
        var deleteTaps = 0;

        Widget buildCluster(double width) {
          return _wrapTestApp(
            Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: CompactActionCluster(
                  collapseBelowWidth: 420,
                  overflowButtonKey: const Key('test.cluster.more'),
                  leading: const Text('post-merge-cleanup'),
                  primaryAction: CompactActionItem(
                    key: const Key('test.cluster.primary'),
                    label: '测试',
                    onPress: () => primaryTaps++,
                  ),
                  secondaryActions: [
                    CompactActionItem(
                      key: const Key('test.cluster.toggle'),
                      label: '停用',
                      icon: LucideIcons.circlePause,
                      onPress: () => toggleTaps++,
                    ),
                    CompactActionItem(
                      key: const Key('test.cluster.disabled'),
                      label: '已禁用项',
                      icon: LucideIcons.pencil,
                      onPress: null,
                    ),
                    CompactActionItem(
                      key: const Key('test.cluster.delete'),
                      label: '删除',
                      icon: LucideIcons.trash2,
                      destructive: true,
                      onPress: () => deleteTaps++,
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        // Wide layout: all actions inline, no ellipsis trigger.
        await tester.pumpWidget(buildCluster(520));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('test.cluster.primary')), findsOneWidget);
        expect(find.byKey(const Key('test.cluster.toggle')), findsOneWidget);
        expect(find.byKey(const Key('test.cluster.disabled')), findsOneWidget);
        expect(find.byKey(const Key('test.cluster.delete')), findsOneWidget);
        expect(find.byKey(const Key('test.cluster.more')), findsNothing);

        await tester.tap(find.byKey(const Key('test.cluster.primary')));
        await tester.tap(find.byKey(const Key('test.cluster.toggle')));
        await tester.tap(find.byKey(const Key('test.cluster.delete')));
        await tester.pumpAndSettle();
        expect(primaryTaps, 1);
        expect(toggleTaps, 1);
        expect(deleteTaps, 1);

        // Narrow layout: primary inline + ellipsis trigger opening FPopoverMenu.
        await tester.pumpWidget(buildCluster(320));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('test.cluster.primary')), findsOneWidget);
        expect(find.byKey(const Key('test.cluster.more')), findsOneWidget);
        expect(find.byKey(const Key('test.cluster.toggle')), findsNothing);
        expect(find.byKey(const Key('test.cluster.delete')), findsNothing);

        // Accessibility & minimum 24x24 hit target check.
        final triggerFinder = find.byKey(const Key('test.cluster.more'));
        final triggerSize = tester.getSize(triggerFinder);
        expect(triggerSize.width, greaterThanOrEqualTo(24));
        expect(triggerSize.height, greaterThanOrEqualTo(24));
        final iconBtn = tester.widget<AppIconButton>(triggerFinder);
        expect(iconBtn.semanticLabel, '更多操作');

        // Open popover menu and inspect enabled/disabled/destructive items & group divider.
        await tester.tap(triggerFinder);
        await tester.pumpAndSettle();

        final menu = tester.widget<SaMenu>(find.byType(SaMenu));
        final entries = menu.entriesBuilder!(
          tester.element(find.byType(SaMenu)),
        );
        expect(entries.whereType<SaMenuDivider>(), hasLength(1));
        final actionItems = entries.whereType<SaMenuItem>().toList();
        expect(actionItems.where((i) => i.destructive), hasLength(1));

        expect(find.byKey(const Key('test.cluster.toggle')), findsOneWidget);
        expect(find.byKey(const Key('test.cluster.disabled')), findsOneWidget);
        expect(find.byKey(const Key('test.cluster.delete')), findsOneWidget);

        final disabledItem = tester.widget<GestureDetector>(
          find.byKey(const Key('test.cluster.disabled')),
        );
        expect(disabledItem.onTap, isNull);
        final disabledSem = tester.widget<Semantics>(
          find
              .ancestor(
                of: find.byKey(const Key('test.cluster.disabled')),
                matching: find.byWidgetPredicate(
                  (w) => w is Semantics && w.properties.button == true,
                ),
              )
              .first,
        );
        expect(disabledSem.properties.enabled, isFalse);

        final deleteText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('test.cluster.delete')),
            matching: find.text('删除'),
          ),
        );
        expect(
          deleteText.style?.color,
          anyOf(SaTokens.dark.error, SaTokens.light.error),
        );

        // Tap toggle inside popover.
        await tester.tap(find.byKey(const Key('test.cluster.toggle')));
        await tester.pumpAndSettle();
        expect(toggleTaps, 2);

        // Reopen popover and tap destructive delete.
        await tester.tap(triggerFinder);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('test.cluster.delete')));
        await tester.pumpAndSettle();
        expect(deleteTaps, 2);
        expect(disabledTaps, 0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'supports primaryAction == null and preserves disabled styling on destructive inline buttons',
      (tester) async {
        var actionTaps = 0;

        Widget buildCluster(double width) {
          return _wrapTestApp(
            Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                child: CompactActionCluster(
                  collapseBelowWidth: 360,
                  overflowButtonKey: const Key('test.noPrimary.more'),
                  leading: const Text('drawer-item'),
                  secondaryActions: [
                    CompactActionItem(
                      key: const Key('test.noPrimary.edit'),
                      label: '编辑',
                      icon: LucideIcons.pencil,
                      onPress: () => actionTaps++,
                    ),
                    const CompactActionItem(
                      key: Key('test.noPrimary.disabledDelete'),
                      label: '禁用删除',
                      icon: LucideIcons.trash2,
                      destructive: true,
                      onPress: null,
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        // Wide layout: secondary actions render inline; disabled destructive button
        // must not force destructive TextStyle color over FButton's disabled foreground.
        await tester.pumpWidget(buildCluster(480));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('test.noPrimary.more')), findsNothing);
        expect(find.byKey(const Key('test.noPrimary.edit')), findsOneWidget);
        expect(
          find.byKey(const Key('test.noPrimary.disabledDelete')),
          findsOneWidget,
        );
        final disabledDeleteText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('test.noPrimary.disabledDelete')),
            matching: find.text('禁用删除'),
          ),
        );
        expect(disabledDeleteText.style, isNull);

        // Narrow layout with primaryAction == null: only ellipsis trigger is inline.
        await tester.pumpWidget(buildCluster(260));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('test.noPrimary.more')), findsOneWidget);
        expect(find.byKey(const Key('test.noPrimary.edit')), findsNothing);
        expect(
          find.byKey(const Key('test.noPrimary.disabledDelete')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('test.noPrimary.more')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('test.noPrimary.edit')), findsOneWidget);
        expect(
          find.byKey(const Key('test.noPrimary.disabledDelete')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('test.noPrimary.edit')));
        await tester.pumpAndSettle();
        expect(actionTaps, 1);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('HooksStage responsive action cluster', () {
    testWidgets(
      'collapses toolbar and secondary hook/run actions at 390px without overflow, and shows inline buttons at 1280px',
      (tester) async {
        final storage = await _createStorage();
        final fake = FakeTransport()
          ..currentHooks = const [
            HookConfigView(
              id: 'post-merge-cleanup',
              name: 'post-merge-cleanup',
              enabled: true,
              scope: 'global',
              on: ['plan.completed'],
              action: HookCommandActionView(
                command: 'scripts/cleanup-worktree.sh --prune',
              ),
            ),
          ]
          ..currentHookRuns = const [
            HookRunView(
              id: 'hr_1',
              hookId: 'post-merge-cleanup',
              hookName: 'post-merge-cleanup',
              sourceScope: 'global',
              event: 'plan.completed',
              entityId: '1',
              planId: 1,
              planSlug: 'demo',
              command: 'scripts/cleanup-worktree.sh --prune',
              cwd: '/tmp',
              status: 'failed',
              error: 'exit code 1',
              logPath: '/tmp/hr_1.log',
              durationMs: 1200,
            ),
          ];

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
            ],
            child: _wrapTestApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => HooksStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scroll,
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
        expect(tester.takeException(), isNull);

        // Compact toolbar uses icon-only refresh button.
        expect(
          find.byKey(const Key('shell.hooks.refreshRuns')),
          findsOneWidget,
        );
        expect(
          tester.widget(find.byKey(const Key('shell.hooks.refreshRuns'))),
          isA<AppIconButton>(),
        );
        expect(find.text('刷新运行记录'), findsNothing);

        // Hook card keeps primary 测试 inline and hides secondary actions in ellipsis menu.
        expect(
          find.byKey(const Key('shell.hooks.card.post-merge-cleanup.test')),
          findsOneWidget,
        );
        final cardMore = find.byKey(
          const Key('shell.hooks.card.post-merge-cleanup.moreMenu'),
        );
        expect(cardMore, findsOneWidget);
        expect(find.text('停用'), findsNothing);
        expect(find.text('编辑'), findsNothing);
        expect(find.text('删除'), findsNothing);

        // Open card menu -> verify 停用, 编辑, 删除 (destructive).
        await tester.tap(cardMore);
        await tester.pumpAndSettle();
        expect(find.text('停用'), findsOneWidget);
        expect(find.text('编辑'), findsOneWidget);
        expect(find.text('删除'), findsOneWidget);
        final deleteText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(
              const Key('shell.hooks.card.post-merge-cleanup.delete'),
            ),
            matching: find.text('删除'),
          ),
        );
        expect(
          deleteText.style?.color,
          anyOf(SaTokens.dark.error, SaTokens.light.error),
        );

        // Tap 停用 inside popover -> dispatches hooks/save.
        fake.calls.clear();
        await tester.tap(
          find.byKey(const Key('shell.hooks.card.post-merge-cleanup.toggle')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('hooks/save:post-merge-cleanup'));

        // Reopen menu -> tap 编辑 -> opens editor dialog, then close it.
        await tester.tap(cardMore);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.hooks.card.post-merge-cleanup.edit')),
        );
        await tester.pumpAndSettle();
        expect(find.text('编辑生命周期 Hook'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();

        // Reopen menu -> tap 删除 -> opens confirm dialog, then cancel.
        await tester.tap(cardMore);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.hooks.card.post-merge-cleanup.delete')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // Hook run row keeps 日志 inline and puts 重试 in ellipsis menu.
        final runMore = find.byKey(const Key('shell.hooks.run.hr_1.moreMenu'));
        await tester.scrollUntilVisible(
          runMore,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.hooks.run.hr_1.log')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.hooks.run.hr_1.retry')),
          findsNothing,
        );
        await tester.tap(runMore);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.hooks.run.hr_1.retry')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('hooks/retry:hr_1'));

        // Switch to wide desktop viewport: inline buttons appear, ellipsis menus disappear.
        tester.view.physicalSize = const Size(1280, 900);
        await tester.pumpAndSettle();
        expect(find.text('刷新运行记录'), findsOneWidget);
        expect(cardMore, findsNothing);
        expect(
          find.byKey(const Key('shell.hooks.card.post-merge-cleanup.edit')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.hooks.card.post-merge-cleanup.delete')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('ObservabilityStage responsive health anomaly cards', () {
    testWidgets(
      'keeps primary action inline and collapses secondary actions into FPopoverMenu at 390px, inline at 900px',
      (tester) async {
        final storage = await _createStorage();
        final fake = FakeTransport()
          ..currentStatus = const HubStatus(
            code: 1,
            items: [
              HubStatusItem(
                kind: 'effect_gave_up',
                id: 42,
                ticketId: 'T-1042',
                title: '修复侧栏折叠抖动',
                reason: 'Agent worker exceeded 15m heartbeat window',
              ),
              HubStatusItem(
                kind: 'effect_gave_up',
                id: 43,
                ticketId: 'T-1043',
                title: '检查异步队列积压',
                reason: 'Outbox delivery failed 3 times',
              ),
              HubStatusItem(
                kind: 'hub_paused',
                reason: 'Hub paused by operator',
              ),
            ],
          );

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final insightsBloc = InsightsBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await insightsBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: insightsBloc),
            ],
            child: _wrapTestApp(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) => BlocBuilder<InsightsBloc, InsightsState>(
                  builder: (_, insights) => ObservabilityStage(
                    conn: conn,
                    insights: insights,
                    scrollController: scroll,
                    initialTab: ObservabilitySubTab.health,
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
        expect(tester.takeException(), isNull);

        // At 390px: primary 查看工单 → and 恢复运行 stay inline; 重试 and 忽略 are in popover.
        expect(
          find.byKey(const Key('shell.health.jump.T-1042')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.health.resumeHub')), findsOneWidget);
        expect(find.byKey(const Key('shell.health.retry.42')), findsNothing);
        expect(find.byKey(const Key('shell.health.dismiss.42')), findsNothing);

        final moreTrigger = find.byKey(
          const Key('shell.health.item.42.moreMenu'),
        );
        expect(moreTrigger, findsOneWidget);
        await tester.tap(moreTrigger);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.health.retry.42')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.health.dismiss.42')),
          findsOneWidget,
        );

        // Tap 重试 inside popover -> dispatches health/retry.
        fake.calls.clear();
        await tester.tap(find.byKey(const Key('shell.health.retry.42')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('health/retry:effect:42'));

        // Open item 43 popover and tap 忽略 -> hides optimistically with undo toast.
        final moreTrigger43 = find.byKey(
          const Key('shell.health.item.43.moreMenu'),
        );
        expect(moreTrigger43, findsOneWidget);
        await tester.tap(moreTrigger43);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.health.dismiss.43')));
        await tester.pump();
        expect(find.byKey(const Key('shell.health.item.43')), findsNothing);
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);

        // Undo dismissal so item returns, then resize to 900px wide.
        await tester.tap(find.byKey(const Key('shell.actionToast.undo')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.health.item.43')), findsOneWidget);

        tester.view.physicalSize = const Size(900, 800);
        await tester.pumpAndSettle();
        expect(moreTrigger43, findsNothing);
        expect(find.byKey(const Key('shell.health.retry.43')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.health.dismiss.43')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('_BoardListView compact layout', () {
    testWidgets(
      'moves elapsed timer into subtitle metadata at 390px without overflow and keeps title legible',
      (tester) async {
        final storage = await _createStorage();
        final now = DateTime.now().millisecondsSinceEpoch;
        final fake = FakeTransport(
          initialTickets: [
            TicketSummary(
              id: 'T-201',
              shortName: 'very-long-compact-list-row-branch-slug-that-should-truncate-cleanly',
              title: '修复移动端工单列表横向溢出并保持标题清晰可读',
              phase: TicketPhase.idle,
              statusReason: 'backlog',
              role: 'coder',
              project: 'superagent-monorepo-workspace-with-an-unusually-long-scope-name',
              createdAt: now - 300000,
              updatedAt: now - 120000,
            ),
          ],
        );
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final board = TicketBoardCubit(connection: conn);
        final layout = ShellLayoutCubit();
        final gov = GovernanceBloc(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final plans = PlansBloc(connection: conn);
        final session = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await session.close();
          await plans.close();
          await detail.close();
          await gov.close();
          await layout.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        await board.stream.firstWhere((s) => s.tickets.isNotEmpty);
        layout.openWork(mode: 'list');

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: layout),
              BlocProvider.value(value: board),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: plans),
              BlocProvider.value(value: session),
            ],
            child: _wrapTestApp(
              BlocBuilder<TicketBoardCubit, TicketBoardState>(
                builder: (_, boardState) => BoardStage(
                  board: boardState,
                  gov: const GovernanceState(),
                  scrollController: scroll,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final rowFinder = find.byKey(const Key('shell.board.list.row.T-201'));
        expect(rowFinder, findsOneWidget);
        expect(
          find.byKey(const Key('shell.board.start.T-201')),
          findsOneWidget,
        );

        // Elapsed timer is rendered inside the subtitle metadata Wrap (below title).
        final titleRect = tester.getRect(find.text('修复移动端工单列表横向溢出并保持标题清晰可读'));
        final elapsedFinder = find.byKey(
          const Key('shell.board.list.elapsed.T-201'),
        );
        final elapsedRect = tester.getRect(elapsedFinder);
        expect(titleRect.width, greaterThanOrEqualTo(100));
        expect(elapsedRect.top, greaterThanOrEqualTo(titleRect.bottom));
        expect(
          find.ancestor(of: elapsedFinder, matching: find.byType(Wrap)),
          findsOneWidget,
        );

        // Wide (>= 520px): elapsed timer returns inline beside status (outside subtitle Wrap),
        // 立即开始 is inline, and long slug/scope still truncate without overflow.
        tester.view.physicalSize = const Size(900, 844);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final listMore = find.byKey(const Key('shell.board.list.more.T-201'));
        expect(listMore, findsNothing);
        expect(
          find.byKey(const Key('shell.board.start.T-201')),
          findsOneWidget,
        );
        final wideTitleRect = tester.getRect(
          find.text('修复移动端工单列表横向溢出并保持标题清晰可读'),
        );
        final wideElapsedRect = tester.getRect(elapsedFinder);
        expect(wideElapsedRect.left, greaterThan(wideTitleRect.right));
        expect(
          find.ancestor(of: elapsedFinder, matching: find.byType(Wrap)),
          findsNothing,
        );

        // Ultra-narrow (< 320px): backlog 立即开始 collapses into ellipsis popover and can be tapped.
        tester.view.physicalSize = const Size(290, 844);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(listMore, findsOneWidget);
        expect(find.byKey(const Key('shell.board.start.T-201')), findsNothing);

        fake.calls.clear();
        await tester.tap(listMore);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.start.T-201')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.board.start.T-201')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('tickets/start:T-201'));
      },
    );
  });

  group('PlanHooksPanel narrow drawer overflow menu', () {
    testWidgets(
      'collapses hook, target workspace, and run actions into ellipsis menus at 240px and 320px drawers, inline at 520px',
      (tester) async {
        final storage = await _createStorage();
        const plan = PlanDetailView(
          id: 21,
          slug: 'drawer-plan',
          title: 'Drawer Plan',
          status: PlanStatus.pendingAcceptance,
          initiator: 'alice',
          hooks: [
            ResolvedPlanHookView(
              id: 'custom-clean',
              name: 'cleanup-drawer-hook',
              sourceScope: 'plan',
              overridden: false,
              enabled: true,
              on: ['plan.completed'],
              command: './scripts/clean.sh',
            ),
          ],
          targets: [
            PlanTargetView(
              id: 1,
              planId: 21,
              key: 'ext-repo',
              path: '/tmp/workspace/ext-repo',
              kind: 'workspace',
            ),
          ],
          hookRuns: [
            HookRunView(
              id: 'hr_drawer_1',
              hookId: 'custom-clean',
              hookName: 'cleanup-drawer-hook',
              sourceScope: 'plan',
              event: 'plan.completed',
              entityId: '21',
              planId: 21,
              command: './scripts/clean.sh',
              cwd: '/tmp/workspace/ext-repo',
              status: 'failed',
              logPath: '/tmp/hr_drawer_1.log',
              durationMs: 800,
            ),
          ],
        );

        final fake = FakeTransport()..currentPlans = [plan];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final plansBloc = PlansBloc(connection: conn);
        addTearDown(() async {
          await plansBloc.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);

        Widget buildDrawer(double width) {
          return MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: plansBloc),
            ],
            child: _wrapTestApp(
              Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: width,
                  height: 800,
                  child: const PlanHooksPanel(plan: plan),
                ),
              ),
            ),
          );
        }

        // 240px narrow drawer: zero overflow, single ellipsis trigger per row.
        await tester.pumpWidget(buildDrawer(240));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final hookMore = find.byKey(
          const Key('plans.hooks.item.custom-clean.moreMenu'),
        );
        final targetMore = find.byKey(
          const Key('plans.targets.ext-repo.moreMenu'),
        );
        final runMore = find.byKey(
          const Key('plans.hooks.run.hr_drawer_1.moreMenu'),
        );
        expect(hookMore, findsOneWidget);
        expect(targetMore, findsOneWidget);
        expect(runMore, findsOneWidget);
        expect(find.text('禁用'), findsNothing);
        expect(find.text('删除'), findsNothing);
        expect(find.text('Diff'), findsNothing);
        expect(find.text('移除'), findsNothing);

        // Open hook ellipsis menu -> check destructive 删除, tap 禁用, then tap 删除.
        await tester.tap(hookMore);
        await tester.pumpAndSettle();
        final hookDeleteText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('plans.hooks.item.custom-clean.delete')),
            matching: find.text('删除'),
          ),
        );
        expect(
          hookDeleteText.style?.color,
          anyOf(SaTokens.dark.error, SaTokens.light.error),
        );
        fake.calls.clear();
        await tester.tap(
          find.byKey(const Key('plans.hooks.item.custom-clean.toggle')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('plans/hooks/save:21:custom-clean'));

        await tester.tap(hookMore);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('plans.hooks.item.custom-clean.delete')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // Open hook run ellipsis menu at 240px -> tap 日志 and 重试.
        await tester.tap(runMore);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('plans.hooks.run.hr_drawer_1.log')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('plans.hooks.run.hr_drawer_1.retry')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('plans.hooks.run.hr_drawer_1.log')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SaDialog), findsOneWidget);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();

        fake.calls.clear();
        await tester.tap(runMore);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('plans.hooks.run.hr_drawer_1.retry')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('hooks/retry:hr_drawer_1'));

        // Open target workspace ellipsis menu at 320px -> verify Diff + destructive 移除 and tap both.
        await tester.pumpWidget(buildDrawer(320));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(targetMore);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('plans.targets.ext-repo.openDiff')),
          findsOneWidget,
        );
        final targetRemoveText = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('plans.targets.ext-repo.remove')),
            matching: find.text('移除'),
          ),
        );
        expect(
          targetRemoveText.style?.color,
          anyOf(SaTokens.dark.error, SaTokens.light.error),
        );
        await tester.tap(
          find.byKey(const Key('plans.targets.ext-repo.openDiff')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(targetMore);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('plans.targets.ext-repo.remove')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // Wide 520px panel -> inline buttons visible, no ellipsis menus.
        await tester.pumpWidget(buildDrawer(520));
        await tester.pumpAndSettle();
        expect(hookMore, findsNothing);
        expect(targetMore, findsNothing);
        expect(runMore, findsNothing);
        expect(find.text('禁用'), findsOneWidget);
        expect(find.text('删除'), findsOneWidget);
        expect(find.text('Diff'), findsOneWidget);
        expect(find.text('移除'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
