import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_header_actions.dart';

import 'support/fake_transport.dart';

class _ControlledTransport extends FakeTransport {
  Future<List<HookConfigView>> Function(
    HookConfigView hook, {
    String? renameFrom,
  })?
  onSaveHook;
  Future<List<HookConfigView>> Function(String id)? onDeleteHook;
  Future<HookRunLogView> Function(String runId, {int? tailBytes})? onHookRunLog;
  Future<({IntegrationView integration, List<IntegrationView> integrations})>
  Function(
    IntegrationView integration, {
    String? renameFrom,
    List<String>? clearSecrets,
  })?
  onSaveIntegration;
  Future<List<IntegrationView>> Function(String id, {bool force})?
  onDeleteIntegration;
  Future<Map<String, dynamic>> Function({String? id})? onSyncIntegrations;
  Future<({List<RoleView> roles, List<FleetProfileView> profiles})> Function(
    RoleView role, {
    String? renameFrom,
  })?
  onSaveRole;
  Future<({String triggerId, String job})> Function(String job)?
  onRunCronJobNow;
  Future<PlanExportResult> Function(Object planRef, {bool writeToProject})?
  onExportPlan;

  @override
  Future<List<HookConfigView>> saveHook(
    HookConfigView hook, {
    String? renameFrom,
  }) {
    final handler = onSaveHook;
    if (handler != null) {
      calls.add('hooks/save:${hook.id}');
      return handler(hook, renameFrom: renameFrom);
    }
    return super.saveHook(hook, renameFrom: renameFrom);
  }

  @override
  Future<List<HookConfigView>> deleteHook(String id) {
    final handler = onDeleteHook;
    if (handler != null) {
      calls.add('hooks/delete:$id');
      return handler(id);
    }
    return super.deleteHook(id);
  }

  @override
  Future<HookRunLogView> hookRunLog(String runId, {int? tailBytes}) {
    final handler = onHookRunLog;
    if (handler != null) {
      calls.add('hooks/run-log:$runId');
      return handler(runId, tailBytes: tailBytes);
    }
    return super.hookRunLog(runId, tailBytes: tailBytes);
  }

  @override
  Future<({IntegrationView integration, List<IntegrationView> integrations})>
  saveIntegration(
    IntegrationView integration, {
    String? renameFrom,
    List<String>? clearSecrets,
  }) {
    final handler = onSaveIntegration;
    if (handler != null) {
      calls.add('integrations/save:${integration.id}');
      return handler(
        integration,
        renameFrom: renameFrom,
        clearSecrets: clearSecrets,
      );
    }
    return super.saveIntegration(
      integration,
      renameFrom: renameFrom,
      clearSecrets: clearSecrets,
    );
  }

  @override
  Future<List<IntegrationView>> deleteIntegration(
    String id, {
    bool force = false,
  }) {
    final handler = onDeleteIntegration;
    if (handler != null) {
      calls.add('integrations/delete:$id');
      return handler(id, force: force);
    }
    return super.deleteIntegration(id, force: force);
  }

  @override
  Future<Map<String, dynamic>> syncIntegrations({String? id}) {
    final handler = onSyncIntegrations;
    if (handler != null) {
      calls.add('integrations/sync:${id ?? 'all'}');
      return handler(id: id);
    }
    return super.syncIntegrations(id: id);
  }

  @override
  Future<({List<RoleView> roles, List<FleetProfileView> profiles})> saveRole(
    RoleView role, {
    String? renameFrom,
  }) {
    final handler = onSaveRole;
    if (handler != null) {
      calls.add('roles/save:${role.name}');
      return handler(role, renameFrom: renameFrom);
    }
    return super.saveRole(role, renameFrom: renameFrom);
  }

  @override
  Future<({String triggerId, String job})> runCronJobNow(String job) {
    final handler = onRunCronJobNow;
    if (handler != null) {
      calls.add('cron/run:$job');
      return handler(job);
    }
    return super.runCronJobNow(job);
  }

  @override
  Future<PlanExportResult> exportPlan(
    Object planRef, {
    bool writeToProject = false,
  }) {
    final handler = onExportPlan;
    if (handler != null) {
      calls.add('plans/export:$planRef:$writeToProject');
      return handler(planRef, writeToProject: writeToProject);
    }
    return super.exportPlan(planRef, writeToProject: writeToProject);
  }
}

