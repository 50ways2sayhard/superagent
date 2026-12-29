import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/executors/executor_editor_card.dart';
import 'package:superagent_gui/features/governance/ui/executors/executors_section.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_detail_view.dart';
import 'package:superagent_gui/features/governance/ui/integrations/mcp_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_detail_view.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_entry_model.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugins_stage.dart';
import 'package:superagent_gui/features/governance/ui/projects/projects_section.dart';
import 'package:superagent_gui/features/governance/ui/roles/roles_section.dart';
import 'package:superagent_gui/features/governance/ui/shared/governance_unsaved_guard.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/chrome/banners.dart';
import 'package:superagent_gui/features/shell/ui/settings/settings_stage.dart';
import 'package:superagent_gui/features/shell/ui/sidebar/left_sidebar_pane.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_terminal_adapter.dart';
import 'support/fake_transport.dart';

class _GuardTestTransport extends FakeTransport {
  bool failNextSaveCronJob = false;
  bool failNextSaveIntegration = false;
  Completer<List<HookConfigView>>? nextSaveHook;
  final Map<String, Completer<List<CronJobView>>> pendingCronSaves = {};
  Completer<
    ({IntegrationView integration, List<IntegrationView> integrations})
  >?
  nextSaveIntegration;

  @override
  Future<List<CronJobView>> saveCronJob(
    CronJobView job, {
    String? renameFrom,
  }) async {
    if (failNextSaveCronJob) {
      failNextSaveCronJob = false;
      throw const SuperAgentApiException(500, 'cron save failed');
    }
    final pending = pendingCronSaves.remove(job.job);
    if (pending != null) {
      calls.add('cron/save:${job.job}');
      return pending.future;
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
        tester.view.physicalSize = const Size(1280, 1400);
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

        // 1) Clean drill-down and Back -> no confirm dialog.
        await tester.tap(
          find.byKey(const Key('shell.cron.item.daily-standup')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.text('Daily standup summary'), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.cron.detail.back')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);

        await tester.tap(
          find.byKey(const Key('shell.cron.item.nightly-audit')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.text('Nightly audit report'), findsOneWidget);

        // 2) Dirty edit -> Back prompts; Keep Editing preserves draft.
        await tester.enterText(
          find.byKey(const Key('shell.cron.promptField')),
          'Edited audit prompt',
        );
        await tester.pump();

        await tester.tap(find.byKey(const Key('shell.cron.detail.back')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.text('Edited audit prompt'), findsOneWidget);

        // 3) Dirty edit -> Back + Confirm Discard returns to list, then New opens create view.
        await tester.tap(find.byKey(const Key('shell.cron.detail.back')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.text('Edited audit prompt'), findsNothing);

        await tester.tap(find.byKey(const Key('shell.cron.newButton')));
        await tester.pumpAndSettle();

        // 4) Reverting edit back to baseline returns cleanly with no prompt.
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
        await tester.tap(find.byKey(const Key('shell.cron.detail.back')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);

        await tester.tap(
          find.byKey(const Key('shell.cron.item.daily-standup')),
        );
        await tester.pumpAndSettle();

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
        final backBtn = find.byKey(const Key('shell.cron.detail.back'));
        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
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

        // Still dirty after RPC failure -> prompts on Back.
        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // Retry save succeeds -> resets dirty baseline -> Back has no prompt.
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pumpAndSettle();

        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.cron.item.nightly-audit')),
          findsOneWidget,
        );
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
          await tester.tap(find.byKey(const Key('shell.mcps.addButton')));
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

  group('PR #53 review regression tests', () {
    testWidgets(
      'Escape key dismisses clean GovernanceEditorDialog, prompts when dirty, and closes FSelect popover first without dismissing dialog',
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

        // 1) Clean modal dialog: Escape dismisses immediately with no prompt.
        await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.byKey(const Key('hooks.editor.dialog')), findsNothing);

        // 2) Dirty modal dialog: Escape while focus is directly inside an
        // editable FTextField prompts; Keep Editing preserves dialog.
        await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('hooks.editor.id')),
          'escape-test-hook',
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);
        expect(find.text('escape-test-hook'), findsOneWidget);

        // 3) With a descendant FSelect popover open, Escape closes ONLY the
        // popover and does NOT dismiss or prompt the modal dialog.
        await tester.tap(find.byKey(const Key('hooks.editor.scope')));
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);

        // 4) Pressing Escape again (popover now closed) opens discard prompt.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);

        // Confirm discard via Escape -> closes dialog.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsNothing);
      },
    );

    testWidgets(
      'GovernanceEditorDialog recovers from _GovernanceReset mid-save so dialog does not get stuck',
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

        await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('hooks.editor.id')),
          'reset-mid-save',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.command')),
          'echo hi',
        );
        await tester.pump();

        fake.nextSaveHook = Completer<List<HookConfigView>>();
        await tester.tap(find.byKey(const Key('hooks.editor.save')));
        await tester.pump();

        // Disconnect triggers _GovernanceReset while save is in flight.
        blocs.conn.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();

        // Dialog should no longer be stuck awaiting save: Escape prompts discard.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsNothing);
      },
    );

    testWidgets(
      'McpDetailView ignores unrelated concurrent mutations while saving and resets cleanly on repeated offline failures',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport();
        fake.currentIntegrations = [
          const IntegrationView(
            id: 'mcp-1',
            kind: 'mcp',
            name: 'Filesystem MCP',
            enabled: true,
            settings: {
              'transport': 'stdio',
              'accessMode': 'read_only',
              'command': 'npx',
              'args': ['-y', '@modelcontextprotocol/server-filesystem'],
            },
          ),
        ];
        fake.currentCronJobs = [
          const CronJobView(
            job: 'daily-standup',
            enabled: true,
            at: ['09:00'],
            prompt: 'Daily standup',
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

        await tester.tap(find.byKey(const Key('shell.mcps.row.mcp-1')));
        await tester.pumpAndSettle();

        // Edit command and start an in-flight save.
        await tester.enterText(
          find.byKey(const Key('shell.mcps.detail.command')),
          'uvx',
        );
        await tester.pump();

        final saveCompleter =
            Completer<
              ({
                IntegrationView integration,
                List<IntegrationView> integrations,
              })
            >();
        fake.nextSaveIntegration = saveCompleter;
        final saveBtn = find.byKey(const Key('shell.integrations.editor.save'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pump();

        // Background integrations reload BEFORE the first mutation completes
        // (lastSaveAction == null && lastSaveTargetId == null) allocates a new
        // settings Map — must NOT trigger standalone fallback or wipe 'uvx'.
        fake.currentIntegrations = [
          IntegrationView(
            id: 'mcp-1',
            kind: 'mcp',
            name: 'Filesystem MCP',
            enabled: true,
            settings: Map<String, dynamic>.from(
              fake.currentIntegrations.first.settings,
            ),
          ),
        ];
        blocs.gov.add(const GovernanceIntegrationsReloadRequested());
        await tester.pumpAndSettle();
        expect(find.text('uvx'), findsOneWidget);

        // Unrelated cron.run completes while MCP save is still in flight.
        blocs.gov.add(const GovernanceCronJobRunNow('daily-standup'));
        await tester.pumpAndSettle();

        // User's edit ('uvx') must NOT be wiped by the unrelated saveSuccessNonce.
        expect(find.text('uvx'), findsOneWidget);

        // Complete the actual MCP save -> reloads cleanly and clears dirty state.
        final savedItem = fake.currentIntegrations.first.copyWith(
          settings: {
            ...fake.currentIntegrations.first.settings,
            'command': 'uvx',
          },
        );
        fake.currentIntegrations = [savedItem];
        saveCompleter.complete((
          integration: savedItem,
          integrations: [savedItem],
        ));
        await tester.pumpAndSettle();

        // Now disconnect (offline) and attempt saving twice with the same error.
        blocs.conn.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();

        // Reconnect, reopen detail, edit, then disconnect so _client == null
        // while detail view stays mounted? Re-test directly with McpDetailView
        // via McpStage by keeping item in state when offline:
        // After disconnect, GovernanceBloc resets integrations, so test repeated
        // offline failures on a standalone McpDetailView with scoped nonces.
        var saveCount = 0;
        var errorNonce = 0;
        var successNonce = 0;
        String? lastAction;
        String? lastTarget;
        String? saveError;
        late StateSetter hostSetState;

        await tester.pumpWidget(
          _wrapForui(
            StatefulBuilder(
              builder: (_, setState) {
                hostSetState = setState;
                return McpDetailView(
                  integration: savedItem,
                  isAdmin: true,
                  isBusy: false,
                  saveSuccessNonce: successNonce,
                  saveErrorNonce: errorNonce,
                  lastSaveAction: lastAction,
                  lastSaveTargetId: lastTarget,
                  saveError: saveError,
                  scrollController: scrollCtrl,
                  watches: const [],
                  onBack: () {},
                  onToggleEnabled: (_) {},
                  onTest: () {},
                  onRefreshTools: () {},
                  onDelete: () {},
                  onSave: (_, _) {
                    saveCount += 1;
                    hostSetState(() {
                      errorNonce += 1;
                      lastAction = 'integration.save';
                      lastTarget = 'mcp-1';
                      saveError = '尚未连接 Hub';
                    });
                  },
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('shell.mcps.detail.command')),
          'offline-cmd',
        );
        await tester.pump();

        // First offline failure.
        final offlineSaveBtn = find.byKey(
          const Key('shell.integrations.editor.save'),
        );
        await tester.ensureVisible(offlineSaveBtn);
        await tester.tap(offlineSaveBtn);
        await tester.pumpAndSettle();
        expect(saveCount, 1);
        expect(find.text('offline-cmd'), findsOneWidget);

        // Second offline failure with identical saveError string and isBusy == false.
        await tester.tap(offlineSaveBtn);
        await tester.pumpAndSettle();
        expect(saveCount, 2);
        expect(find.text('offline-cmd'), findsOneWidget);

        // A later unrelated saveSuccessNonce must NOT wipe the form because
        // _reloadOnNextUpdate was cleared by the second errorNonce.
        hostSetState(() {
          successNonce += 1;
          lastAction = 'integration.save';
          lastTarget = 'mcp-1';
        });
        await tester.pumpAndSettle();
        expect(find.text('offline-cmd'), findsOneWidget);
      },
    );

    testWidgets(
      'PluginDetailView ignores unrelated concurrent mutations while saving and resets cleanly on repeated offline failures',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport();
        fake.currentInstalledPlugins = [
          const InstalledPluginView(
            id: 'github-plugin',
            name: 'GitHub',
            version: '1.0.0',
            command: 'node',
            args: ['index.js'],
            configSchema: [
              PluginConfigFieldView(
                key: 'repo',
                label: 'Repository',
                type: 'string',
              ),
            ],
          ),
        ];
        fake.currentIntegrations = [
          const IntegrationView(
            id: 'github-plugin',
            kind: 'plugin',
            name: 'GitHub',
            enabled: true,
            settings: {
              'command': 'node',
              'args': ['index.js'],
              'config': {'repo': 'org/alpha'},
            },
          ),
        ];
        fake.currentCronJobs = [
          const CronJobView(
            job: 'daily-standup',
            enabled: true,
            at: ['09:00'],
            prompt: 'Daily standup',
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

        await tester.tap(
          find.byKey(const Key('shell.plugins.row.github-plugin')),
        );
        await tester.pumpAndSettle();

        final repoField = find.byType(FTextField).first;
        await tester.ensureVisible(repoField);
        await tester.enterText(repoField, 'org/in-flight');
        await tester.pump();

        final saveCompleter =
            Completer<
              ({
                IntegrationView integration,
                List<IntegrationView> integrations,
              })
            >();
        fake.nextSaveIntegration = saveCompleter;
        final saveBtn = find.byKey(const Key('shell.plugins.detail.save'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pump();

        // Background integrations reload BEFORE the first mutation completes
        // (lastSaveAction == null && lastSaveTargetId == null) allocates a new
        // settings Map — must NOT trigger standalone fallback or wipe edits.
        fake.currentIntegrations = [
          IntegrationView(
            id: 'github-plugin',
            kind: 'plugin',
            name: 'GitHub',
            enabled: true,
            settings: {
              'command': 'node',
              'args': ['index.js'],
              'config': {'repo': 'org/alpha'},
            },
          ),
        ];
        blocs.gov.add(const GovernanceIntegrationsReloadRequested());
        await tester.pumpAndSettle();
        expect(find.text('org/in-flight'), findsOneWidget);

        // Unrelated cron.run completes while plugin save is in flight.
        blocs.gov.add(const GovernanceCronJobRunNow('daily-standup'));
        await tester.pumpAndSettle();
        expect(find.text('org/in-flight'), findsOneWidget);

        // Complete the actual plugin save.
        final savedPlugin = fake.currentIntegrations.first.copyWith(
          settings: {
            ...fake.currentIntegrations.first.settings,
            'config': {'repo': 'org/in-flight'},
          },
        );
        fake.currentIntegrations = [savedPlugin];
        saveCompleter.complete((
          integration: savedPlugin,
          integrations: [savedPlugin],
        ));
        await tester.pumpAndSettle();
        expect(find.text('org/in-flight'), findsOneWidget);

        // Mirror repeated offline failures on PluginDetailView with scoped
        // nonces: identical error string + isBusy == false must clear
        // _reloadOnNextUpdate so later updates do not wipe edits.
        var saveCount = 0;
        var errorNonce = 0;
        var successNonce = 0;
        String? lastAction;
        String? lastTarget;
        String? saveError;
        late StateSetter hostSetState;
        final pluginEntry = PluginListEntry(
          id: 'github-plugin',
          manifest: fake.currentInstalledPlugins.first,
          config: savedPlugin,
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [BlocProvider.value(value: blocs.plans)],
            child: _wrapForui(
              StatefulBuilder(
                builder: (_, setState) {
                  hostSetState = setState;
                  return PluginDetailView(
                    entry: pluginEntry,
                    isAdmin: true,
                    isBusy: false,
                    saveSuccessNonce: successNonce,
                    saveErrorNonce: errorNonce,
                    lastSaveAction: lastAction,
                    lastSaveTargetId: lastTarget,
                    saveError: saveError,
                    scrollController: scrollCtrl,
                    watches: const [],
                    onBack: () {},
                    onToggleEnabled: (_) {},
                    onTest: () {},
                    onRemove: () {},
                    onLogin: () {},
                    onLogout: () {},
                    onRecheck: () {},
                    onSave: (_, _) {
                      saveCount += 1;
                      hostSetState(() {
                        errorNonce += 1;
                        lastAction = 'integration.save';
                        lastTarget = 'github-plugin';
                        saveError = '尚未连接 Hub';
                      });
                    },
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final offlineRepoField = find.byType(FTextField).first;
        await tester.ensureVisible(offlineRepoField);
        await tester.enterText(offlineRepoField, 'org/offline-edit');
        await tester.pump();

        final offlineSaveBtn = find.byKey(
          const Key('shell.plugins.detail.save'),
        );
        await tester.ensureVisible(offlineSaveBtn);
        await tester.tap(offlineSaveBtn);
        await tester.pumpAndSettle();
        expect(saveCount, 1);
        expect(find.text('org/offline-edit'), findsOneWidget);

        // Second offline failure with identical error string.
        await tester.tap(offlineSaveBtn);
        await tester.pumpAndSettle();
        expect(saveCount, 2);
        expect(find.text('org/offline-edit'), findsOneWidget);

        // Later saveSuccessNonce must NOT wipe edits because the second
        // errorNonce cleared _reloadOnNextUpdate.
        hostSetState(() {
          successNonce += 1;
          lastAction = 'integration.save';
          lastTarget = 'github-plugin';
        });
        await tester.pumpAndSettle();
        expect(find.text('org/offline-edit'), findsOneWidget);
      },
    );

    testWidgets(
      'CronStage handles quick-toggle failure, create-mode name collision, and concurrent cron.save without corrupting drafts or dirty state',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport();
        fake.currentCronJobs = [
          const CronJobView(
            job: 'daily-standup',
            enabled: true,
            at: ['09:00'],
            prompt: 'Daily standup summary',
          ),
          const CronJobView(
            job: 'weekly-report',
            enabled: false,
            weekdays: [1, 3, 5],
            at: ['18:00'],
            prompt: 'Weekly status report',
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

        // 1) Create-mode collision: typing existing job name 'daily-standup'
        // and an unrelated concurrent cron.save on 'weekly-report' must NOT
        // clobber the create draft.
        await tester.tap(find.byKey(const Key('shell.cron.newButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.cron.nameField')),
          'daily-standup',
        );
        await tester.enterText(
          find.byKey(const Key('shell.cron.promptField')),
          'My new create draft prompt',
        );
        await tester.pump();

        blocs.gov.add(
          GovernanceCronJobSaved(
            job: fake.currentCronJobs[1].copyWith(enabled: true),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('新建定时任务'), findsOneWidget);
        expect(find.text('My new create draft prompt'), findsOneWidget);

        // Discard create draft to return to list and open daily-standup.
        await tester.tap(find.byKey(const Key('shell.cron.detail.back')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.cron.item.daily-standup')),
        );
        await tester.pumpAndSettle();

        // 2) Concurrent cron.save: form save on daily-standup is in flight
        // while an unrelated save on weekly-report completes first.
        await tester.enterText(
          find.byKey(const Key('shell.cron.promptField')),
          'Updated standup in flight',
        );
        await tester.pump();

        final standupCompleter = Completer<List<CronJobView>>();
        fake.pendingCronSaves['daily-standup'] = standupCompleter;
        final saveBtn = find.byKey(const Key('shell.cron.saveButton'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pump();

        // Unrelated save on weekly-report completes immediately.
        blocs.gov.add(
          GovernanceCronJobSaved(
            job: fake.currentCronJobs[1].copyWith(enabled: false),
          ),
        );
        await tester.pumpAndSettle();

        // daily-standup form edits must NOT be wiped by weekly-report's save!
        expect(find.text('Updated standup in flight'), findsOneWidget);

        // Complete daily-standup save -> form reloads cleanly & resets dirty.
        final updatedStandup = fake.currentCronJobs.first.copyWith(
          prompt: 'Updated standup in flight',
        );
        fake.currentCronJobs = [updatedStandup, fake.currentCronJobs[1]];
        standupCompleter.complete(List<CronJobView>.from(fake.currentCronJobs));
        await tester.pumpAndSettle();

        // Now Back returns to list with no discard prompt.
        final backBtn = find.byKey(const Key('shell.cron.detail.back'));
        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.cron.item.weekly-report')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'SettingsStage guards tab switching when McpDetailView has unsaved edits',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport();
        fake.currentIntegrations = [
          const IntegrationView(
            id: 'mcp-1',
            kind: 'mcp',
            name: 'Filesystem MCP',
            enabled: true,
            settings: {
              'transport': 'stdio',
              'accessMode': 'read_only',
              'command': 'npx',
            },
          ),
        ];
        final blocs = await _connect(tester, fake);
        final layoutCubit = ShellLayoutCubit()..selectSection(NavSection.mcps);
        addTearDown(layoutCubit.close);
        final scrollCtrls = <String, ScrollController>{};
        addTearDown(() {
          for (final c in scrollCtrls.values) {
            c.dispose();
          }
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
              BlocProvider.value(value: blocs.plans),
              BlocProvider.value(value: layoutCubit),
            ],
            child: _wrapForui(
              BlocBuilder<ShellLayoutCubit, ShellLayoutState>(
                builder: (_, layout) =>
                    BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          BlocBuilder<GovernanceBloc, GovernanceState>(
                            builder: (_, gov) => SettingsStage(
                              layout: layout,
                              conn: conn,
                              gov: gov,
                              sizeClass: WindowSizeClass.expanded,
                              scrollControllerFor: (slot) => scrollCtrls
                                  .putIfAbsent(slot, ScrollController.new),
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

        await tester.tap(find.byKey(const Key('shell.mcps.row.mcp-1')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.mcps.detail.command')),
          'unsaved-cmd',
        );
        await tester.pump();

        // Tap another settings tab -> discard prompt appears.
        await tester.tap(find.byKey(const Key('shell.nav.plugins')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(layoutCubit.state.section, NavSection.mcps);

        // Keep Editing -> stays on MCP detail with edits intact.
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(layoutCubit.state.section, NavSection.mcps);
        expect(find.text('unsaved-cmd'), findsOneWidget);

        // Tap Plugins tab again -> Discard Changes -> switches tab.
        await tester.tap(find.byKey(const Key('shell.nav.plugins')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(layoutCubit.state.section, NavSection.plugins);
      },
    );

    testWidgets(
      'GovernanceEditorDialog stays awaiting save across unrelated mutation + background reload and auto-closes on own save success',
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
              at: ['09:00'],
              prompt: 'Daily standup',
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

        await tester.tap(find.byKey(const Key('shell.hooks.createButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('hooks.editor.id')),
          'concurrent-hook',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.name')),
          'Concurrent Hook',
        );
        await tester.enterText(
          find.byKey(const Key('hooks.editor.command')),
          'echo ok',
        );
        await tester.pump();

        final hookCompleter = Completer<List<HookConfigView>>();
        fake.nextSaveHook = hookCompleter;
        await tester.tap(find.byKey(const Key('hooks.editor.save')));
        await tester.pump();

        // Unrelated mutation finishes first (isSaving -> false, nonce advances),
        // followed by a background reload (isSaving: false, no nonce advance).
        blocs.gov.add(const GovernanceCronJobRunNow('daily-standup'));
        await tester.pumpAndSettle();
        blocs.gov.add(const GovernanceHooksReloadRequested());
        await tester.pumpAndSettle();

        // Modal must still be open and awaiting its own save (not misclassified
        // as _GovernanceReset).
        expect(find.byKey(const Key('hooks.editor.dialog')), findsOneWidget);

        // Complete the modal's own save -> must auto-close.
        final savedHook = const HookConfigView(
          id: 'concurrent-hook',
          name: 'Concurrent Hook',
          scope: 'global',
          action: HookCommandActionView(command: 'echo ok'),
        );
        fake.currentHooks = [savedHook];
        hookCompleter.complete([savedHook]);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('hooks.editor.dialog')), findsNothing);
      },
    );

    testWidgets(
      'MainSessionDegradedBanner and LeftSidebarPane active plan tiles guard unsaved governance edits',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport()
          ..currentPlans = [
            const PlanDetailView(
              id: 42,
              slug: 'alpha-plan',
              title: 'Alpha Plan',
              status: PlanStatus.executing,
              initiator: 'alice',
            ),
          ];
        final blocs = await _connect(tester, fake);
        final layoutCubit = ShellLayoutCubit()..selectSection(NavSection.cron);
        final boardCubit = TicketBoardCubit(connection: blocs.conn);
        final detailBloc = TicketDetailBloc(
          connection: blocs.conn,
          board: boardCubit,
        );
        final insightsBloc = InsightsBloc(connection: blocs.conn);
        final mainSessionBloc = MainSessionBloc(
          connection: blocs.conn,
          board: boardCubit,
          detail: detailBloc,
        );
        addTearDown(() async {
          await layoutCubit.close();
          await boardCubit.close();
          await detailBloc.close();
          await insightsBloc.close();
          await mainSessionBloc.close();
        });

        final registry = GovernanceEditorDirtyRegistry();
        registry.register(() => true);

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: blocs.gov),
              BlocProvider.value(value: blocs.plans),
              BlocProvider.value(value: layoutCubit),
              BlocProvider.value(value: boardCubit),
              BlocProvider.value(value: insightsBloc),
              BlocProvider.value(value: mainSessionBloc),
            ],
            child: _wrapForui(
              GovernanceEditorGuardScope(
                registry: registry,
                child: Column(
                  children: [
                    BlocBuilder<ConnectionBloc, HubConnectionState>(
                      builder: (_, conn) =>
                          MainSessionDegradedBanner(conn: conn),
                    ),
                    const Expanded(
                      child: Row(
                        children: [
                          SizedBox(width: 240, child: LeftSidebarPane()),
                          Expanded(child: SizedBox.shrink()),
                        ],
                      ),
                    ),
                  ],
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

        // 1) Expanded sidebar active plan tile prompts when dirty.
        await tester.tap(
          find.byKey(const Key('shell.sidebar.plan.alpha-plan')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(layoutCubit.state.section, NavSection.cron);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(layoutCubit.state.section, NavSection.cron);

        // 2) MainSessionDegradedBanner configure button prompts when dirty.
        await tester.tap(
          find.byKey(const Key('shell.mainSessionDegradedBanner.configure')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(layoutCubit.state.section, NavSection.cron);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(layoutCubit.state.section, NavSection.mainSession);
      },
    );

    testWidgets(
      'CronStage clears in-flight save tracking on job switch so stale save does not reload the newly selected job',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1400);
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
              at: ['09:00'],
              prompt: 'Daily standup summary',
            ),
            const CronJobView(
              job: 'weekly-report',
              enabled: true,
              weekdays: [1, 3, 5],
              at: ['18:00'],
              prompt: 'Weekly status report',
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

        // Start Save A on daily-standup (pending).
        await tester.tap(
          find.byKey(const Key('shell.cron.item.daily-standup')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.cron.promptField')),
          'Edited standup',
        );
        await tester.pump();
        final standupCompleter = Completer<List<CronJobView>>();
        fake.pendingCronSaves['daily-standup'] = standupCompleter;
        final saveBtn = find.byKey(const Key('shell.cron.saveButton'));
        await tester.ensureVisible(saveBtn);
        await tester.tap(saveBtn);
        await tester.pump();

        // Back out and open weekly-report while Save A is still in flight (confirm discard).
        final backBtn = find.byKey(const Key('shell.cron.detail.back'));
        await tester.ensureVisible(backBtn);
        await tester.tap(backBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.cron.item.weekly-report')),
        );
        await tester.pumpAndSettle();

        // Edit weekly-report locally.
        await tester.enterText(
          find.byKey(const Key('shell.cron.promptField')),
          'Local weekly draft',
        );
        await tester.pump();

        // Now Save A finishes -> must NOT reload or overwrite weekly-report!
        final updatedStandup = fake.currentCronJobs.first.copyWith(
          prompt: 'Edited standup',
        );
        fake.currentCronJobs = [updatedStandup, fake.currentCronJobs[1]];
        standupCompleter.complete(List<CronJobView>.from(fake.currentCronJobs));
        await tester.pumpAndSettle();

        expect(find.text('Local weekly draft'), findsOneWidget);
      },
    );

    testWidgets(
      'MainSessionDegradedBanner inside ShellBannerHost overflow popover navigates after confirming discard',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final fake = _GuardTestTransport();
        final blocs = await _connect(tester, fake);
        final layoutCubit = ShellLayoutCubit()..selectSection(NavSection.cron);
        addTearDown(layoutCubit.close);

        final registry = GovernanceEditorDirtyRegistry();
        registry.register(() => true);

        const conn = HubConnectionState(
          phase: HubConnectionPhase.connected,
          hubUrl: 'http://127.0.0.1:7788',
          token: 'admin-token',
          hubReachable: true,
          webSocketState: WebSocketConnectionState.connected,
          user: HubUser(login: 'admin', admin: true),
          hubStatus: HubStatus(
            code: 0,
            items: [
              HubStatusItem(kind: 'hub_paused', by: 'admin', reason: '维护'),
            ],
          ),
          hubBuild: HubBuildInfo(
            commit: 'abcdef1',
            mainSessionStatus: 'degraded',
            degradedReasons: ['main_session_not_configured'],
          ),
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: blocs.conn),
              BlocProvider.value(value: layoutCubit),
            ],
            child: _wrapForui(
              GovernanceEditorGuardScope(
                registry: registry,
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ShellBannerHost(conn: conn, isMainSessionSection: false),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // PauseBanner is primary; MainSessionDegradedBanner is inside overflow popover.
        expect(find.byKey(const Key('shell.pauseBanner')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.bannerOverflowTrigger')),
          findsOneWidget,
        );

        // Open overflow popover and tap Configure -> prompts, Cancel stays on cron.
        await tester.tap(find.byKey(const Key('shell.bannerOverflowTrigger')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.bannerOverflowPopover')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.mainSessionDegradedBanner.configure')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(layoutCubit.state.section, NavSection.cron);

        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(layoutCubit.state.section, NavSection.cron);

        // Re-open overflow popover, tap Configure, and confirm discard -> navigates to mainSession.
        await tester.tap(find.byKey(const Key('shell.bannerOverflowTrigger')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.bannerOverflowPopover')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.mainSessionDegradedBanner.configure')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(layoutCubit.state.section, NavSection.mainSession);
      },
    );

    testWidgets(
      'QuickSearch ticket selection guards unsaved inline governance edits before switching to work',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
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
            ),
          ];
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layout = ShellLayoutCubit();
        final terminalRegistry = TerminalSessionRegistry(
          connection: conn,
          adapterFactory: FakeTerminalEmulatorAdapter.new,
        );
        final dock = RightDockCubit(
          connection: conn,
          onTabClosed: (tab) => terminalRegistry.disposeTabById(tab.id),
          onReset: (tabs) =>
              terminalRegistry.disposeAllByIds(tabs.map((t) => t.id)),
        );
        addTearDown(() {
          terminalRegistry.dispose();
          dock.close();
          layout.close();
          conn.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: conn,
            layoutCubit: layout,
            rightDockCubit: dock,
            terminalSessionRegistry: terminalRegistry,
          ),
        );
        await tester.pumpAndSettle();

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );
        await tester.pumpAndSettle();

        layout.selectSection(NavSection.cron);
        await tester.pumpAndSettle();

        // Open daily-standup detail view and make CronJobDetailView dirty.
        await tester.tap(
          find.byKey(const Key('shell.cron.item.daily-standup')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.cron.promptField')),
          'Unsaved cron prompt',
        );
        await tester.pump();

        // Open QuickSearch via Ctrl+K and select ticket T-1.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.quickSearch.item.ticket.T-101')),
        );
        await tester.pumpAndSettle();

        // Discard dialog must appear; cancelling stays on cron with edits intact.
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(layout.state.section, NavSection.cron);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(layout.state.section, NavSection.cron);
        expect(find.text('Unsaved cron prompt'), findsOneWidget);

        // Re-open QuickSearch, select ticket T-101, and confirm discard -> switches to work.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.quickSearch.item.ticket.T-101')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(layout.state.section, NavSection.work);
      },
    );

    testWidgets(
      'ExecutorEditorCard discard guard triggers on budget caps and env edits',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        var cancelCount = 0;
        const existing = FleetProfileView(
          id: 'claude-budgeted',
          agent: 'claude_code',
          providerName: 'anthropic',
          providerKind: 'approved_saas',
          satisfies: ['coder.high'],
          capabilities: ['tools:write'],
          maxConcurrent: 2,
          maxCostUsd: 5.0,
          maxTurns: 40,
          env: {'CUSTOM_TOKEN': kProfileEnvMask},
        );

        await tester.pumpWidget(
          _wrapForui(
            SingleChildScrollView(
              child: ExecutorEditorCard(
                gov: const GovernanceState(profiles: [existing]),
                initialProfile: existing,
                onCancel: () => cancelCount++,
                onSave: (_, _) {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Clean edit form closes immediately without prompting.
        await tester.tap(find.byKey(const Key('shell.executors.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(cancelCount, 1);

        // 2) Editing maxCostUsd marks form dirty -> Cancel prompts.
        await tester.enterText(
          find.byKey(const Key('shell.executors.maxCostUsdField')),
          '9.5',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('shell.executors.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(cancelCount, 1);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // Reverting maxCostUsd back to baseline makes form clean again.
        await tester.enterText(
          find.byKey(const Key('shell.executors.maxCostUsdField')),
          '5.0',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('shell.executors.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(cancelCount, 2);

        // 3) Editing env (adding a new env var) marks form dirty -> Cancel prompts.
        await tester.tap(
          find.byKey(const Key('shell.executors.advancedToggle')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.executors.addEnvButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.executors.envKey.1')),
          'HTTP_PROXY',
        );
        await tester.enterText(
          find.byKey(const Key('shell.executors.envValue.1')),
          'http://127.0.0.1:8080',
        );
        await tester.pump();

        final cancelBtn = find.byKey(const Key('shell.executors.cancelButton'));
        await tester.ensureVisible(cancelBtn);
        await tester.tap(cancelBtn);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(cancelCount, 2);

        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(cancelCount, 3);
      },
    );
  });
}
