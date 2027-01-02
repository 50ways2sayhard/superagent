import 'dart:async';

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
import 'package:superagent_gui/core/widgets/stage_scaffold.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/executors/executors_section.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/governance/ui/roles/roles_section.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/decisions_stage.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

class _DecisionUpdateTransport extends FakeTransport {
  bool failNextDecisionUpdate = false;
  final Map<int, Completer<void>> pendingDecisionUpdates = {};
  final Set<int> failNextUpdateForIds = {};

  @override
  Future<DecisionLogEntryView> updateDecisionLog({
    required int id,
    String? kind,
    String? topic,
    String? quote,
    String? scope,
  }) async {
    final pending = pendingDecisionUpdates.remove(id);
    if (pending != null) {
      await pending.future;
    }
    if (failNextUpdateForIds.remove(id)) {
      throw SuperAgentApiException(500, 'decision update failed for #$id');
    }
    if (failNextDecisionUpdate) {
      failNextDecisionUpdate = false;
      throw const SuperAgentApiException(500, 'legacy decision update failed');
    }
    return super.updateDecisionLog(
      id: id,
      kind: kind,
      topic: topic,
      quote: quote,
      scope: scope,
    );
  }
}

Widget _wrapForui(Widget child) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: ActionToastHost(child: Scaffold(body: child)),
    ),
  );
}

HubConnectionState _connState({required bool isAdmin}) {
  return HubConnectionState(
    user: HubUser(login: isAdmin ? 'admin' : 'viewer', admin: isAdmin),
  );
}

Future<ConnectionStorage> _createStorage() async {
  SharedPreferences.setMockInitialValues({});
  return ConnectionStorage(await SharedPreferences.getInstance());
}

Future<
  ({
    ConnectionBloc conn,
    GovernanceBloc gov,
    InsightsBloc insights,
    _DecisionUpdateTransport transport,
  })
>
_createConnectedBlocs({required bool isAdmin}) async {
  final storage = await _createStorage();
  final transport = _DecisionUpdateTransport();
  transport.user = HubUser(login: isAdmin ? 'admin' : 'viewer', admin: isAdmin);
  transport.currentDecisions = const [
    DecisionLogEntryView(
      id: 1,
      kind: 'decided',
      topic: '客户端技术栈',
      quote: '初期使用 Web 方案',
      by: 'alice',
      at: 1730000000000,
    ),
  ];
  transport.currentMemories = const [];
  transport.currentProjects = const [
    ProjectView(name: 'alpha', kind: 'local', path: '/tmp/alpha'),
  ];

  final conn = ConnectionBloc(
    storage: storage,
    clientFactory: ({required baseUrl, required token}) => transport,
  );
  final gov = GovernanceBloc(connection: conn);
  final insights = InsightsBloc(connection: conn);

  conn.add(
    const ConnectionRequested(
      hubUrl: 'http://127.0.0.1:7788',
      token: 'test-token',
    ),
  );
  return (conn: conn, gov: gov, insights: insights, transport: transport);
}