void main() {
  group('ActionToastController typed error toasts', () {
    testWidgets(
      'showError renders triangleAlert in destructive tokens, uses LiveStatusKind.alert without button chrome, and invokes optional retry',
      (tester) async {
        late ActionToastController toastCtrl;
        var retried = false;

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: Builder(
                  builder: (context) {
                    toastCtrl = ActionToastScope.of(context);
                    return const Scaffold(body: SizedBox.expand());
                  },
                ),
              ),
            ),
          ),
        );

        toastCtrl.showError(
          '保存外部接入失败：服务地址未通过校验',
          onRetry: () => retried = true,
        );
        await tester.pump();

        final toastFinder = find.byKey(const Key('shell.actionToast'));
        expect(toastFinder, findsOneWidget);

        // Destructive alert icon instead of primary checkmark.
        expect(
          find.descendant(
            of: toastFinder,
            matching: find.byIcon(LucideIcons.triangleAlert),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: toastFinder,
            matching: find.byIcon(LucideIcons.circleCheck),
          ),
          findsNothing,
        );

        // Container uses dangerSurface and alertBorder tokens.
        final container = tester.widget<Container>(toastFinder);
        final decoration = container.decoration! as BoxDecoration;
        expect(decoration.color, AppVisualTokens.light.dangerSurface);
        final border =
            decoration.border ??
            (container.foregroundDecoration as BoxDecoration?)?.border;
        expect(border, Border.all(color: AppVisualTokens.light.alertBorder));

        // LiveStatusRegion uses LiveStatusKind.alert and excludes buttons.
        final liveFinder = find.descendant(
          of: toastFinder,
          matching: find.byType(LiveStatusRegion),
        );
        expect(liveFinder, findsOneWidget);
        final liveWidget = tester.widget<LiveStatusRegion>(liveFinder);
        expect(liveWidget.kind, LiveStatusKind.alert);
        expect(liveWidget.label, '保存外部接入失败：服务地址未通过校验');
        expect(
          find.descendant(
            of: liveFinder,
            matching: find.byKey(const Key('shell.actionToast.retry')),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: liveFinder,
            matching: find.byKey(const Key('shell.actionToast.dismiss')),
          ),
          findsNothing,
        );

        // Retry button invokes callback and dismisses toast.
        await tester.tap(find.byKey(const Key('shell.actionToast.retry')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(retried, isTrue);
        expect(toastFinder, findsNothing);

        // showInfo remains backward compatible with circleCheck and LiveStatusKind.status.
        toastCtrl.showInfo('已保存设置');
        await tester.pump();
        expect(
          find.descendant(
            of: toastFinder,
            matching: find.byIcon(LucideIcons.circleCheck),
          ),
          findsOneWidget,
        );
        final infoLive = tester.widget<LiveStatusRegion>(
          find.descendant(
            of: toastFinder,
            matching: find.byType(LiveStatusRegion),
          ),
        );
        expect(infoLive.kind, LiveStatusKind.status);
      },
    );
  });

  group('HooksStage mutation error banner and toasts', () {
    testWidgets(
      'surfaces inline danger banner with dismiss and destructive error toast on hook save, delete, and log failures',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledTransport();
        fake.currentHooks = [
          const HookConfigView(
            id: 'clean-ws',
            name: '清理工作区',
            enabled: true,
            scope: 'global',
            on: ['plan.completed'],
            action: HookCommandActionView(command: './clean.sh'),
          ),
        ];
        fake.currentHookRuns = [
          const HookRunView(
            id: 'hr_1',
            hookId: 'clean-ws',
            hookName: '清理工作区',
            sourceScope: 'global',
            event: 'plan.completed',
            entityId: '1',
            command: './clean.sh',
            cwd: '/tmp',
            status: 'failed',
            logPath: '/tmp/hr_1.log',
          ),
        ];
        fake.onSaveHook = (_, {renameFrom}) async {
          throw const SuperAgentApiException(500, 'hooks.yaml 写入失败');
        };
        fake.onDeleteHook = (_) async {
          throw const SuperAgentApiException(500, 'Hub 暂不可用');
        };
        fake.onHookRunLog = (_, {tailBytes}) async {
          throw const SuperAgentApiException(500, '日志文件不可读');
        };

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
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

        // 1) Toggle hook -> saveHook fails -> inline banner + destructive error toast.
        await tester.tap(find.text('停用'));
        await tester.pumpAndSettle();

        final banner = find.byKey(const Key('shell.hooks.saveErrorBanner'));
        expect(banner, findsOneWidget);
        expect(
          find.descendant(
            of: banner,
            matching: find.textContaining('hooks.yaml 写入失败'),
          ),
          findsOneWidget,
        );
        final toast = find.byKey(const Key('shell.actionToast'));
        expect(toast, findsOneWidget);
        expect(
          find.descendant(
            of: toast,
            matching: find.byIcon(LucideIcons.triangleAlert),
          ),
          findsOneWidget,
        );

        // Dismiss inline banner clears saveError.
        await tester.tap(
          find.byKey(const Key('shell.hooks.saveErrorBanner.dismiss')),
        );
        await tester.pumpAndSettle();
        expect(banner, findsNothing);

        // 2) Delete hook -> deleteHook fails -> inline banner + destructive error toast.
        await tester.tap(find.text('删除'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认删除'));
        await tester.pumpAndSettle();

        expect(banner, findsOneWidget);
        expect(
          find.descendant(
            of: banner,
            matching: find.textContaining('Hub 暂不可用'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: toast,
            matching: find.byIcon(LucideIcons.triangleAlert),
          ),
          findsOneWidget,
        );

        // 3) Log read failure -> showError toast with triangleAlert.
        await tester.tap(find.text('日志'));
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: toast, matching: find.textContaining('日志文件不可读')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: toast,
            matching: find.byIcon(LucideIcons.triangleAlert),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('McpStage and McpDetailView post-RPC feedback', () {
    testWidgets(
      'defers saved toast until RPC completes, shows inline danger banner with Retry on failure, and preserves edited form inputs',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledTransport();
        fake.currentIntegrations = [
          const IntegrationView(
            id: 'github-mcp',
            kind: 'mcp',
            name: 'GitHub MCP',
            enabled: true,
            settings: {
              'transport': 'http',
              'accessMode': 'read_write',
              'url': 'https://mcp.example.com/github',
              'timeoutMs': 30000,
            },
          ),
        ];

        Completer<
          ({IntegrationView integration, List<IntegrationView> integrations})
        >?
        pendingSave;
        fake.onSaveIntegration = (integration, {renameFrom, clearSecrets}) =>
            pendingSave!.future;

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => McpStage(
                              conn: conn,
                              gov: gov,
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

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // Open GitHub MCP detail view.
        await tester.tap(find.byKey(const Key('shell.mcps.row.github-mcp')));
        await tester.pumpAndSettle();

        // Edit the URL field.
        final urlField = find.byKey(const Key('shell.mcps.detail.url'));
        await tester.enterText(urlField, 'https://mcp.internal.example/github');
        await tester.pump();

        // Start a save RPC that stays in-flight.
        pendingSave = Completer();
        final saveBtn = find.byKey(const Key('shell.integrations.editor.save'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pump();

        // Zero premature saved toast while RPC is in-flight; button shows busy state.
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);
        expect(find.text('保存中…'), findsOneWidget);

        // Reject the RPC.
        pendingSave.completeError(
          const SuperAgentApiException(400, '服务地址未通过 Hub 白名单校验'),
        );
        await tester.pumpAndSettle();

        // Inline danger banner appears with error + Retry + Dismiss.
        final banner = find.byKey(
          const Key('shell.mcps.detail.saveErrorBanner'),
        );
        expect(banner, findsOneWidget);
        expect(
          find.descendant(
            of: banner,
            matching: find.textContaining('服务地址未通过 Hub 白名单校验'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mcps.detail.saveError.retry')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mcps.detail.saveError.dismiss')),
          findsOneWidget,
        );

        // No saved toast; destructive error toast is shown instead.
        expect(find.text('已保存设置'), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.actionToast')),
            matching: find.byIcon(LucideIcons.triangleAlert),
          ),
          findsOneWidget,
        );

        // Edited URL remains intact in the form.
        expect(
          find.text('https://mcp.internal.example/github'),
          findsOneWidget,
        );

        // Retry succeeds -> saved toast appears only after RPC resolves.
        pendingSave = Completer();
        await tester.tap(
          find.byKey(const Key('shell.mcps.detail.saveError.retry')),
        );
        await tester.pump();
        expect(find.text('已保存设置'), findsNothing);

        final updated = fake.currentIntegrations.first.copyWith(
          settings: {
            ...fake.currentIntegrations.first.settings,
            'url': 'https://mcp.internal.example/github',
          },
        );
        fake.currentIntegrations = [updated];
        pendingSave.complete((integration: updated, integrations: [updated]));
        await tester.pumpAndSettle();

        expect(banner, findsNothing);
        expect(find.text('已保存设置'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.actionToast')),
            matching: find.byIcon(LucideIcons.circleCheck),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('PluginsStage and PluginDetailView post-RPC feedback', () {
    testWidgets(
      'defers saved toast until RPC completes, shows inline danger banner below hero card, and preserves edits on failure',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledTransport();
        fake.currentInstalledPlugins = const [
          InstalledPluginView(
            id: 'github-plugin',
            name: 'GitHub',
            command: 'node',
            configSchema: [
              PluginConfigFieldView(key: 'repo', label: '仓库', type: 'string'),
            ],
          ),
        ];
        fake.currentIntegrations = const [
          IntegrationView(
            id: 'github-plugin',
            kind: 'plugin',
            name: 'GitHub',
            enabled: true,
            settings: {
              'command': 'node',
              'config': {'repo': 'org/old-repo'},
            },
          ),
        ];

        Completer<
          ({IntegrationView integration, List<IntegrationView> integrations})
        >?
        pendingSave;
        fake.onSaveIntegration = (integration, {renameFrom, clearSecrets}) =>
            pendingSave!.future;

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scroll = ScrollController();

        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          scroll.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => PluginsStage(
                              conn: conn,
                              gov: gov,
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

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.plugins.row.github-plugin')),
        );
        await tester.pumpAndSettle();

        // Edit the schema text field.
        final repoInput = find.byType(EditableText).first;
        await tester.enterText(repoInput, 'org/new-repo');
        await tester.pump();

        // Trigger save while RPC stays pending.
        pendingSave = Completer();
        final saveBtn = find.byKey(const Key('shell.plugins.detail.save'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pump();

        expect(find.byKey(const Key('shell.actionToast')), findsNothing);
        expect(find.text('保存中…'), findsOneWidget);

        // Fail RPC.
        pendingSave.completeError(
          const SuperAgentApiException(422, '插件配置校验失败'),
        );
        await tester.pumpAndSettle();

        final banner = find.byKey(
          const Key('shell.plugins.detail.saveErrorBanner'),
        );
        expect(banner, findsOneWidget);
        expect(
          find.descendant(
            of: banner,
            matching: find.textContaining('插件配置校验失败'),
          ),
          findsOneWidget,
        );
        expect(find.text('已保存设置'), findsNothing);
        expect(find.text('org/new-repo'), findsOneWidget);

        // Retry and succeed.
        pendingSave = Completer();
        await tester.tap(
          find.byKey(const Key('shell.plugins.detail.saveError.retry')),
        );
        await tester.pump();
        expect(find.text('已保存设置'), findsNothing);

        final updated = fake.currentIntegrations.first.copyWith(
          settings: const {
            'command': 'node',
            'config': {'repo': 'org/new-repo'},
          },
        );
        fake.currentIntegrations = [updated];
        pendingSave.complete((integration: updated, integrations: [updated]));
        await tester.pumpAndSettle();

        expect(banner, findsNothing);
        expect(find.text('已保存设置'), findsOneWidget);
      },
    );
  });

  group('PlanHeaderActions post-RPC export toast', () {
    testWidgets(
      'emits export confirmation toast only after PlansState.lastExport resolves and stays silent on failure',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledTransport();
        const plan = PlanDetailView(
          id: 42,
          slug: 'release-plan',
          title: '发布计划',
          status: PlanStatus.executing,
          project: 'core',
          createdAt: 1000,
          updatedAt: 2000,
        );
        fake.currentPlans = const [plan];

        Completer<PlanExportResult>? pendingExport;
        fake.onExportPlan = (planRef, {writeToProject = false}) =>
            pendingExport!.future;

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final plansBloc = PlansBloc(connection: connBloc);
        final govBloc = GovernanceBloc(connection: connBloc);

        addTearDown(() async {
          await plansBloc.close();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: plansBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: Center(
                      child: BlocBuilder<PlansBloc, PlansState>(
                        builder: (_, plans) => PlanHeaderActions(
                          plan: plan,
                          gov: govBloc.state,
                          mutating: plans.mutating,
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

        // 1) Export fails -> no toast while in-flight, no success toast on failure.
        pendingExport = Completer<PlanExportResult>();
        await tester.tap(find.byKey(const Key('plans.detail.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.detail.exportButton')));
        await tester.pump();

        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        pendingExport.completeError(const SuperAgentApiException(500, '磁盘已满'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // 2) Export succeeds -> no toast while in-flight, confirmation toast after lastExport resolves.
        pendingExport = Completer<PlanExportResult>();
        await tester.tap(find.byKey(const Key('plans.detail.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.detail.exportButton')));
        await tester.pump();

        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        pendingExport.complete(
          const PlanExportResult(
            planId: 42,
            slug: 'release-plan',
            markdown: '# 发布计划',
            suggestedFilename: 'release-plan.md',
            writtenPath: '/tmp/core/.superagent/plans/release-plan.md',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        expect(
          find.textContaining('/tmp/core/.superagent/plans/release-plan.md'),
          findsOneWidget,
        );
      },
    );
  });

  group('Error scoping, detail onRetry, and batch partial failure', () {
    testWidgets(
      'cross-stage and cross-item saveError scoping prevents leaking across Hooks, MCPs, and Plugins',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledTransport();
        const mcpA = IntegrationView(
          id: 'mcp_a',
          kind: 'mcp',
          name: 'MCP Alpha',
          enabled: true,
          settings: {
            'transport': 'stdio',
            'command': 'npx',
            'args': <String>[],
          },
        );
        const mcpB = IntegrationView(
          id: 'mcp_b',
          kind: 'mcp',
          name: 'MCP Beta',
          enabled: true,
          settings: {
            'transport': 'stdio',
            'command': 'npx',
            'args': <String>[],
          },
        );
        const pluginA = IntegrationView(
          id: 'plugin_a',
          kind: 'plugin',
          name: 'Plugin Alpha',
          enabled: true,
          settings: {'command': 'node'},
        );
        fake.currentIntegrations = const [mcpA, mcpB, pluginA];
        fake.currentInstalledPlugins = const [
          InstalledPluginView(
            id: 'plugin_a',
            name: 'Plugin Alpha',
            command: 'node',
            version: '1.0.0',
          ),
        ];
        fake.currentHooks = const [
          HookConfigView(
            id: 'hook_1',
            name: 'Hook 1',
            scope: 'global',
            on: ['plan.completed'],
            action: HookCommandActionView(command: 'echo ok'),
            enabled: true,
          ),
        ];
        fake.onSaveRole = (role, {renameFrom}) async =>
            throw const SuperAgentApiException(500, '角色保存失败');
        fake.onSaveIntegration = (
          integration, {
          renameFrom,
          clearSecrets,
        }) async => throw const SuperAgentApiException(500, 'MCP A 保存失败');

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final hooksScroll = ScrollController();
        final mcpsScroll = ScrollController();
        final pluginsScroll = ScrollController();

        tester.view.physicalSize = const Size(1600, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          hooksScroll.dispose();
          mcpsScroll.dispose();
          pluginsScroll.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => Row(
                              children: [
                                Expanded(
                                  child: HooksStage(
                                    conn: conn,
                                    gov: gov,
                                    scrollController: hooksScroll,
                                  ),
                                ),
                                Expanded(
                                  child: McpStage(
                                    conn: conn,
                                    gov: gov,
                                    scrollController: mcpsScroll,
                                  ),
                                ),
                                Expanded(
                                  child: PluginsStage(
                                    conn: conn,
                                    gov: gov,
                                    scrollController: pluginsScroll,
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

        // 1) A failed role.save must NOT leak into Hooks, MCPs, or Plugins banners.
        govBloc.add(
          const GovernanceRoleSaved(
            role: RoleView(
              name: 'reviewer',
              prompt: 'Review code',
              providerKind: 'anthropic',
              providerName: 'anthropic',
              modelId: 'claude-sonnet-4-5',
              collaboration: 'autonomous',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(govBloc.state.saveError, isNotNull);
        expect(govBloc.state.lastSaveAction, 'role.save');
        expect(
          find.byKey(const Key('shell.hooks.saveErrorBanner')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.mcps.saveErrorBanner')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.plugins.saveErrorBanner')),
          findsNothing,
        );

        // 2) A failed integration.save on mcp_a shows in McpStage list, NOT HooksStage or PluginsStage.
        govBloc.add(
          GovernanceIntegrationSaved(
            integration: mcpA.copyWith(enabled: false),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.mcps.saveErrorBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.hooks.saveErrorBanner')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.plugins.saveErrorBanner')),
          findsNothing,
        );

        // 3) Tapping mcp_b clears stale mcp_a error and never shows mcp_a error in mcp_b detail view.
        await tester.tap(find.byKey(const Key('shell.mcps.row.mcp_b')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.mcps.detail.saveErrorBanner')),
          findsNothing,
        );

        // Even if an error for mcp_a arrives while mcp_b detail is open, mcp_b detail must not show it.
        govBloc.add(
          GovernanceIntegrationSaved(
            integration: mcpA.copyWith(enabled: false),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.mcps.detail.saveErrorBanner')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'McpDetailView and PluginDetailView wire onRetry only for retryable actions (sync retries sync, delete omits retry)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledTransport();
        const mcpA = IntegrationView(
          id: 'mcp_a',
          kind: 'mcp',
          name: 'MCP Alpha',
          enabled: true,
          settings: {
            'transport': 'stdio',
            'command': 'npx',
            'args': <String>[],
          },
        );
        const pluginA = IntegrationView(
          id: 'plugin_a',
          kind: 'plugin',
          name: 'Plugin Alpha',
          enabled: true,
          settings: {'command': 'node'},
        );
        fake.currentIntegrations = const [mcpA, pluginA];
        fake.currentInstalledPlugins = const [
          InstalledPluginView(
            id: 'plugin_a',
            name: 'Plugin Alpha',
            command: 'node',
            version: '1.0.0',
          ),
        ];

        var syncCalls = 0;
        var saveCalls = 0;
        fake.onSyncIntegrations = ({String? id}) async {
          syncCalls += 1;
          throw const SuperAgentApiException(502, '同步上游超时');
        };
        fake.onSaveIntegration =
            (integration, {renameFrom, clearSecrets}) async {
              saveCalls += 1;
              return (
                integration: integration,
                integrations: fake.currentIntegrations,
              );
            };
        fake.onDeleteIntegration = (id, {bool force = false}) async =>
            throw const SuperAgentApiException(500, '删除失败');

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final mcpsScroll = ScrollController();
        final pluginsScroll = ScrollController();

        tester.view.physicalSize = const Size(1440, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          mcpsScroll.dispose();
          pluginsScroll.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => Row(
                              children: [
                                Expanded(
                                  child: McpStage(
                                    conn: conn,
                                    gov: gov,
                                    scrollController: mcpsScroll,
                                  ),
                                ),
                                Expanded(
                                  child: PluginsStage(
                                    conn: conn,
                                    gov: gov,
                                    scrollController: pluginsScroll,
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

        // Open MCP detail and trigger a sync failure on mcp_a.
        await tester.tap(find.byKey(const Key('shell.mcps.row.mcp_a')));
        await tester.pumpAndSettle();

        govBloc.add(const GovernanceIntegrationsSynced(id: 'mcp_a'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.mcps.detail.saveErrorBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mcps.detail.saveError.retry')),
          findsOneWidget,
        );

        // Clicking Retry must invoke sync (onRefreshTools), NOT saveIntegration.
        final beforeSyncCalls = syncCalls;
        await tester.tap(
          find.byKey(const Key('shell.mcps.detail.saveError.retry')),
        );
        await tester.pumpAndSettle();

        expect(syncCalls, beforeSyncCalls + 1);
        expect(saveCalls, 0);

        // Trigger a delete failure on mcp_a -> Retry button must be omitted.
        govBloc.add(const GovernanceIntegrationDeleted('mcp_a'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.mcps.detail.saveErrorBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mcps.detail.saveError.retry')),
          findsNothing,
        );

        // Open Plugin detail and trigger a sync failure on plugin_a -> Retry calls onRecheck, not save.
        await tester.tap(find.byKey(const Key('shell.plugins.row.plugin_a')));
        await tester.pumpAndSettle();

        govBloc.add(const GovernanceIntegrationsSynced(id: 'plugin_a'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.plugins.detail.saveErrorBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.plugins.detail.saveError.retry')),
          findsOneWidget,
        );

        final pluginSyncBefore = syncCalls;
        await tester.tap(
          find.byKey(const Key('shell.plugins.detail.saveError.retry')),
        );
        await tester.pumpAndSettle();

        expect(syncCalls, pluginSyncBefore + 1);
        expect(saveCalls, 0);

        // Delete failure on plugin_a -> Retry button must be omitted.
        govBloc.add(const GovernanceIntegrationDeleted('plugin_a'));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.plugins.detail.saveErrorBanner')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.plugins.detail.saveError.retry')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'McpStage 全部停用 surfaces error toast even when one item succeeds and another fails in the same frame',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledTransport();
        const mcpA = IntegrationView(
          id: 'mcp_a',
          kind: 'mcp',
          name: 'MCP Alpha',
          enabled: true,
          settings: {
            'transport': 'stdio',
            'command': 'npx',
            'args': <String>[],
          },
        );
        const mcpB = IntegrationView(
          id: 'mcp_b',
          kind: 'mcp',
          name: 'MCP Beta',
          enabled: true,
          settings: {
            'transport': 'stdio',
            'command': 'npx',
            'args': <String>[],
          },
        );
        fake.currentIntegrations = const [mcpA, mcpB];
        fake.onSaveIntegration =
            (integration, {renameFrom, clearSecrets}) async {
              if (integration.id == 'mcp_a') {
                fake.currentIntegrations = [integration, mcpB];
                return (
                  integration: integration,
                  integrations: fake.currentIntegrations,
                );
              }
              throw const SuperAgentApiException(500, '停用 MCP Beta 失败');
            };

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final scrollCtrl = ScrollController();

        addTearDown(() async {
          scrollCtrl.dispose();
          await govBloc.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(extensions: const [AppVisualTokens.light]),
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: ActionToastHost(
                child: MultiBlocProvider(
                  providers: [
                    BlocProvider.value(value: connBloc),
                    BlocProvider.value(value: govBloc),
                  ],
                  child: Scaffold(
                    body: BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => McpStage(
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

        // Trigger 全部停用 from overflow menu and confirm destructive dialog.
        await tester.tap(find.byKey(const Key('shell.mcps.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.mcps.menu.disableAll')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();

        // Both saveSuccessNonce (mcp_a) and saveErrorNonce (mcp_b) advanced in the same batch.
        expect(govBloc.state.saveSuccessNonce, 1);
        expect(govBloc.state.saveErrorNonce, 1);

        // Destructive error toast MUST be displayed (never dropped), and success toast must NOT appear.
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        expect(find.textContaining('停用 MCP Beta 失败'), findsWidgets);
        expect(find.text('已停用全部 MCP 服务'), findsNothing);
      },
    );

    test('GovernanceBloc separates integrationSyncSuccessNonce from saveSuccessNonce and tracks cron.run errors', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = _ControlledTransport();
      var shouldFailCron = true;
      fake.onRunCronJobNow = (name) async {
        if (shouldFailCron) {
          throw const SuperAgentApiException(500, '定时任务执行失败');
        }
        return (triggerId: 'trig-1', job: name);
      };

      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final govBloc = GovernanceBloc(connection: connBloc);

      addTearDown(() async {
        await govBloc.close();
        await connBloc.close();
      });

      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'admin-token',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 1) Integration sync success increments integrationSyncSuccessNonce, NOT saveSuccessNonce.
      govBloc.add(const GovernanceIntegrationsSynced());
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(govBloc.state.integrationSyncSuccessNonce, 1);
      expect(govBloc.state.saveSuccessNonce, 0);
      expect(govBloc.state.lastSaveAction, 'integration.sync');

      // 2) Failed cron.run sets saveError + saveErrorNonce + lastSaveAction='cron.run'.
      govBloc.add(const GovernanceCronJobRunNow('nightly'));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(govBloc.state.saveError, contains('定时任务执行失败'));
      expect(govBloc.state.saveErrorNonce, 1);
      expect(govBloc.state.lastSaveAction, 'cron.run');

      // 3) Successful cron.run clears saveError and increments saveSuccessNonce.
      shouldFailCron = false;
      govBloc.add(const GovernanceCronJobRunNow('nightly'));
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(govBloc.state.saveError, isNull);
      expect(govBloc.state.saveSuccessNonce, 1);
      expect(govBloc.state.lastSaveAction, 'cron.run');
    });
  });
}
