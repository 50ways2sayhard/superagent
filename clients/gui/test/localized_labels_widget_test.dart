import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/ui_labels.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/cards/inline_question_card.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_bubble.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_minimap.dart';
import 'package:superagent_gui/features/git_diff/ui/git_pr_action_bar.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/executors/executor_card.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/watches_summary_card.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/decisions_stage.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/router_history_card.dart';
import 'package:superagent_gui/features/preview/ui/dev_servers_popover.dart';
import 'package:superagent_gui/features/shell/ui/center/composer_routing_bar.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';

import 'support/fake_transport.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: ThemeData(
      useMaterial3: true,
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(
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
          home: AppTheme(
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

  testWidgets(
    'ConversationMinimap renders Chinese turn counter beside error marker',
    (tester) async {
      await tester.pumpWidget(
        _wrap(
          Align(
            alignment: Alignment.centerRight,
            child: ConversationMinimap(
              turns: [
                MinimapTurn(
                  id: 'turn-1',
                  targetId: 'msg-1',
                  entryIndex: 0,
                  totalEntries: 3,
                  turnNumber: 1,
                  totalTurns: 3,
                  promptPreview: '检查部署流水线失败原因',
                  replyPreview: '已定位到构建脚本退出码异常。',
                  isError: true,
                  onTap: () {},
                ),
                MinimapTurn(
                  id: 'turn-2',
                  targetId: 'msg-2',
                  entryIndex: 1,
                  totalEntries: 3,
                  turnNumber: 2,
                  totalTurns: 3,
                  promptPreview: '尝试修复并重跑测试',
                  onTap: () {},
                ),
                MinimapTurn(
                  id: 'turn-3',
                  targetId: 'msg-3',
                  entryIndex: 2,
                  totalEntries: 3,
                  turnNumber: 3,
                  totalTurns: 3,
                  promptPreview: '确认最终结果',
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      );

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: Offset.zero);
      await tester.pump();
      await gesture.moveTo(
        tester.getCenter(
          find.byKey(const Key('shell.conversation.minimap.turn-1')),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('第 1 / 3 轮'), findsOneWidget);
      expect(find.text('· 异常'), findsOneWidget);
      expect(find.text('1 of 3'), findsNothing);
    },
  );

  testWidgets(
    'InlineQuestionCard falls back to mainSessionLabel without @router and uses Chinese preference hint',
    (tester) async {
      const card = QuestionCardMeta(
        questionId: 'Q-loc-1',
        callerKind: 'router',
        title: '确认发布策略',
        status: 'pending',
        questions: [
          QuestionItemMeta(
            id: 'q1',
            prompt: '是否开启自动验证？',
            options: [
              QuestionOptionMeta(key: 'yes', label: '开启'),
              QuestionOptionMeta(key: 'no', label: '暂不开启'),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        _wrap(SingleChildScrollView(child: InlineQuestionCard(card: card))),
      );
      await tester.pumpAndSettle();

      expect(find.text(mainSessionLabel), findsOneWidget);
      expect(find.text('@router'), findsNothing);

      // Expand the remember-preference section and inspect hint text.
      await tester.tap(
        find.byKey(const Key('shell.questionCard.rememberToggle.Q-loc-1')),
      );
      await tester.pumpAndSettle();

      final field = tester.widget<SaTextField>(
        find.byKey(const Key('shell.questionCard.rememberKey.Q-loc-1')),
      );
      expect(field.hint, questionPreferenceKeyHint);
      expect(field.hint, isNot(contains('git.push_policy')));
      expect(field.hint, isNot(contains('可选 key')));
    },
  );

  testWidgets(
    'DevServersPopover renders localized managed services, edit launch.json, and running count labels',
    (tester) async {
      await tester.pumpWidget(
        _wrap(
          Align(
            alignment: Alignment.topRight,
            child: DevServersPopover(
              servers: const [
                PreviewServerStateView(
                  name: 'web',
                  command: 'npm run dev',
                  cwd: '/repo/web',
                  port: 3000,
                  url: 'http://localhost:3000',
                  status: 'running',
                ),
              ],
              runningCount: 1,
              hasConfig: true,
              isAdmin: true,
              busyActions: const {},
              onSelectServer: (_) {},
              onStartServer: (_) {},
              onStopServer: (_) {},
              onRestartServer: (_) {},
              onDetectServers: () {},
              onEditLaunchJson: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('开发服务 (1)'), findsOneWidget);
      expect(find.textContaining('Dev Servers'), findsNothing);

      await tester.tap(find.byKey(const Key('preview.devServers.trigger')));
      await tester.pumpAndSettle();

      expect(find.text('托管服务'), findsOneWidget);
      expect(find.text('编辑 launch.json'), findsOneWidget);
      expect(find.text('MANAGED SERVICES'), findsNothing);
      expect(find.text('Edit launch.json'), findsNothing);
    },
  );

  testWidgets(
    'showMergePrConfirmDialog displays Chinese merge labels while preserving API method values',
    (tester) async {
      MergePrInput? result;
      const pr = PullRequestInfoView(
        number: 42,
        title: '统一界面中文文案',
        url: 'https://github.com/org/repo/pull/42',
        state: 'OPEN',
        isDraft: false,
        mergeable: 'MERGEABLE',
        checksTotal: 3,
        checksPassed: 3,
        checksFailed: 0,
        checksPending: 0,
      );

      await tester.pumpWidget(
        _wrap(
          Builder(
            builder: (ctx) => SaButton.custom(
              onPressed: () async {
                result = await showMergePrConfirmDialog(ctx, pr: pr);
              },
              child: const Text('打开合并弹窗'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开合并弹窗'));
      await tester.pumpAndSettle();

      expect(find.text('压缩合并'), findsOneWidget);
      expect(find.text('常规合并'), findsOneWidget);
      expect(find.text('变基合并'), findsOneWidget);
      expect(find.text('squash'), findsNothing);
      expect(find.text('merge'), findsNothing);
      expect(find.text('rebase'), findsNothing);

      // Select rebase via its Chinese label and confirm the API token stays 'rebase'.
      await tester.tap(find.text('变基合并'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.gitDiff.confirmMergePrButton')),
      );
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.method, 'rebase');
    },
  );

  test(
    'predictComposerResponder uses mainSessionLabel instead of legacy 总控',
    () {
      const roles = [
        RoleView(
          name: 'coder',
          prompt: 'Code',
          providerKind: 'approved_saas',
          providerName: 'anthropic',
          modelId: 'claude-sonnet-4-6',
          collaboration: 'solo',
        ),
      ];
      final withDefault = predictComposerResponder(
        isTicketMode: false,
        draftText: '排查问题',
        roles: roles,
        projects: const [],
        defaultRole: 'coder',
      );
      expect(withDefault.label, '默认由 coder 或主会话分派');
      expect(withDefault.label, isNot(contains('总控')));

      final auto = predictComposerResponder(
        isTicketMode: false,
        draftText: '排查问题',
        roles: roles,
        projects: const [],
      );
      expect(auto.label, '将由主会话自动分派');
      expect(auto.label, isNot(contains('总控')));
    },
  );
}
