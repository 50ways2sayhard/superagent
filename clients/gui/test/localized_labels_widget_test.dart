import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_bubble.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/executors/executor_card.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/watches_summary_card.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/decisions_stage.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/router_history_card.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';

import 'support/fake_transport.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    home: FTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(body: child),
    ),
  );
}

void main() {
  testWidgets(
    'ExecutorCard renders localized agent and provider safety labels',
    (tester) async {
      const profile = FleetProfileView(
        id: 'claude-main',
        agent: 'claude_code',
        providerName: 'anthropic',
        providerKind: 'approved_saas',
        model: 'claude-sonnet-4-6',
        satisfies: ['coder.high'],
        capabilities: ['tools:write'],
      );

      await tester.pumpWidget(
        _wrap(
          ExecutorCard(
            profile: profile,
            isAdmin: true,
            onEdit: () {},
            onDelete: () {},
          ),
        ),
      );

      expect(find.text('Claude Code'), findsOneWidget);
      expect(find.text('claude_code'), findsNothing);
      expect(find.textContaining('受信任云端 SaaS'), findsOneWidget);
      expect(find.textContaining('approved_saas'), findsNothing);
    },
  );

  testWidgets('ConversationBubble localizes review verdict badges', (
    tester,
  ) async {
    const approvedItem = ConversationItemView(
      id: 1,
      speaker: 'role',
      author: 'Reviewer',
      text: '代码逻辑清晰，可以通过。',
      verdict: 'approve',
      status: 'ready',
      at: 1700000000000,
    );
    const changesItem = ConversationItemView(
      id: 2,
      speaker: 'role',
      author: 'Reviewer',
      text: '请补充边界测试。',
      verdict: 'changes',
      status: 'waiting',
      at: 1700000001000,
    );

    await tester.pumpWidget(
      _wrap(
        const Column(
          children: [
            ConversationBubble(item: approvedItem),
            ConversationBubble(item: changesItem),
          ],
        ),
      ),
    );

    expect(find.text('审核通过'), findsOneWidget);
    expect(find.text('需修改'), findsOneWidget);
    expect(find.text('approve'), findsNothing);
    expect(find.text('changes'), findsNothing);
  });

  testWidgets('RouterHistoryCard localizes secondary review verdicts', (
    tester,
  ) async {
    const entry = RouterChatEntry(
      requestId: 'req-1',
      text: '帮我修复登录问题',
      disposition: 'accepted',
      ticketId: 'T-1',
      replyPreview: '已完成修复并通过交叉审核。',
      at: 1700000000000,
    );

    await tester.pumpWidget(
      _wrap(
        const RouterHistoryCard(
          item: entry,
          conn: HubConnectionState(),
          gov: GovernanceState(),
          board: TicketBoardState(
            tickets: [
              TicketSummary(
                id: 'T-1',
                shortName: 't-1',
                title: '帮我修复登录问题',
                phase: TicketPhase.ended,
                role: 'DevRole',
              ),
            ],
          ),
          session: MainSessionState(),
          turnRoleItems: [
            ConversationItemView(
              id: 10,
              speaker: 'role',
              author: 'SecurityReviewer',
              role: 'SecurityReviewer',
              verdict: 'approve',
              text: '安全检查通过',
              at: 1700000002000,
            ),
            ConversationItemView(
              id: 11,
              speaker: 'role',
              author: 'QaReviewer',
              role: 'QaReviewer',
              verdict: 'changes',
              text: '请补充回归测试',
              at: 1700000003000,
            ),
          ],
          userAuthor: 'alice',
        ),
      ),
    );

    expect(find.text('SecurityReviewer：审核通过'), findsOneWidget);
    expect(find.text('QaReviewer：需修改'), findsOneWidget);
    expect(find.textContaining('approve'), findsNothing);
    expect(find.textContaining('changes'), findsNothing);
  });

  testWidgets('WatchesSummaryCard renders localized watch modes and owners', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrap(
        const WatchesSummaryCard(
          isAdmin: false,
          watches: [
            ExternalWatchView(
              id: 'w-1',
              ownerKind: 'plan',
              ownerId: '42',
              integrationId: 'gitlab-main',
              mode: 'mcp_poll',
              label: 'MR #101',
              status: 'active',
            ),
          ],
          wakeups: [
            ScheduledWakeupView(
              id: 'wu-1',
              ownerKind: 'ticket',
              ownerId: 'T-12345678',
              wakeKey: 'ci-check',
              about: '确认流水线结果',
              wakeAt: 1700000060000,
              status: 'pending',
            ),
          ],
        ),
      ),
    );

    expect(find.textContaining('[定时轮询]'), findsOneWidget);
    expect(find.textContaining('计划 42'), findsOneWidget);
    expect(find.textContaining('工单 T-12345678'), findsOneWidget);
    expect(find.textContaining('mcp_poll'), findsNothing);
    expect(find.textContaining('plan:42'), findsNothing);
    expect(find.textContaining('ticket:T-12345678'), findsNothing);
  });

  testWidgets(
    'HooksStage and DecisionsStage render localized hook events and memory sourceKind',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport()
        ..currentHooks = [
          const HookConfigView(
            id: 'clean-up',
            name: '验收清理',
            enabled: true,
            scope: 'global',
            on: ['plan.completed', 'plan.cancelled'],
            action: HookCommandActionView(command: './clean.sh'),
          ),
        ]
        ..currentHookRuns = [
          const HookRunView(
            id: 'hr-1',
            hookId: 'clean-up',
            hookName: '验收清理',
            sourceScope: 'global',
            event: 'plan.completed',
            entityId: '1',
            planId: 1,
            planSlug: 'demo',
            command: './clean.sh',
            cwd: '/tmp',
            status: 'succeeded',
            durationMs: 250,
          ),
        ]
        ..currentMemories = [
          const MemoryEntryView(
            id: 1,
            horizon: 'long',
            scopeKind: 'global',
            scopeId: '',
            trust: 'confirmed',
            key: 'release-rule',
            abstractText: '发布前必须通过全量单测',
            status: 'active',
            sourceKind: 'decision_log',
            createdBy: 'alice',
            createdAt: 1700000000000,
            updatedAt: 1700000000000,
          ),
        ];

      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final govBloc = GovernanceBloc(connection: connBloc);
      final insightsBloc = InsightsBloc(connection: connBloc);
      final hooksScroll = ScrollController();
      final decisionsScroll = ScrollController();

      tester.view.physicalSize = const Size(1280, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() async {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        hooksScroll.dispose();
        decisionsScroll.dispose();
        await insightsBloc.close();
        await govBloc.close();
        await connBloc.close();
      });

      await tester.pumpWidget(
        MaterialApp(
          home: FTheme(
            data: systemCjkLightDesktopTheme,
            child: MultiBlocProvider(
              providers: [
                BlocProvider.value(value: connBloc),
                BlocProvider.value(value: govBloc),
                BlocProvider.value(value: insightsBloc),
              ],
              child: Scaffold(
                body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                  builder: (_, conn) =>
                      BlocBuilder<GovernanceBloc, GovernanceState>(
                        builder: (_, gov) =>
                            BlocBuilder<InsightsBloc, InsightsState>(
                              builder: (_, insights) => Row(
                                children: [
                                  Expanded(
                                    child: HooksStage(
                                      conn: conn,
                                      gov: gov,
                                      scrollController: hooksScroll,
                                    ),
                                  ),
                                  Expanded(
                                    child: DecisionsStage(
                                      conn: conn,
                                      gov: gov,
                                      insights: insights,
                                      scrollController: decisionsScroll,
                                    ),
                                  ),
                                ],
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

      // HooksStage checks
      expect(find.text('计划验收通过'), findsOneWidget);
      expect(find.text('计划取消'), findsOneWidget);
      expect(find.text('新建钩子'), findsOneWidget);
      expect(find.textContaining('验收清理 · 计划验收通过'), findsOneWidget);
      expect(find.textContaining('plan.completed'), findsNothing);
      expect(find.textContaining('plan.cancelled'), findsNothing);
      expect(find.textContaining('hooks.yaml'), findsNothing);
      expect(find.textContaining('Hook'), findsNothing);

      // DecisionsStage checks
      expect(find.textContaining('来源 历史定论'), findsOneWidget);
      expect(find.textContaining('decision_log'), findsNothing);
    },
  );
}
