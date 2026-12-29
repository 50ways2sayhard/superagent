import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/executors/executors_section.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/governance/ui/projects/projects_section.dart';
import 'package:superagent_gui/features/governance/ui/roles/roles_section.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';

import 'support/fake_transport.dart';

class _GuardTestTransport extends FakeTransport {
  bool failNextSaveCronJob = false;
  bool failNextSaveIntegration = false;
  Completer<List<HookConfigView>>? nextSaveHook;

  @override
  Future<List<CronJobView>> saveCronJob(
    CronJobView job, {
    String? renameFrom,
  }) async {
    if (failNextSaveCronJob) {
      failNextSaveCronJob = false;
      throw const SuperAgentApiException(500, 'cron save failed');
    }
    return super.saveCronJob(job, renameFrom: renameFrom);
  }

  @override
  Future<({IntegrationView integration, List<IntegrationView> integrations})>
  saveIntegration(
    IntegrationView integration, {
    String? renameFrom,
    List<String>? clearSecrets,
  }) async {
    if (failNextSaveIntegration) {
      failNextSaveIntegration = false;
      throw const SuperAgentApiException(500, 'integration save failed');
    }
    return super.saveIntegration(
      integration,
      renameFrom: renameFrom,
      clearSecrets: clearSecrets,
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
}

Future<ConnectionStorage> _createStorage() async {
  SharedPreferences.setMockInitialValues({});
  return ConnectionStorage(await SharedPreferences.getInstance());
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

Future<({ConnectionBloc conn, GovernanceBloc gov, PlansBloc plans})> _connect(
  WidgetTester tester,
  FakeTransport fake,
) async {
  final storage = await _createStorage();
  final conn = ConnectionBloc(
    storage: storage,
    clientFactory: ({required baseUrl, required token}) => fake,
  );
  final gov = GovernanceBloc(connection: conn);
  final plans = PlansBloc(connection: conn);
  addTearDown(() async {
    await plans.close();
    await gov.close();
    await conn.close();
  });
  return (conn: conn, gov: gov, plans: plans);
}

void main() {
  group('CronStage unsaved-edit discard guard', () {
    testWidgets(
      'guards job switch and New button when dirty, allows clean/reverted switch, resets after save, and stays dirty on validation or RPC error',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport()
          ..currentCronJobs = [
            const CronJobView(
              job: 'daily-standup',
              enabled: true,
              prompt: 'Daily standup summary',
              at: ['09:00'],
            ),
            const CronJobView(
              job: 'nightly-audit',
              enabled: true,
              prompt: 'Nightly audit report',
              at: ['23:00'],
            ),
          ];
        final blocs = await _connect(tester, fake);
        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
              BlocProvider.value(value: blocs.plans),
            ],
            child: _wrapForui(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => CronStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scrollCtrl,
                      ),
                    ),
              ),
            ),
          ),
        );

