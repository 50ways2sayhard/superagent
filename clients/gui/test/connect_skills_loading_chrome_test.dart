import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:superagent_gui/core/local_hub/local_hub_supervisor.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/state/async_data_slice.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/ui_labels.dart';
import 'package:superagent_gui/core/widgets/async_state_widgets.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/core/widgets/stage_scaffold.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/connect/ui/connect_view.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hook_editor_dialog.dart';
import 'package:superagent_gui/features/governance/ui/hooks/hooks_stage.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_auth_dialog.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_logs_dialog.dart';
import 'package:superagent_gui/features/governance/ui/shared/main_session_activation_form.dart';
import 'package:superagent_gui/features/governance/ui/stages/skills_stage.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_conversation_tab.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/worker_stream_tab.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

class _ControllableLocalHubSupervisor extends UnsupportedLocalHubSupervisor {
  Completer<LocalHubInspection>? inspectCompleter;
  int initAndStartCalls = 0;

  @override
  bool get isSupported => true;

  @override
  Future<LocalHubInspection> inspect({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) {
    if (inspectCompleter != null) {
      return inspectCompleter!.future;
    }
    return Future.value(
      LocalHubInspection(
        supported: true,
        dataDir: prefs.dataDir.isEmpty ? '/tmp/.superagent' : prefs.dataDir,
        hubUrl: 'http://127.0.0.1:${portOverride ?? 8787}',
        initialized: true,
        running: false,
      ),
    );
  }

  @override
  Future<LocalHubActionResult> initialize({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    initAndStartCalls += 1;
    return LocalHubActionResult(
      ok: true,
      hubUrl: 'http://127.0.0.1:${portOverride ?? 8787}',
    );
  }

  @override
  Future<LocalHubActionResult> ensureRunning({
    LocalHubPreferences prefs = const LocalHubPreferences(),
    int? portOverride,
  }) async {
    return LocalHubActionResult(
      ok: true,
      hubUrl: 'http://127.0.0.1:${portOverride ?? 8787}',
      ownership: LocalHubOwnership.managedByClient,
    );
  }
}

class _PendingPluginTransport extends FakeTransport {
  Completer<Map<String, dynamic>>? authBeginCompleter;
  Completer<Map<String, dynamic>>? pluginLogsCompleter;
  Completer<HubUser>? whoamiCompleter;
  Completer<void>? saveMainSessionCompleter;

  @override
  Future<
    ({MainSessionModelView? model, bool configurable, ModelCatalogView? models})
  >
  activateMainSession({
    required String provider,
    required String modelId,
    String? apiKey,
    String? baseUrl,
    String? api,
    String? thinkingLevel,
  }) async {
    if (saveMainSessionCompleter != null) {
      await saveMainSessionCompleter!.future;
    }
    return super.activateMainSession(
      provider: provider,
      modelId: modelId,
      apiKey: apiKey,
      baseUrl: baseUrl,
      api: api,
      thinkingLevel: thinkingLevel,
    );
  }

  @override
  Future<HubUser> whoami() {
    if (whoamiCompleter != null) return whoamiCompleter!.future;
    return super.whoami();
  }

  @override
  Future<Map<String, dynamic>> beginIntegrationAuth({
    required String id,
    String? mode,
  }) {
    calls.add('integrations/auth/begin:$id');
    if (authBeginCompleter != null) return authBeginCompleter!.future;
    return super.beginIntegrationAuth(id: id, mode: mode);
  }

  @override
  Future<Map<String, dynamic>> pluginLogs({
    required String id,
    int? tailBytes,
  }) {
    calls.add('plugins/logs:$id');
    if (pluginLogsCompleter != null) return pluginLogsCompleter!.future;
    return super.pluginLogs(id: id, tailBytes: tailBytes);
  }
}

Widget _wrapApp(Widget child) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(data: systemCjkLightDesktopTheme, child: child),
  );
}