void main() {
  group('Permission-aware stage primitives (non-admin vs admin)', () {
    testWidgets(
      'McpStage shows read-only banner and neutral empty copy for non-admin, admin copy for admin',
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
              McpStage(
                conn: _connState(isAdmin: false),
                gov: const GovernanceState(),
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);
        expect(find.byType(StageReadOnlyBanner), findsOneWidget);
        expect(find.byType(StageEmptyCard), findsOneWidget);
        expect(find.byKey(const Key('shell.mcps.moreMenu')), findsNothing);
        expect(find.byKey(const Key('shell.mcps.addButton')), findsNothing);
        expect(
          find.byKey(const Key('shell.mcps.importJsonButton')),
          findsNothing,
        );
        expect(find.textContaining('添加服务'), findsNothing);
        expect(find.text('暂未配置 MCP 服务，请联系管理员添加。'), findsOneWidget);

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              McpStage(
                conn: _connState(isAdmin: true),
                gov: const GovernanceState(),
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsNothing);
        expect(find.byKey(const Key('shell.mcps.addButton')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.mcps.importJsonButton')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.mcps.moreMenu')), findsOneWidget);
        expect(
          find.text(
            '点击右上角「添加服务」手动配置，或点击「导入 JSON」批量导入来自 Claude Code / Cursor 的配置。',
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'PluginsStage shows read-only banner and neutral empty copy for non-admin, admin copy for admin',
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
                conn: _connState(isAdmin: false),
                gov: const GovernanceState(),
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);
        expect(find.byType(StageReadOnlyBanner), findsOneWidget);
        expect(find.byType(StageEmptyCard), findsOneWidget);
        expect(find.byKey(const Key('shell.plugins.moreMenu')), findsNothing);
        expect(
          find.byKey(const Key('shell.plugins.installButton')),
          findsNothing,
        );
        expect(find.textContaining('点击右上角「从来源安装」'), findsNothing);
        expect(find.text('暂未安装插件，请联系管理员从来源安装。'), findsOneWidget);

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              PluginsStage(
                conn: _connState(isAdmin: true),
                gov: const GovernanceState(),
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsNothing);
        expect(
          find.byKey(const Key('shell.plugins.installButton')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.plugins.moreMenu')), findsOneWidget);
        expect(find.text('点击右上角「从来源安装」安装插件。'), findsOneWidget);
      },
    );

    testWidgets(
      'CronStage shows read-only banner, segmented tabs, and splits empty copy by role',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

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
              CronStage(
                conn: _connState(isAdmin: false),
                gov: const GovernanceState(),
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);
        expect(find.byType(StageReadOnlyBanner), findsOneWidget);
        expect(find.byKey(const Key('shell.cron.subTabs')), findsOneWidget);
        expect(find.byKey(const Key('shell.cron.tab.jobs')), findsOneWidget);
        expect(find.byKey(const Key('shell.cron.tab.watches')), findsOneWidget);
        expect(find.byKey(const Key('shell.cron.newButton')), findsNothing);
        expect(find.textContaining('点击右上角「新建任务」'), findsNothing);
        expect(find.text('暂未配置周期调度，请联系管理员新建。'), findsOneWidget);

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              CronStage(
                conn: _connState(isAdmin: true),
                gov: const GovernanceState(),
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsNothing);
        expect(find.byKey(const Key('shell.cron.newButton')), findsOneWidget);
        expect(find.text('点击右上角「新建任务」配置周期调度。'), findsOneWidget);
      },
    );

    testWidgets(
      'HooksStage uses StageScrollBody, StageReadOnlyBanner, and role-aware StageEmptyCard',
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
              HooksStage(
                conn: _connState(isAdmin: false),
                gov: const GovernanceState(),
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(StageScrollBody), findsOneWidget);
        expect(find.byKey(const Key('shell.hooksStage')), findsOneWidget);
        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);
        expect(find.byType(StageReadOnlyBanner), findsOneWidget);
        expect(find.byType(StageEmptyCard), findsOneWidget);
        expect(find.byKey(const Key('shell.hooks.empty')), findsOneWidget);
        expect(find.byKey(const Key('shell.hooks.createButton')), findsNothing);
        expect(find.textContaining('点击右上角「新建钩子」'), findsNothing);
        expect(find.text('暂未配置生命周期钩子，请联系管理员添加。'), findsOneWidget);

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              HooksStage(
                conn: _connState(isAdmin: true),
                gov: const GovernanceState(),
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsNothing);
        expect(
          find.byKey(const Key('shell.hooks.createButton')),
          findsOneWidget,
        );
        expect(find.textContaining('点击右上角「新建钩子」'), findsOneWidget);
      },
    );

    testWidgets(
      'ExecutorsSection hides admin-only empty copy for non-admin and shows it for admin',
      (tester) async {
        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() {
          gov.close();
          conn.close();
        });

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              SingleChildScrollView(
                child: ExecutorsSection(
                  conn: _connState(isAdmin: false),
                  gov: const GovernanceState(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);
        expect(find.byType(StageReadOnlyBanner), findsOneWidget);
        expect(find.byType(StageEmptyCard), findsOneWidget);
        expect(
          find.byKey(const Key('shell.executors.emptyProfiles')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.executors.openEditorButton')),
          findsNothing,
        );
        expect(find.textContaining('新建执行器'), findsNothing);
        expect(find.text('暂未配置本机执行器，请联系管理员添加。'), findsOneWidget);

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              SingleChildScrollView(
                child: ExecutorsSection(
                  conn: _connState(isAdmin: true),
                  gov: const GovernanceState(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsNothing);
        expect(
          find.byKey(const Key('shell.executors.openEditorButton')),
          findsOneWidget,
        );
        expect(find.textContaining('点击右上角「新建执行器」'), findsOneWidget);
      },
    );

    testWidgets(
      'RolesSection uses StageReadOnlyBanner and role-aware StageEmptyCard',
      (tester) async {
        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() {
          gov.close();
          conn.close();
        });

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              SingleChildScrollView(
                child: RolesSection(
                  conn: _connState(isAdmin: false),
                  gov: const GovernanceState(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);
        expect(find.byType(StageReadOnlyBanner), findsOneWidget);
        expect(find.byType(StageEmptyCard), findsOneWidget);
        expect(find.byKey(const Key('shell.roles.empty')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.roles.openEditorButton')),
          findsNothing,
        );
        expect(find.textContaining('新建角色'), findsNothing);
        expect(find.text('暂未配置团队角色，请联系管理员添加。'), findsOneWidget);

        await tester.pumpWidget(
          BlocProvider.value(
            value: gov,
            child: _wrapForui(
              SingleChildScrollView(
                child: RolesSection(
                  conn: _connState(isAdmin: true),
                  gov: const GovernanceState(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsNothing);
        expect(
          find.byKey(const Key('shell.roles.openEditorButton')),
          findsOneWidget,
        );
        expect(find.textContaining('点击右上角「新建角色」'), findsOneWidget);
      },
    );

    testWidgets(
      'DecisionsStage shows StageReadOnlyBanner and role-aware empty card for non-admin vs admin',
      (tester) async {
        final storage = await _createStorage();
        final conn = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) =>
              FakeTransport(),
        );
        final insights = InsightsBloc(connection: conn);
        final scroll = ScrollController();
        addTearDown(() {
          scroll.dispose();
          insights.close();
          conn.close();
        });

        await tester.pumpWidget(
          BlocProvider.value(
            value: insights,
            child: _wrapForui(
              DecisionsStage(
                conn: _connState(isAdmin: false),
                gov: const GovernanceState(),
                insights: const InsightsState(),
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);
        expect(find.byType(StageReadOnlyBanner), findsOneWidget);
        expect(find.byType(StageEmptyCard), findsOneWidget);
        expect(
          find.byKey(const Key('shell.memories.openEditorButton')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.memories.emptyCreateButton')),
          findsNothing,
        );
        expect(find.text('暂未记录记忆或定论；请联系管理员添加跨任务规范或提炼阶段性共识。'), findsOneWidget);

        await tester.pumpWidget(
          BlocProvider.value(
            value: insights,
            child: _wrapForui(
              DecisionsStage(
                conn: _connState(isAdmin: true),
                gov: const GovernanceState(),
                insights: const InsightsState(),
                scrollController: scroll,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.readOnlyHint')), findsNothing);
        expect(
          find.byKey(const Key('shell.memories.openEditorButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.memories.emptyCreateButton')),
          findsOneWidget,
        );
      },
    );
  });

  group('DecisionsStage modal legacy decision editor', () {
    testWidgets(
      'opens in FDialog, validates required fields, shows save error, saves and closes, and supports cancel',
      (tester) async {
        final env = await _createConnectedBlocs(isAdmin: true);
        final scroll = ScrollController();
        addTearDown(() {
          scroll.dispose();
          env.insights.close();
          env.gov.close();
          env.conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: env.conn),
              BlocProvider.value(value: env.gov),
              BlocProvider.value(value: env.insights),
            ],
            child: _wrapForui(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (context, connState) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (context, govState) =>
                          BlocBuilder<InsightsBloc, InsightsState>(
                            builder: (context, insightsState) => DecisionsStage(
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
        );
        await tester.pumpAndSettle();

        // Modal is closed initially.
        expect(
          find.byKey(const Key('shell.decisions.legacyEditorDialog')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.decisions.topicField')),
          findsNothing,
        );

        // Tap edit -> opens inside an FDialog modal.
        await tester.tap(find.byKey(const Key('shell.decisions.edit.1')));
        await tester.pumpAndSettle();

        expect(find.byType(SaDialog), findsOneWidget);
        expect(
          find.byKey(const Key('shell.decisions.legacyEditorDialog')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.decisions.topicField')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.decisions.quoteField')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.decisions.scopeSelect')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.decisions.addDecidedButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.decisions.addWontDoButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.decisions.cancelEditButton')),
          findsOneWidget,
        );

        // Cancel closes without saving.
        await tester.tap(
          find.byKey(const Key('shell.decisions.cancelEditButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.decisions.legacyEditorDialog')),
          findsNothing,
        );
        expect(env.transport.calls, isNot(contains('decision-log/update:1')));

        // Re-open and test validation error for empty topic.
        await tester.tap(find.byKey(const Key('shell.decisions.edit.1')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.decisions.topicField')),
          '   ',
        );
        await tester.tap(
          find.byKey(const Key('shell.decisions.addDecidedButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.decisions.formError')),
          findsOneWidget,
        );
        expect(find.text('请填写定论主题'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.decisions.legacyEditorDialog')),
          findsOneWidget,
        );

        // Restore topic, clear quote -> validation error for empty quote.
        await tester.enterText(
          find.byKey(const Key('shell.decisions.topicField')),
          '客户端技术栈',
        );
        await tester.enterText(
          find.byKey(const Key('shell.decisions.quoteField')),
          '',
        );
        await tester.tap(
          find.byKey(const Key('shell.decisions.addDecidedButton')),
        );
        await tester.pumpAndSettle();
        expect(find.text('请填写定论内容'), findsOneWidget);

        // Server error keeps modal open and surfaces error feedback.
        env.transport.failNextDecisionUpdate = true;
        await tester.enterText(
          find.byKey(const Key('shell.decisions.quoteField')),
          '统一使用 Flutter GUI',
        );
        await tester.tap(
          find.byKey(const Key('shell.decisions.addDecidedButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.decisions.legacyEditorDialog')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.decisions.formError')),
          findsOneWidget,
        );
        expect(
          find.textContaining('legacy decision update failed'),
          findsOneWidget,
        );

        // Retry save succeeds -> modal closes and list updates.
        await tester.tap(
          find.byKey(const Key('shell.decisions.addDecidedButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.decisions.legacyEditorDialog')),
          findsNothing,
        );
        expect(env.transport.calls, contains('decision-log/update:1'));
        expect(find.text('统一使用 Flutter GUI'), findsOneWidget);
      },
    );

    testWidgets(
      'isolates save results by action/targetId/nonce, blocks pop while busy, clears saveError on dismiss, and uses AppVisualTokens for errors',
      (tester) async {
        final env = await _createConnectedBlocs(isAdmin: true);
        final scroll = ScrollController();
        addTearDown(() {
          scroll.dispose();
          env.insights.close();
          env.gov.close();
          env.conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: env.conn),
              BlocProvider.value(value: env.gov),
              BlocProvider.value(value: env.insights),
            ],
            child: _wrapForui(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (context, connState) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (context, govState) =>
                          BlocBuilder<InsightsBloc, InsightsState>(
                            builder: (context, insightsState) => DecisionsStage(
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
        );
        await tester.pumpAndSettle();

        // Open legacy decision editor for #1.
        await tester.tap(find.byKey(const Key('shell.decisions.edit.1')));
        await tester.pumpAndSettle();

        final dialogFinder = find.byKey(
          const Key('shell.decisions.legacyEditorDialog'),
        );
        expect(dialogFinder, findsOneWidget);

        // Hold decision.update for #1 in flight.
        final pendingUpdate = Completer<void>();
        env.transport.pendingDecisionUpdates[1] = pendingUpdate;
        await tester.tap(
          find.byKey(const Key('shell.decisions.addDecidedButton')),
        );
        await tester.pump();

        // PopScope blocks route pop while saving.
        final popScope = tester.widget<PopScope<Object?>>(
          find.ancestor(
            of: dialogFinder,
            matching: find.byWidgetPredicate((w) => w is PopScope),
          ),
        );
        expect(popScope.canPop, isFalse);
        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(dialogFinder, findsOneWidget);

        // 1) Unrelated memory.save succeeds -> dialog stays open.
        env.insights.add(
          const InsightsMemorySaved(
            horizon: 'long_term',
            scopeKind: 'global',
            key: 'ci.rule',
            abstractText: 'Always run tests',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(dialogFinder, findsOneWidget);

        // 2) Unrelated decision.update for #2 fails -> dialog stays open and does NOT leak error.
        env.transport.failNextUpdateForIds.add(2);
        env.insights.add(
          const InsightsDecisionUpdated(
            id: 2,
            kind: 'decided',
            topic: 'Other',
            quote: 'Other quote',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(dialogFinder, findsOneWidget);
        expect(
          find.byKey(const Key('shell.decisions.formError')),
          findsNothing,
        );

        // 3) Matching decision.update for #1 fails -> stays open and surfaces AppVisualTokens error callout.
        env.transport.failNextUpdateForIds.add(1);
        pendingUpdate.complete();
        await tester.pumpAndSettle();

        expect(dialogFinder, findsOneWidget);
        final errorTextFinder = find.byKey(
          const Key('shell.decisions.formError'),
        );
        expect(errorTextFinder, findsOneWidget);
        final errorText = tester.widget<Text>(errorTextFinder);
        expect(errorText.style?.color, AppVisualTokens.light.dangerText);
        final errorContainer = tester.widget<Container>(
          find
              .ancestor(of: errorTextFinder, matching: find.byType(Container))
              .first,
        );
        final decoration = errorContainer.decoration! as BoxDecoration;
        expect(decoration.color, AppVisualTokens.light.dangerSurface);
        expect(
          decoration.border,
          Border.all(color: AppVisualTokens.light.alertBorder),
        );
        expect(env.insights.state.saveError, isNotNull);

        // 4) Cancelling after error closes dialog and dispatches InsightsSaveErrorCleared.
        await tester.tap(
          find.byKey(const Key('shell.decisions.cancelEditButton')),
        );
        await tester.pumpAndSettle();
        expect(dialogFinder, findsNothing);
        expect(env.insights.state.saveError, isNull);
      },
    );
  });
}