        blocs.conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // 1) Clean switch between jobs -> no confirm dialog.
        await tester.tap(
          find.byKey(const Key('shell.cron.item.daily-standup')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.text('Daily standup summary'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.cron.item.nightly-audit')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.text('Nightly audit report'), findsOneWidget);

        // 2) Dirty edit -> switching job prompts; Keep Editing preserves draft.
        await tester.enterText(
          find.byKey(const Key('shell.cron.promptField')),
          'Edited audit prompt',
        );
        await tester.pump();

        await tester.tap(
          find.byKey(const Key('shell.cron.item.daily-standup')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.text('Edited audit prompt'), findsOneWidget);

        // 3) Dirty edit -> clicking New prompts; Confirm Discard switches to New.
        await tester.tap(find.byKey(const Key('shell.cron.newButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.text('Edited audit prompt'), findsNothing);

        // 4) Reverting edit back to baseline switches cleanly with no prompt.
        await tester.enterText(
          find.byKey(const Key('shell.cron.nameField')),
          'temp-draft',
        );
        await tester.pump();
        await tester.enterText(
          find.byKey(const Key('shell.cron.nameField')),
          '',
        );
        await tester.pump();
        await tester.tap(
          find.byKey(const Key('shell.cron.item.daily-standup')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);

        // 5) Validation failure keeps form dirty.
        await tester.enterText(
          find.byKey(const Key('shell.cron.nameField')),
          '',
        );
        await tester.pump();
        final saveBtn = find.byKey(const Key('shell.cron.saveButton'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.cron.item.nightly-audit')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // 6) Hub RPC failure keeps form dirty; retry success resets dirty state.
        await tester.enterText(
          find.byKey(const Key('shell.cron.nameField')),
          'daily-standup',
        );
        await tester.enterText(
          find.byKey(const Key('shell.cron.promptField')),
          'Updated standup prompt',
        );
        await tester.pump();

        fake.failNextSaveCronJob = true;
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        // Still dirty after RPC failure -> prompts on switch.
        await tester.tap(
          find.byKey(const Key('shell.cron.item.nightly-audit')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // Retry save succeeds -> resets dirty baseline -> switch has no prompt.
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.cron.item.nightly-audit')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.text('Nightly audit report'), findsOneWidget);
      },
    );
  });

  group('McpStage & McpDetailView unsaved-edit discard guard', () {
    testWidgets(
      'prompts on Back when dirty, keeps edits on Cancel, stays dirty on save error, and returns cleanly after save success',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport()
          ..currentIntegrations = [
            const IntegrationView(
              id: 'mcp-github',
              kind: 'mcp',
              name: 'GitHub MCP',
              enabled: true,
              settings: {
                'transport': 'stdio',
                'command': 'npx',
                'args': ['-y', '@modelcontextprotocol/server-github'],
              },
            ),
          ];
        final blocs = await _connect(tester, fake);
        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
            ],
            child: _wrapForui(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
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
        );

        blocs.conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // Open detail view -> clean Back returns immediately.
        await tester.tap(find.byKey(const Key('shell.mcps.row.mcp-github')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mcps.detail.mcp-github')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.mcps.detail.back')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.mcps.detail.mcp-github')),
          findsNothing,
        );

        // Reopen, edit command -> Back prompts; Keep Editing preserves edit.
        await tester.tap(find.byKey(const Key('shell.mcps.row.mcp-github')));
        await tester.pumpAndSettle();
        final cmdField = find.byKey(const Key('shell.mcps.detail.command'));
        await tester.ensureVisible(cmdField);
        await tester.enterText(cmdField, 'uvx');
        await tester.pump();

        final backBtn = find.byKey(const Key('shell.mcps.detail.back'));
        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mcps.detail.mcp-github')),
          findsOneWidget,
        );
        expect(find.text('uvx'), findsOneWidget);

        // Save failure keeps form dirty -> Back still prompts.
        fake.failNextSaveIntegration = true;
        final saveBtn = find.byKey(const Key('shell.integrations.editor.save'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // Save success resets dirty baseline -> Back returns immediately.
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.mcps.detail.mcp-github')),
          findsNothing,
        );

        // Confirm discard flow returns to list.
        await tester.tap(find.byKey(const Key('shell.mcps.row.mcp-github')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(cmdField);
        await tester.enterText(cmdField, 'discard-me');
        await tester.pump();
        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mcps.detail.mcp-github')),
          findsNothing,
        );
      },
    );
  });

  group('PluginsStage & PluginDetailView unsaved-edit discard guard', () {
    testWidgets(
      'prompts on Back when dirty, preserves edits on Cancel, stays dirty on save failure, and resets after save success',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport()
          ..currentInstalledPlugins = [
            const InstalledPluginView(
              id: 'feishu',
              name: 'Feishu',
              command: 'node',
              configSchema: [
                PluginConfigFieldView(
                  key: 'app_id',
                  label: 'App ID',
                  type: 'string',
                ),
              ],
            ),
          ]
          ..currentIntegrations = [
            const IntegrationView(
              id: 'feishu',
              kind: 'plugin',
              name: 'Feishu',
              enabled: true,
              settings: {
                'command': 'node',
                'config': {'app_id': 'cli_initial'},
              },
            ),
          ];
        final blocs = await _connect(tester, fake);
        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
              BlocProvider.value(value: blocs.plans),
            ],
            child: _wrapForui(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => PluginsStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scrollCtrl,
                      ),
                    ),
              ),
            ),
          ),
        );

        blocs.conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // Clean Back returns immediately.
        await tester.tap(find.byKey(const Key('shell.plugins.row.feishu')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.plugins.detail.feishu')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.plugins.detail.back')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.plugins.detail.feishu')),
          findsNothing,
        );

        // Reopen and edit App ID field.
        await tester.tap(find.byKey(const Key('shell.plugins.row.feishu')));
        await tester.pumpAndSettle();

        final appIdField = find.byType(FTextField).first;
        await tester.ensureVisible(appIdField);
        await tester.enterText(appIdField, 'cli_modified');
        await tester.pump();

        final backBtn = find.byKey(const Key('shell.plugins.detail.back'));
        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.plugins.detail.feishu')),
          findsOneWidget,
        );
        expect(find.text('cli_modified'), findsOneWidget);

        // Save failure keeps dirty state.
        fake.failNextSaveIntegration = true;
        final saveBtn = find.byKey(const Key('shell.plugins.detail.save'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // Save success resets dirty state -> Back returns cleanly.
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.plugins.detail.feishu')),
          findsNothing,
        );

        // Confirm discard returns to list.
        await tester.tap(find.byKey(const Key('shell.plugins.row.feishu')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(appIdField);
        await tester.enterText(appIdField, 'cli_discard');
        await tester.pump();
        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.plugins.detail.feishu')),
          findsNothing,
        );
      },
    );
  });

  group('HookEditorDialog unsaved-edit discard guard', () {
    testWidgets(
      'guards Cancel, Close, and system back when dirty, allows clean/reverted close, and preserves save-in-flight protection',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport();
        final blocs = await _connect(tester, fake);
        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
            ],
            child: _wrapForui(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
                builder: (_, conn) =>
                    BlocBuilder<GovernanceBloc, GovernanceState>(
                      builder: (_, gov) => HooksStage(
                        conn: conn,
                        gov: gov,
                        scrollController: scrollCtrl,
                      ),
                    ),
              ),
            ),
          ),
        );