const _adminConn = HubConnectionState(
  phase: HubConnectionPhase.connected,
  hubUrl: 'http://127.0.0.1:7788',
  token: 'tok',
  user: HubUser(login: 'alice', admin: true),
);

void main() {
  group('ConnectView alignment', () {
    testWidgets(
      'shows neutral loading status and disables local connect button while localInspection is null',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveLocalHubPreferences(
          const LocalHubPreferences(autoStartOnLaunch: false),
        );
        final supervisor = _ControllableLocalHubSupervisor();
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        addTearDown(bloc.close);

        expect(bloc.state.localHubSupported, isTrue);
        expect(bloc.state.mode, HubConnectionMode.local);
        expect(bloc.state.localInspection, isNull);

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<ConnectionBloc>.value(
              value: bloc,
              child: const ConnectView(guiCommit: 'aaaaaaa1111'),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('正在检测本机服务状态…'), findsOneWidget);
        expect(find.textContaining('尚未初始化'), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const Key('connect.localPanel')),
            matching: find.byType(AsyncLoadingIndicator),
          ),
          findsOneWidget,
        );
        final liveRegionFinder = find.descendant(
          of: find.byKey(const Key('connect.localPanel')),
          matching: find.byType(LiveStatusRegion),
        );
        expect(liveRegionFinder, findsOneWidget);
        final liveRegion = tester.widget<LiveStatusRegion>(liveRegionFinder);
        expect(liveRegion.label, '正在检测本机服务状态…');
        expect(liveRegion.kind, LiveStatusKind.status);
        expect(
          find.descendant(
            of: find.byKey(const Key('connect.localPanel')),
            matching: find.byType(SaSpinner),
          ),
          findsOneWidget,
        );

        final buttonFinder = find.byKey(
          const Key('connect.localConnectButton'),
        );
        final button = tester.widget<SaButton>(buttonFinder);
        expect(button.onPressed, isNull);
        expect(find.text('正在检测本机服务…'), findsOneWidget);
        await tester.tap(buttonFinder);
        await tester.pump(const Duration(milliseconds: 200));
        expect(supervisor.initAndStartCalls, 0);
      },
    );

    testWidgets(
      'shows spinner prefix and busy label on local and remote connect buttons while connecting',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveLocalHubPreferences(
          const LocalHubPreferences(autoStartOnLaunch: true),
        );
        final supervisor = _ControllableLocalHubSupervisor();
        final fake = _PendingPluginTransport();
        final localBloc = ConnectionBloc(
          storage: storage,
          localHubSupervisor: supervisor,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        addTearDown(localBloc.close);

        expect(localBloc.state.phase, HubConnectionPhase.connecting);

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<ConnectionBloc>.value(
              value: localBloc,
              child: const ConnectView(guiCommit: 'aaaaaaa1111'),
            ),
          ),
        );
        await tester.pump();

        final localPanel = find.byKey(const Key('connect.localPanel'));
        final localButton = find.byKey(const Key('connect.localConnectButton'));
        expect(
          find.descendant(of: localButton, matching: find.byType(SaSpinner)),
          findsOneWidget,
        );
        // Simultaneous localInspection == null && connecting == true aligns
        // status copy and avoids rendering a second competing spinner.
        expect(
          find.descendant(of: localPanel, matching: find.byType(SaSpinner)),
          findsOneWidget,
        );
        expect(find.text('正在检测本机服务状态…'), findsNothing);
        final connectingLiveRegion = tester.widget<LiveStatusRegion>(
          find.descendant(
            of: localPanel,
            matching: find.byType(LiveStatusRegion),
          ),
        );
        expect(connectingLiveRegion.label, '正在连接本机服务…');
        expect(connectingLiveRegion.kind, LiveStatusKind.status);
        expect(
          find.descendant(of: localButton, matching: find.text('正在连接本机服务…')),
          findsOneWidget,
        );

        // Remote mode connecting spinner on connect.submitButton
        final remoteCompleter = Completer<HubUser>();
        final remoteFake = _PendingPluginTransport()
          ..whoamiCompleter = remoteCompleter;
        final remoteBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => remoteFake,
        );
        addTearDown(() {
          if (!remoteCompleter.isCompleted) {
            remoteCompleter.completeError(Exception('cancelled'));
          }
          return remoteBloc.close();
        });

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<ConnectionBloc>.value(
              value: remoteBloc,
              child: const ConnectView(guiCommit: 'aaaaaaa1111'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        remoteBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
            mode: HubConnectionMode.remote,
          ),
        );
        await tester.pump();
        await tester.pump();

        final submitButton = find.byKey(const Key('connect.submitButton'));
        expect(
          find.descendant(of: submitButton, matching: find.byType(SaSpinner)),
          findsOneWidget,
        );
        expect(
          find.descendant(of: submitButton, matching: find.text('正在验证身份…')),
          findsOneWidget,
        );

        remoteCompleter.completeError(Exception('cancelled'));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'applies ellipsis to saved profile text and reactively updates version footer on URL edit',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        const longName =
            'Very Long Saved Profile Name That Should Ellipsize Cleanly Without Wrapping';
        const longUrl =
            'https://very-long-subdomain.internal.example.com:7788/path/to/hub';
        await storage.upsertProfile(
          const HubProfile(
            id: 'remote-long',
            name: longName,
            mode: HubConnectionMode.remote,
            hubUrl: longUrl,
            token: 'tok-long',
          ),
        );
        final fake = FakeTransport()
          ..currentHealth = const HubBuildInfo(commit: 'bbbbbbb2222');
        final bloc = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        addTearDown(bloc.close);

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<ConnectionBloc>.value(
              value: bloc,
              child: const ConnectView(guiCommit: 'aaaaaaa1111'),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final nameText = tester.widget<Text>(find.text(longName));
        expect(nameText.maxLines, 1);
        expect(nameText.overflow, TextOverflow.ellipsis);

        final urlText = tester.widget<Text>(find.text(longUrl));
        expect(urlText.maxLines, 1);
        expect(urlText.overflow, TextOverflow.ellipsis);

        // Initially matches probed Hub URL -> shows bbbbbbb and mismatch warning.
        expect(find.text('版本：GUI aaaaaaa ↔ Hub bbbbbbb'), findsOneWidget);
        expect(
          find.byKey(const Key('connect.versionMismatch')),
          findsOneWidget,
        );

        // Editing Hub URL reactively clears the mismatched Hub build info.
        await tester.enterText(
          find.byKey(const Key('connect.hubUrlField')),
          'https://other-hub.example.com:9999',
        );
        await tester.pump();

        expect(find.text('版本：GUI aaaaaaa ↔ Hub 未知'), findsOneWidget);
        expect(find.byKey(const Key('connect.versionMismatch')), findsNothing);
      },
    );
  });

  group('SkillsStage chrome', () {
    testWidgets(
      'uses StageScrollBody (maxWidth 1080), StageHeader with reload action, and StageEmptyCard',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await gov.close();
          await conn.close();
        });

        await tester.pumpWidget(
          _wrapApp(
            MultiBlocProvider(
              providers: [
                BlocProvider<ConnectionBloc>.value(value: conn),
                BlocProvider<GovernanceBloc>.value(value: gov),
              ],
              child: Scaffold(
                body: SkillsStage(
                  conn: _adminConn,
                  gov: const GovernanceState(
                    isLoading: false,
                    hasLoaded: true,
                    skillsReloadable: true,
                  ),
                  scrollController: scrollController,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final scrollBody = tester.widget<StageScrollBody>(
          find.byType(StageScrollBody),
        );
        expect(scrollBody.scrollKey, const Key('shell.skillsStage'));
        expect(scrollBody.maxWidth, 1080);

        final header = tester.widget<StageHeader>(find.byType(StageHeader));
        expect(header.itemCount, 0);
        expect(header.subtitle, isNotNull);
        expect(
          find.byKey(const Key('shell.skills.reloadButton')),
          findsOneWidget,
        );

        expect(find.byType(StageEmptyCard), findsOneWidget);
        expect(
          find.ancestor(
            of: find.byType(StageEmptyCard),
            matching: find.byType(SaCard),
          ),
          findsNothing,
        );
        expect(find.textContaining('当前未配置本地 Skills'), findsOneWidget);
      },
    );

    testWidgets(
      'hides reloadButton for non-admin users and switches layout across 780px content breakpoint',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() async {
          scrollController.dispose();
          await gov.close();
          await conn.close();
        });

        const nonAdminConn = HubConnectionState(
          phase: HubConnectionPhase.connected,
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok',
          user: HubUser(login: 'bob', admin: false),
        );
        const sampleSkill = LocalSkillSummaryView(
          name: 'local/tdd',
          description: 'Test driven development workflow',
          bind: 'always',
          version: 'abcdef1234567890',
          files: ['SKILL.md'],
        );

        Widget buildAtWidth(double width) {
          return _wrapApp(
            MultiBlocProvider(
              providers: [
                BlocProvider<ConnectionBloc>.value(value: conn),
                BlocProvider<GovernanceBloc>.value(value: gov),
              ],
              child: Scaffold(
                body: Center(
                  child: SizedBox(
                    width: width,
                    height: 700,
                    child: SkillsStage(
                      conn: nonAdminConn,
                      gov: const GovernanceState(
                        isLoading: false,
                        hasLoaded: true,
                        skillsReloadable: true,
                        skills: [sampleSkill],
                      ),
                      scrollController: scrollController,
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        // Narrow viewport (720px -> inner content width 680px < 780px):
        // stacked Column layout, reload button hidden for non-admin.
        tester.view.physicalSize = const Size(1200, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(buildAtWidth(720));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.skills.reloadButton')),
          findsNothing,
        );
        final narrowList = find.byKey(const Key('shell.skills.listPane'));
        final narrowViewer = find.byKey(const Key('shell.skills.viewerPane'));
        expect(narrowList, findsOneWidget);
        expect(narrowViewer, findsOneWidget);
        final narrowListRect = tester.getRect(narrowList);
        final narrowViewerRect = tester.getRect(narrowViewer);
        expect(
          narrowViewerRect.top,
          greaterThanOrEqualTo(narrowListRect.bottom),
        );

        // Wide viewport (900px -> inner content width 860px >= 780px):
        // side-by-side Row layout.
        await tester.pumpWidget(buildAtWidth(900));
        await tester.pumpAndSettle();

        final wideList = find.byKey(const Key('shell.skills.listPane'));
        final wideViewer = find.byKey(const Key('shell.skills.viewerPane'));
        expect(wideList, findsOneWidget);
        expect(wideViewer, findsOneWidget);
        final wideListRect = tester.getRect(wideList);
        final wideViewerRect = tester.getRect(wideViewer);
        expect(wideViewerRect.left, greaterThanOrEqualTo(wideListRect.right));
      },
    );
  });

  group('WorkerStreamTab and secondary view loaders', () {
    testWidgets(
      'WorkerStreamTab uses AsyncLoadingIndicator when loading and keeps plain empty text otherwise',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        addTearDown(() async {
          await detailBloc.close();
          await board.close();
          await conn.close();
        });

        const ticket = TicketSummary(
          id: 'T-stream-load',
          shortName: 't-stream-load',
          title: 'Stream load test',
          phase: TicketPhase.working,
        );
        const trace = [
          TraceEntryView(
            seq: 1,
            at: 1_700_000_000_000,
            kind: 'assignment.started',
            assignmentId: 'A-1',
            data: {
              'assignee': {'profile': 'coder'},
            },
          ),
        ];

        Widget buildStream({required bool loading}) {
          return _wrapApp(
            BlocProvider<TicketDetailBloc>.value(
              value: detailBloc,
              child: Scaffold(
                body: WorkerStreamTab(
                  ticket: ticket,
                  detail: TicketDetailState(
                    openTicketId: ticket.id,
                    ticket: ticket,
                    trace: trace,
                    runStreams: {
                      'A-1': RunStreamState(
                        assignmentId: 'A-1',
                        loading: loading,
                        running: false,
                        events: const [],
                      ),
                    },
                  ),
                ),
              ),
            ),
          );
        }

        await tester.pumpWidget(buildStream(loading: true));
        await tester.pump();

        expect(find.byType(AsyncLoadingIndicator), findsOneWidget);
        expect(find.text('正在加载原始输出流…'), findsOneWidget);
        expect(find.byType(LiveStatusRegion), findsOneWidget);

        // Switch filter to stderr while loading.
        await tester.tap(
          find.byKey(const Key('shell.execution.stream.filter.stderr')),
        );
        await tester.pump();

        expect(find.byType(AsyncLoadingIndicator), findsOneWidget);
        expect(find.text('正在加载 stderr…'), findsOneWidget);

        // When not loading, plain empty text renders without AsyncLoadingIndicator.
        await tester.pumpWidget(buildStream(loading: false));
        await tester.pumpAndSettle();

        expect(find.byType(AsyncLoadingIndicator), findsNothing);
        expect(find.text('暂无 stderr 输出'), findsOneWidget);

        // Switch back to raw stream ('all') and verify non-loading empty copy.
        await tester.tap(
          find.byKey(const Key('shell.execution.stream.filter.all')),
        );
        await tester.pumpAndSettle();

        expect(find.byType(AsyncLoadingIndicator), findsNothing);
        expect(find.text(executorStreamWaitingHint), findsOneWidget);
      },
    );

    testWidgets(
      'HooksStage and HookEditorDialog render AsyncLoadingIndicator while testing hooks',
      (tester) async {
        final testCompleter = Completer<HookTestResultView>();
        final fake = FakeTransport()
          ..onTestHook = ({
            String? id,
            HookConfigView? hook,
            String? event,
            String? projectId,
          }) => testCompleter.future;
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final scrollController = ScrollController();
        addTearDown(() async {
          if (!testCompleter.isCompleted) {
            testCompleter.complete(
              const HookTestResultView(
                hookId: 'h-1',
                hookName: 'Cleanup',
                event: 'plan.completed',
                cwd: '/tmp',
                status: 'succeeded',
                ok: true,
                exitCode: 0,
                stdout: 'ok',
                stderr: '',
                durationMs: 12,
                timedOut: false,
              ),
            );
          }
          scrollController.dispose();
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pump();

        const hook = HookConfigView(
          id: 'h-1',
          name: 'Cleanup',
          enabled: true,
          on: ['plan.completed'],
          scope: 'global',
          action: HookCommandActionView(command: 'echo ok'),
        );

        await tester.pumpWidget(
          _wrapApp(
            MultiBlocProvider(
              providers: [
                BlocProvider<ConnectionBloc>.value(value: conn),
                BlocProvider<GovernanceBloc>.value(value: gov),
              ],
              child: Scaffold(
                body: BlocBuilder<GovernanceBloc, GovernanceState>(
                  builder: (context, govState) => HooksStage(
                    conn: _adminConn,
                    gov: govState.copyWith(
                      isLoading: false,
                      hasLoaded: true,
                      hooksSupported: true,
                      hooksSlice: const AsyncDataSlice(
                        data: [hook],
                        hasLoaded: true,
                      ),
                    ),
                    scrollController: scrollController,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.hooks.card.h-1.test')));
        await tester.pump();

        final testingFinder = find.byKey(
          const Key('shell.hooks.card.h-1.testing'),
        );
        expect(testingFinder, findsOneWidget);
        expect(tester.widget(testingFinder), isA<AsyncLoadingIndicator>());
        expect(find.byType(CircularProgressIndicator), findsNothing);

        testCompleter.complete(
          const HookTestResultView(
            hookId: 'h-1',
            hookName: 'Cleanup',
            event: 'plan.completed',
            cwd: '/tmp',
            status: 'succeeded',
            ok: true,
            exitCode: 0,
            stdout: 'ok',
            stderr: '',
            durationMs: 12,
            timedOut: false,
          ),
        );
        await tester.pumpAndSettle();

        // Open HookEditorDialog and trigger its inline test run.
        final editorTestCompleter = Completer<HookTestResultView>();
        fake.onTestHook = ({
          String? id,
          HookConfigView? hook,
          String? event,
          String? projectId,
        }) => editorTestCompleter.future;

        await tester.pumpWidget(
          _wrapApp(
            MultiBlocProvider(
              providers: [
                BlocProvider<ConnectionBloc>.value(value: conn),
                BlocProvider<GovernanceBloc>.value(value: gov),
              ],
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Center(
                    child: SaButton.custom(
                      key: const Key('test.openHookEditor'),
                      onPressed: () => showHookEditorDialog(
                        ctx,
                        existing: hook,
                        projects: const [],
                      ),
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('test.openHookEditor')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('hooks.editor.test')));
        await tester.pump();

        final bannerFinder = find.byKey(
          const Key('hooks.editor.testingBanner'),
        );
        expect(bannerFinder, findsOneWidget);
        expect(
          find.descendant(
            of: bannerFinder,
            matching: find.byType(AsyncLoadingIndicator),
          ),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);

        editorTestCompleter.complete(
          const HookTestResultView(
            hookId: 'h-1',
            hookName: 'Cleanup',
            event: 'plan.completed',
            cwd: '/tmp',
            status: 'succeeded',
            ok: true,
            exitCode: 0,
            stdout: 'ok',
            stderr: '',
            durationMs: 12,
            timedOut: false,
          ),
        );
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'PluginAuthDialog and PluginLogsDialog render AsyncLoadingIndicator while loading',
      (tester) async {
        final authCompleter = Completer<Map<String, dynamic>>();
        final logsCompleter = Completer<Map<String, dynamic>>();
        final fake = _PendingPluginTransport()
          ..authBeginCompleter = authCompleter
          ..pluginLogsCompleter = logsCompleter;
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() async {
          if (!authCompleter.isCompleted) {
            authCompleter.complete({
              'ok': true,
              'integrationId': 'demo-plugin',
              'sessionId': 's1',
              'mode': 'device_code',
            });
          }
          if (!logsCompleter.isCompleted) {
            logsCompleter.complete({
              'ok': true,
              'id': 'demo-plugin',
              'content': '',
              'truncated': false,
            });
          }
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pump();

        const integration = IntegrationView(
          id: 'demo-plugin',
          name: 'Demo Plugin',
          kind: 'plugin',
          enabled: true,
          status: IntegrationRuntimeStatusView(state: 'disconnected'),
        );

        await tester.pumpWidget(
          _wrapApp(
            MultiBlocProvider(
              providers: [
                BlocProvider<ConnectionBloc>.value(value: conn),
                BlocProvider<GovernanceBloc>.value(value: gov),
              ],
              child: Scaffold(
                body: Builder(
                  builder: (ctx) => Column(
                    children: [
                      SaButton.custom(
                        key: const Key('test.openAuth'),
                        onPressed: () =>
                            showPluginAuthDialog(ctx, integration: integration),
                        child: const Text('Auth'),
                      ),
                      SaButton.custom(
                        key: const Key('test.openLogs'),
                        onPressed: () =>
                            showPluginLogsDialog(ctx, pluginId: 'demo-plugin'),
                        child: const Text('Logs'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Auth dialog loading state
        await tester.tap(find.byKey(const Key('test.openAuth')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.descendant(
            of: find.byKey(const Key('shell.plugins.authDialog')),
            matching: find.byType(AsyncLoadingIndicator),
          ),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);

        Navigator.of(
          tester.element(find.byKey(const Key('shell.plugins.authDialog'))),
        ).pop();
        await tester.pumpAndSettle();

        // Logs dialog loading state
        await tester.tap(find.byKey(const Key('test.openLogs')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        expect(
          find.descendant(
            of: find.byKey(const Key('shell.plugins.logsDialog')),
            matching: find.byType(AsyncLoadingIndicator),
          ),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);

        authCompleter.complete({
          'ok': true,
          'integrationId': 'demo-plugin',
          'sessionId': 's1',
          'mode': 'device_code',
        });
        logsCompleter.complete({
          'ok': true,
          'id': 'demo-plugin',
          'content': '',
          'truncated': false,
        });
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'MainSessionActivationForm uses ExcludeSemantics + FCircularProgress without LiveStatusRegion on submit button',
      (tester) async {
        final saveCompleter = Completer<void>();
        final fake = _PendingPluginTransport()
          ..saveMainSessionCompleter = saveCompleter;
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        addTearDown(() async {
          if (!saveCompleter.isCompleted) saveCompleter.complete();
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pump();

        await tester.pumpWidget(
          _wrapApp(
            BlocProvider<GovernanceBloc>.value(
              value: gov,
              child: Scaffold(
                body: SingleChildScrollView(
                  child: BlocBuilder<GovernanceBloc, GovernanceState>(
                    builder: (context, govState) => MainSessionActivationForm(
                      gov: govState,
                      keyPrefix: 'shell.mainSession',
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.descendant(
            of: find.byKey(const Key('shell.mainSession.apiKeyField')),
            matching: find.byType(EditableText),
          ),
          'sk-ant-test-key',
        );
        await tester.pump();

        final buttonFinder = find.byKey(
          const Key('shell.mainSession.activateButton'),
        );
        await tester.tap(buttonFinder);
        await tester.pump();
        await tester.pump();

        expect(
          find.descendant(of: buttonFinder, matching: find.byType(SaSpinner)),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: buttonFinder,
            matching: find.byType(ExcludeSemantics),
          ),
          findsWidgets,
        );
        expect(
          find.descendant(
            of: buttonFinder,
            matching: find.byType(LiveStatusRegion),
          ),
          findsNothing,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);

        saveCompleter.complete();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'PlanConversationTab pairs FCircularProgress with LiveStatusRegion in active plan progress row',
      (tester) async {
        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final gov = GovernanceBloc(connection: conn);
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final plans = PlansBloc(connection: conn);
        final layout = ShellLayoutCubit();
        addTearDown(() async {
          await detail.close();
          await layout.close();
          await board.close();
          await plans.close();
          await mainSession.close();
          await gov.close();
          await conn.close();
        });

        const plan = PlanDetailView(
          id: 42,
          slug: 'active-plan',
          title: 'Active Plan',
          status: PlanStatus.executing,
          initiator: 'alice',
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<GovernanceBloc>.value(value: gov),
              BlocProvider<MainSessionBloc>.value(value: mainSession),
              BlocProvider<PlansBloc>.value(value: plans),
              BlocProvider<TicketBoardCubit>.value(value: board),
              BlocProvider<ShellLayoutCubit>.value(value: layout),
              BlocProvider<TicketDetailBloc>.value(value: detail),
            ],
            child: _wrapApp(
              Scaffold(
                body: SizedBox(
                  width: 720,
                  height: 600,
                  child: PlanConversationTab(
                    plan: plan,
                    gov: const GovernanceState(),
                    items: const [],
                    loading: false,
                    sending: true,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final progressRow = find.byKey(
          const Key('plans.detail.conversation.liveProgress.42'),
        );
        expect(progressRow, findsOneWidget);
        expect(
          find.descendant(
            of: progressRow,
            matching: find.byType(LiveStatusRegion),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: progressRow, matching: find.byType(SaSpinner)),
          findsOneWidget,
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
      },
    );
  });
}