        blocs.conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // Clean create dialog closes immediately on system back.
        await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.byKey(const Key('hooks.editor.dialog')), findsNothing);

        // Dirty create dialog prompts on Cancel, Close, and system back.
        await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('hooks.editor.name')),
          'Draft Hook',
        );
        await tester.pump();

        // Cancel -> prompt -> Keep Editing.
        await tester.tap(find.byKey(const Key('hooks.editor.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);

        // Close icon -> prompt -> Keep Editing.
        await tester.tap(find.byKey(const Key('hooks.editor.close')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // System back -> prompt -> Keep Editing.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // Save-in-flight blocks system back without showing discard dialog.
        await tester.enterText(
          find.byKey(const Key('hooks.editor.id')),
          'draft-hook',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.command')),
          'echo hi',
        );
        await tester.pump();

        final pendingSave = Completer<List<HookConfigView>>();
        fake.nextSaveHook = pendingSave;
        await tester.tap(find.byKey(const Key('hooks.editor.save')));
        await tester.pump();

        await tester.binding.handlePopRoute();
        await tester.pump();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);

        // Save completes -> dialog auto-closes cleanly without discard prompt.
        pendingSave.complete(const []);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.byKey(const Key('hooks.editor.dialog')), findsNothing);
      },
    );
  });

  group('IntegrationEditorDialog unsaved-edit discard guard', () {
    testWidgets(
      'guards Cancel, Close, and system back when dirty, and does not block test connection',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport();
        final blocs = await _connect(tester, fake);
        final scrollCtrl = ScrollController();
        addTearDown(scrollCtrl.dispose);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
            ],
            child: _wrapForui(
              BlocBuilder<ConnectionBloc, HubConnectionState>(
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
        );

        blocs.conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        Future<void> openAddDialog() async {
          await tester.tap(find.byKey(const Key('shell.mcps.moreMenu')));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('shell.mcps.menu.add')));
          await tester.pumpAndSettle();
        }

        // Clean dialog closes immediately on Cancel.
        await openAddDialog();
        expect(
          find.byKey(const Key('shell.integrations.editor.dialog')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.integrations.editor.cancel')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.integrations.editor.dialog')),
          findsNothing,
        );

        // Dirty dialog prompts on Cancel, Close, and system back; Test still works.
        await openAddDialog();
        await tester.enterText(
          find.byKey(const Key('shell.integrations.editor.name')),
          'Custom MCP',
        );
        await tester.enterText(
          find.byKey(const Key('shell.integrations.editor.id')),
          'custom-mcp',
        );
        await tester.pump();

        // Test connection is not blocked while dirty.
        await tester.tap(
          find.byKey(const Key('shell.integrations.editor.test')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);

        // Close button prompts -> Keep Editing.
        await tester.tap(
          find.byKey(const Key('shell.integrations.editor.close')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // System back prompts -> Confirm Discard closes dialog.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.integrations.editor.dialog')),
          findsNothing,
        );
      },
    );
  });

  group('ProjectEditorCard, RoleEditorCard, and ExecutorEditorCard create-mode guards', () {
    testWidgets(
      'ProjectEditorCard guards dirty create-mode draft on Cancel, Close, and system back',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport();
        final blocs = await _connect(tester, fake);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
            ],
            child: _wrapForui(
              SingleChildScrollView(
                child: BlocBuilder<ConnectionBloc, HubConnectionState>(
                  builder: (_, conn) =>
                      BlocBuilder<GovernanceBloc, GovernanceState>(
                        builder: (_, gov) => ProjectsSection(
                          conn: conn,
                          gov: gov,
                          onStartChatWithProject: (_) {},
                        ),
                      ),
                ),
              ),
            ),
          ),
        );

        blocs.conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // Clean create dialog closes immediately.
        await tester.tap(
          find.byKey(const Key('shell.projects.openEditorButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.projects.editorDialog')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.projects.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.projects.editorDialog')),
          findsNothing,
        );

        // Dirty create draft prompts on Cancel, Close, and system back.
        await tester.tap(
          find.byKey(const Key('shell.projects.openEditorButton')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.projects.nameField')),
          'new-project',
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('shell.projects.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.projects.closeEditorButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.projects.editorDialog')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'RoleEditorCard guards dirty create-mode draft on Cancel and system back',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport();
        final blocs = await _connect(tester, fake);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
            ],
            child: _wrapForui(
              SingleChildScrollView(
                child: BlocBuilder<ConnectionBloc, HubConnectionState>(
                  builder: (_, conn) =>
                      BlocBuilder<GovernanceBloc, GovernanceState>(
                        builder: (_, gov) => RolesSection(conn: conn, gov: gov),
                      ),
                ),
              ),
            ),
          ),
        );

        blocs.conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // Clean create dialog closes immediately.
        await tester.tap(find.byKey(const Key('shell.roles.openEditorButton')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.roles.editorDialog')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.roles.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.byKey(const Key('shell.roles.editorDialog')), findsNothing);

        // Dirty create draft prompts on Cancel and system back.
        await tester.tap(find.byKey(const Key('shell.roles.openEditorButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.roles.nameField')),
          'qa-lead',
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('shell.roles.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.roles.editorDialog')), findsNothing);
      },
    );

    testWidgets(
      'ExecutorEditorCard guards dirty create-mode draft on Cancel and system back',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport();
        final blocs = await _connect(tester, fake);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
            ],
            child: _wrapForui(
              SingleChildScrollView(
                child: BlocBuilder<ConnectionBloc, HubConnectionState>(
                  builder: (_, conn) =>
                      BlocBuilder<GovernanceBloc, GovernanceState>(
                        builder: (_, gov) =>
                            ExecutorsSection(conn: conn, gov: gov),
                      ),
                ),
              ),
            ),
          ),
        );

        blocs.conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        // Clean create dialog closes immediately.
        await tester.tap(
          find.byKey(const Key('shell.executors.openEditorButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.executors.editorDialog')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.executors.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.executors.editorDialog')),
          findsNothing,
        );

        // Dirty create draft prompts on Cancel and system back.
        await tester.tap(
          find.byKey(const Key('shell.executors.openEditorButton')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.executors.idField')),
          'my-worker',
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('shell.executors.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.executors.editorDialog')),
          findsNothing,
        );
      },
    );
  });
}
