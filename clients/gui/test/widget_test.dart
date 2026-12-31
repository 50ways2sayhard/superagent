import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_ui/superagent_ui.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/directory_picker.dart';
import 'package:superagent_gui/core/platform/image_picker.dart';
import 'package:superagent_gui/core/platform/pasteboard_images.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/ui/connect_view.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/terminal/state/terminal_session_registry.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/core/widgets/animated_disclosure.dart';
import 'package:superagent_gui/core/widgets/app_icon_button.dart';
import 'package:superagent_gui/core/widgets/app_tooltip.dart';
import 'package:superagent_gui/core/widgets/person_bubble_shell.dart';
import 'package:superagent_gui/core/widgets/role_avatar.dart';
import 'package:superagent_gui/core/widgets/person_source_avatar.dart';
import 'package:superagent_gui/core/widgets/status_indicators.dart';
import 'package:superagent_gui/features/governance/ui/integrations/plugin_editor_section.dart';
import 'package:superagent_gui/features/governance/ui/roles/role_editor_card.dart';
import 'package:superagent_gui/features/main_session/ui/live_working_reply_card.dart';
import 'package:superagent_gui/features/conversation/ui/main_session_progress.dart';
import 'package:superagent_gui/features/conversation/ui/telegram_widgets.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/right_panel_task_detail.dart';

import 'support/fake_transport.dart';
import 'support/fake_terminal_adapter.dart';

void main() {
  group('ConnectView build identity', () {
    testWidgets('shows the GUI and Hub builds and flags a mismatch', (
      tester,
    ) async {
      final fake = FakeTransport();
      fake.currentHealth = const HubBuildInfo(commit: 'bbbbbbb2222');
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      addTearDown(bloc.close);

      await tester.pumpWidget(
        MaterialApp(
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: BlocProvider<ConnectionBloc>.value(
              value: bloc,
              child: const ConnectView(guiCommit: 'aaaaaaa1111'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('版本：GUI aaaaaaa ↔ Hub bbbbbbb'), findsOneWidget);
      expect(find.byKey(const Key('connect.versionMismatch')), findsOneWidget);
    });

    testWidgets(
      'does not flag a mismatch when the Hub reports the same commit',
      (tester) async {
        final fake = FakeTransport();
        // The Hub reports the full SHA, the GUI was built with the short one.
        fake.currentHealth = const HubBuildInfo(commit: 'aaaaaaa1111deadbeef');
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        addTearDown(bloc.close);

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: BlocProvider<ConnectionBloc>.value(
                value: bloc,
                child: const ConnectView(guiCommit: 'aaaaaaa1111'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('版本：GUI aaaaaaa ↔ Hub aaaaaaa'), findsOneWidget);
        expect(find.byKey(const Key('connect.versionMismatch')), findsNothing);
      },
    );

    testWidgets(
      'confirms saved connection profile deletion before removing locally',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.upsertProfile(
          const HubProfile(
            id: 'remote-lab',
            name: '团队测试机',
            mode: HubConnectionMode.remote,
            hubUrl: 'https://lab.example.com:7788',
            token: 'tok-lab',
          ),
        );
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          storage: storage,
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        addTearDown(bloc.close);

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: BlocProvider<ConnectionBloc>.value(
                value: bloc,
                child: const ConnectView(guiCommit: 'aaaaaaa1111'),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('connect.profile.remote-lab')),
          findsOneWidget,
        );

        // Cancel leaves saved profile intact.
        await tester.tap(
          find.byKey(const Key('connect.profile.delete.remote-lab')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.text('删除已保存连接「团队测试机」？'), findsOneWidget);
        expect(
          find.textContaining('https://lab.example.com:7788'),
          findsWidgets,
        );
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('connect.profile.remote-lab')),
          findsOneWidget,
        );
        expect(bloc.state.remoteProfiles.length, 1);

        // Confirm removes saved profile from state and local storage.
        await tester.tap(
          find.byKey(const Key('connect.profile.delete.remote-lab')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('connect.profile.remote-lab')),
          findsNothing,
        );
        expect(bloc.state.remoteProfiles, isEmpty);
        expect(storage.loadProfiles(), isEmpty);
      },
    );
  });

  group('LobeShellView Milestones G1-G5 & UX Improvements Suite', () {
    testWidgets(
      'covers Router-by-default, human-readable ticket titles, collapsed ended tickets, on-demand deep Inspector, Kanban Board with project filter, Fleet, Decisions, and Observability',
      (tester) async {
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        // Start on a Desktop viewport (1280x800).
        tester.view.physicalSize = const Size(1280, 800);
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

        // G1: Connect to Hub.
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.expandedLayout')), findsOneWidget);

        // UX #1: Defaults to talking to SuperAgent Router rather than a specific ticket.
        expect(find.byKey(const Key('shell.routerStage')), findsOneWidget);
        // Desktop 3-column layout: Left Sidebar shows Navigation + Projects (no tickets).
        // The Right Workspace Panel starts collapsed by default — open it for
        // the Tasks tab interactions below.
        expect(find.byKey(const Key('shell.rightInspector')), findsNothing);
        await tester.tap(
          find.byKey(const Key('shell.toggleRightInspectorButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.rightInspector')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.leftSidebar')),
            matching: find.byKey(const Key('shell.ticketTile.T-101')),
          ),
          findsNothing,
        );

        // UX #1: Send a message directly to the Router, which automatically routes and creates T-103.
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'build kanban board view',
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(fake.calls, contains('ask:build kanban board view'));
        // Still in Router stage, showing the routed ticket card.
        expect(find.byKey(const Key('shell.routerStage')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.routerOpenTicket.T-103')),
          findsOneWidget,
        );

        // UX #5: Switch to unified Work stage (Kanban mode), verify the 4 status columns,
        // human-readable ticket titles, and project filtering.
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);
        expect(find.text('Fix Claude cumulative token usage'), findsWidgets);
        expect(find.text('Add LobeHub GUI shell'), findsWidgets);
        expect(
          find.byKey(const Key('shell.board.column.working')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.column.person')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.column.ended')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.column.archived')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.board.column.ended')),
            matching: find.byKey(const Key('shell.board.card.T-100')),
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.board.card.T-101')), findsOneWidget);
        expect(find.byKey(const Key('shell.board.card.T-102')), findsOneWidget);

        // Archive T-100 via inline TicketInspectorPane and confirm it moves to Archived column.
        await tester.tap(find.byKey(const Key('shell.board.card.T-100')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.rightPanel.archiveTicket')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('archive:T-100'));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.rightDock.close.ticket')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.board.column.archived')),
            matching: find.byKey(const Key('shell.board.card.T-100')),
          ),
          findsOneWidget,
        );

        // Filter board by project `acme/app` via the shared top-bar project scope selector.
        expect(find.byKey(const Key('shell.board.scope.all')), findsNothing);
        await tester.tap(
          find.byKey(const Key('shell.header.projectScopeSelector')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.acme/app')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.board.card.T-101')), findsOneWidget);
        expect(find.byKey(const Key('shell.board.card.T-102')), findsNothing);

        // Reset project filter back to All.
        await tester.tap(
          find.byKey(const Key('shell.header.projectScopeSelector')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.all')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.board.card.T-102')), findsOneWidget);

        // Board header hides the redundant ← 返回对话 button (Left Sidebar already has 主会话).
        expect(find.byKey(const Key('shell.nav.workbench')), findsNothing);

        // Click card T-101 from the board -> opens unified 4-tab inline TicketInspectorPane while staying on BoardStage.
        await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);
        expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rightPanel.taskDetail')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspectorTab.tasks')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspectorTab.execution')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspectorTab.artifacts')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspectorTab.context')),
          findsNothing,
        );
        expect(find.byKey(const Key('shell.attentionCard')), findsOneWidget);

        // The original prompt and reply markdown show inside the ticket tab chat
        // (scroll up inside the narrower Right Dock viewport if needed).
        final promptFinder = find.text('Fix the cumulative usage accounting');
        await tester.scrollUntilVisible(
          promptFinder,
          200,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('shell.rightPanel.taskDetail')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(promptFinder, findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.ticketInspector')),
            matching: find.byType(GptMarkdown),
          ),
          findsWidgets,
        );
        // Inline execution tab -> diagnostics mode: Runs, Trace, Why, and Feedback + toast.
        await tester.tap(find.byKey(const Key('shell.inspectorTab.execution')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.execution.mode.diagnostics')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.execution.diagnostics.why')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.execution.run.2')), findsOneWidget);
        await tester.ensureVisible(
          find.byKey(const Key('shell.execution.trace.1')),
        );
        expect(
          find.byKey(const Key('shell.execution.trace.1')),
          findsOneWidget,
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.execution.feedback.correct')),
        );
        await tester.tap(
          find.byKey(const Key('shell.execution.feedback.correct')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('feedback:T-101:correct'));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.inspectorTab.tasks')));
        // Wait for the feedback confirmation toast (bottom-right overlay) to dismiss before tapping Right Dock composer.
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();

        // G2: Send a reply on T-101 inside Right Dock, and approve & close from Attention card.
        final inspectorField = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerField')),
        );
        final inspectorSend = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerSendButton')),
        );
        await tester.enterText(inspectorField, 'please add one more unit test');
        await tester.tap(inspectorSend);
        await tester.pumpAndSettle();
        expect(
          fake.calls,
          contains('reply:T-101:please add one more unit test'),
        );
        expect(find.text('please add one more unit test'), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.attentionApproveButton')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('close:T-101'));
        await tester.tap(find.byKey(const Key('shell.rightDock.close.ticket')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.closeRightInspectorButton')),
        );
        await tester.pumpAndSettle();

        // G4: Open Settings -> Roles and Local Executors are separated; retired v0.5 Fleet multi-node UI is hidden.
        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.fleet')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.fleetStage')), findsOneWidget);
        expect(find.byKey(const Key('shell.roles.section')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.fleet.localExecutors')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('shell.nav.executors')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.executorsStage')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.executors.section')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.executors.card.claude-high')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.fleet.enrollButton')), findsNothing);
        expect(find.byKey(const Key('shell.fleet.node.N-mac01')), findsNothing);
        expect(
          find.byKey(const Key('shell.fleet.cordon.N-mac01')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.fleet.approve.N-mac01.claude-high')),
          findsNothing,
        );

        // G5: Switch from Settings to promoted Memories (formerly Decisions) section and add a confirmed memory.
        layoutCubit.selectSection(NavSection.decisions);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.decisionsStage')), findsOneWidget);
        // The editor is on demand: the stage shows the list until the admin opens the dialog.
        expect(find.byKey(const Key('shell.memories.keyField')), findsNothing);
        await tester.tap(
          find.byKey(const Key('shell.memories.openEditorButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );
        await tester.enterText(
          find.byKey(const Key('shell.memories.keyField')),
          'style.breakpoints',
        );
        await tester.enterText(
          find.byKey(const Key('shell.memories.abstractField')),
          '桌面 >=1024px 四栏，移动端 <600px 单栏底部导航',
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.memories.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.memories.saveButton')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('memories/save:global:style.breakpoints'));
        // A successful save closes the dialog.
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsNothing,
        );

        // G5: Switch to Observability section and verify usage summary.
        await tester.tap(find.byKey(const Key('shell.nav.observability')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.observability.usageSummary')),
          findsOneWidget,
        );

        // Resize to Medium (800x800) and verify 3-pane layout with overlay inspector closed by default.
        tester.view.physicalSize = const Size(800, 800);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.mediumLayout')), findsOneWidget);
        expect(find.byKey(const Key('shell.rightInspector')), findsNothing);

        // Resize to Mobile (< 768px) and verify compact layout + bottom navigation bar.
        tester.view.physicalSize = const Size(430, 840);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.compactLayout')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.bottomNavigationBar')),
          findsOneWidget,
        );
        layoutCubit.selectSection(NavSection.workbench);
        await tester.pump(const Duration(seconds: 5));
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const Key('shell.openMobileDrawerButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 650));
        await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 650));
        // Compact mobile layout navigates to Work stage and opens ticket detail inline.
        layoutCubit.openWork(mode: 'kanban');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const Key('shell.board.card.T-102')));
        // Bounded pumps: T-102 is working, so its conversation shows a
        // shimmering working indicator that never settles.
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('shell.centerStage')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rightPanel.taskDetail')),
          findsOneWidget,
        );
      },
    );

    testWidgets('Right Dock ended tickets sort by updatedAt descending', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport(
        initialTickets: const [
          TicketSummary(
            id: 'T-older-ended',
            shortName: 'older-ended',
            title: 'Older ended ticket',
            scope: 'acme/app',
            phase: TicketPhase.ended,
            endedReason: 'ready',
            createdAt: 1000,
            updatedAt: 2000,
          ),
          TicketSummary(
            id: 'T-newer-ended',
            shortName: 'newer-ended',
            title: 'Newer ended ticket',
            scope: 'acme/app',
            phase: TicketPhase.ended,
            endedReason: 'ready',
            createdAt: 1500,
            updatedAt: 5000,
          ),
          TicketSummary(
            id: 'T-mid-ended',
            shortName: 'mid-ended',
            title: 'Mid ended ticket',
            scope: 'acme/app',
            phase: TicketPhase.ended,
            endedReason: 'ready',
            createdAt: 1200,
            updatedAt: 3000,
          ),
        ],
        initialInputs: const {},
        initialMessages: const {},
      );
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final layoutCubit = ShellLayoutCubit();

      tester.view.physicalSize = const Size(1280, 800);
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

      layoutCubit.openWork(mode: 'kanban');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.board.column.ended')), findsOneWidget);

      final endedCol = find.byKey(const Key('shell.board.column.ended'));
      final newerY = tester
          .getTopLeft(
            find.descendant(
              of: endedCol,
              matching: find.byKey(const Key('shell.board.card.T-newer-ended')),
            ),
          )
          .dy;
      final midY = tester
          .getTopLeft(
            find.descendant(
              of: endedCol,
              matching: find.byKey(const Key('shell.board.card.T-mid-ended')),
            ),
          )
          .dy;
      final olderY = tester
          .getTopLeft(
            find.descendant(
              of: endedCol,
              matching: find.byKey(const Key('shell.board.card.T-older-ended')),
            ),
          )
          .dy;

      expect(newerY, lessThan(midY));
      expect(midY, lessThan(olderY));
    });

    testWidgets(
      'a working ticket shows live run steps and a working indicator in the conversation',
      (tester) async {
        final fake = FakeTransport(
          initialActivity: {
            'T-102': const [
              TicketActivity(
                id: 1,
                assignmentId: 'A-1',
                kind: 'text',
                text: 'reading the diff',
                at: 3100,
              ),
              TicketActivity(
                id: 2,
                assignmentId: 'A-1',
                kind: 'tool',
                text: 'Bash',
                at: 3200,
              ),
              // An empty thinking step carries no information: it must not
              // take a row in the preview card.
              TicketActivity(
                id: 3,
                assignmentId: 'A-1',
                kind: 'thinking',
                text: '正在思考…',
                at: 3300,
              ),
            ],
          },
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 800);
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
        layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        // T-102 is in phase `working`: opening it in the inline TicketInspectorPane shows the
        // live progress preview card, and switching to `执行过程` shows full steps.
        final detail = tester
            .element(find.byType(MaterialApp))
            .read<TicketDetailBloc>();
        detail.add(const TicketPanelOpened('T-102'));
        layoutCubit.openInspector();
        // Bounded pumps: live steps and the working indicator shimmer, so
        // the frame schedule never settles. Pump an extra frame past the
        // 420ms Right Dock slide-in animation (the first pump after forward()
        // only establishes elapsed=0).
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 500));

        final liveProgress = find.byKey(
          const Key('shell.rightPanel.liveProgress.T-102'),
        );
        expect(liveProgress, findsOneWidget);
        expect(find.textContaining('reading the diff'), findsWidgets);
        expect(find.textContaining('Bash'), findsWidgets);
        expect(
          find.descendant(of: liveProgress, matching: find.text('思考')),
          findsNothing,
        );
        expect(
          find.descendant(of: liveProgress, matching: find.text('正在思考…')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('shell.inspectorTab.execution')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(find.byKey(const Key('shell.execution.step.1')), findsOneWidget);
        expect(find.byKey(const Key('shell.execution.step.2')), findsOneWidget);

        // The run finishes: the live preview card disappears.
        fake.currentTickets = fake.currentTickets.map((t) {
          if (t.id != 'T-102') return t;
          return TicketSummary(
            id: t.id,
            shortName: t.shortName,
            title: t.title,
            scope: t.scope,
            phase: TicketPhase.ended,
            follows: t.follows,
          );
        }).toList();
        detail.add(const TicketDetailPolled());
        await tester.pumpAndSettle();
        expect(find.byType(ShaderMask), findsNothing);
        // Settled: the whole run folds into one summary line; tap to replay.
        expect(
          find.byKey(const Key('shell.execution.settledSummary')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.execution.step.1')), findsNothing);
        expect(find.byKey(const Key('shell.execution.step.2')), findsNothing);
        await tester.tap(
          find.byKey(const Key('shell.execution.settledSummary')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.execution.step.1')), findsOneWidget);
        expect(find.byKey(const Key('shell.execution.step.2')), findsOneWidget);

        // Switch back to 对话 tab: ended ticket has no live progress card.
        await tester.tap(find.byKey(const Key('shell.inspectorTab.tasks')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightPanel.liveProgress.T-102')),
          findsNothing,
        );

        // Settled: the 对话 tab keeps one summary line; tapping replays steps.
        expect(
          find.byKey(const Key('shell.rightPanel.settledSummary.T-102')),
          findsOneWidget,
        );
        expect(find.text('运行了 1 个命令'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.rightPanel.settledSummary.T-102')),
        );
        await tester.pumpAndSettle();
        expect(find.text('reading the diff'), findsOneWidget);
        expect(find.text('Bash'), findsOneWidget);

        // An ended ticket (T-100) opens from the Work board with no live progress card.
        await tester.tap(find.byKey(const Key('shell.rightDock.close.ticket')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.card.T-100')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightPanel.liveProgress.T-100')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'a reply carries the summary of its own turn above it, not a whole-task footer',
      (tester) async {
        // Defaults give T-102 an ask at 2500 and a reply at 3000, so steps at
        // 2600–2800 belong to that reply and the step at 3100 to the open turn.
        final fake = FakeTransport(
          initialActivity: {
            'T-102': const [
              TicketActivity(
                id: 1,
                assignmentId: 'A-1',
                kind: 'text',
                text: 'reading the diff',
                at: 2600,
              ),
              TicketActivity(
                id: 2,
                assignmentId: 'A-1',
                kind: 'tool',
                text: 'Bash',
                at: 2700,
              ),
              TicketActivity(
                id: 3,
                assignmentId: 'A-1',
                kind: 'thinking',
                text: '正在思考…',
                at: 2800,
              ),
              TicketActivity(
                id: 4,
                assignmentId: 'A-1',
                kind: 'tool',
                text: 'Read',
                meta: ActivityMeta(tool: 'Read'),
                at: 3100,
              ),
            ],
          },
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 800);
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
        layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        final detail = tester
            .element(find.byType(MaterialApp))
            .read<TicketDetailBloc>();
        detail.add(const TicketPanelOpened('T-102'));
        layoutCubit.openInspector();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        // The run finishes so no live card competes with the turn summaries.
        fake.currentTickets = fake.currentTickets.map((t) {
          if (t.id != 'T-102') return t;
          return TicketSummary(
            id: t.id,
            shortName: t.shortName,
            title: t.title,
            scope: t.scope,
            phase: TicketPhase.ended,
            follows: t.follows,
          );
        }).toList();
        detail.add(const TicketDetailPolled());
        await tester.pumpAndSettle();

        // 输入 → 摘要 → 输出: the reply's own steps are summarized above it.
        const turnSummary = Key('shell.rightPanel.turnSummary.-2000003');
        expect(find.byKey(turnSummary), findsOneWidget);
        expect(find.text('运行了 1 个命令'), findsOneWidget);
        expect(
          tester.getTopLeft(find.byKey(turnSummary)).dy,
          lessThan(
            tester
                .getTopLeft(
                  find.byKey(
                    const Key('shell.rightPanel.conversation.-2000003'),
                  ),
                )
                .dy,
          ),
        );
        // An ask owns no steps, so it never gets a summary.
        expect(
          find.byKey(const Key('shell.rightPanel.turnSummary.-1000000')),
          findsNothing,
        );

        // Only the steps after the last reply stay at the bottom.
        expect(
          find.byKey(const Key('shell.rightPanel.settledSummary.T-102')),
          findsOneWidget,
        );
        expect(find.text('读取了 1 个文件'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rightPanel.openFullExecution.T-102')),
          findsOneWidget,
        );

        // Tapping the turn summary replays exactly that turn's steps, revealed
        // by the shared disclosure: mounted at once, still fading in mid-flight.
        await tester.tap(find.byKey(turnSummary));
        await tester.pump();
        final disclosure = find.ancestor(
          of: find.text('reading the diff'),
          matching: find.byType(AnimatedDisclosure),
        );
        expect(disclosure, findsOneWidget);
        final start = tester.getRect(disclosure);
        await tester.pump(const Duration(milliseconds: 60));
        final mid = tester.getRect(disclosure);
        final fade = tester.widget<Opacity>(
          find.descendant(of: disclosure, matching: find.byType(Opacity)).first,
        );
        expect(fade.opacity, greaterThan(0.0));
        expect(fade.opacity, lessThan(1.0));
        await tester.pumpAndSettle();
        final open = tester.getRect(disclosure);
        // 向下展开: the top edge stays put (within 1px subpixel rounding)
        // while the bottom edge grows.
        expect(mid.top, closeTo(start.top, 0.5));
        expect(open.top, closeTo(start.top, 1.0));
        expect(mid.height, greaterThan(start.height));
        expect(open.height, greaterThan(mid.height));
        expect(find.text('reading the diff'), findsOneWidget);
        expect(find.text('Bash'), findsOneWidget);
        expect(find.text('思考'), findsNothing);

        // Tapping again folds the replay back away.
        await tester.tap(find.byKey(turnSummary));
        await tester.pumpAndSettle();
        expect(find.text('reading the diff'), findsNothing);
      },
    );

    testWidgets(
      'the router card shows the worker result with satisfy & follow-up actions',
      (tester) async {
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 800);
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

        // Ask the Router: it dispatches T-103 and stays in Router mode.
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'build kanban board view',
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        // The working card animates a spinner, so pumpAndSettle would wait
        // forever — pump enough frames for the async ask flow instead.
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(fake.calls, contains('ask:build kanban board view'));
        expect(
          find.byKey(const Key('shell.routerOpenTicket.T-103')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.routerCloseTicket.T-103')),
          findsOneWidget,
        );

        // No reply actions yet — the ticket is still working and has no result.
        expect(
          find.byKey(const Key('shell.routerSatisfied.T-103')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.routerFollowUp.T-103')),
          findsNothing,
        );

        // The worker finishes: its reply lands on the ticket thread and the
        // ticket settles waiting on the person. The activity poll carries
        // the result onto the Router card without a manual refresh.
        fake.ticketMessages['T-103'] = [
          ...fake.ticketMessages['T-103']!,
          const TicketMessage(id: 11, body: 'Done: board shipped.', at: 6000),
        ];
        fake.currentTickets = fake.currentTickets.map((t) {
          if (t.id != 'T-103') return t;
          return TicketSummary(
            id: t.id,
            shortName: t.shortName,
            title: t.title,
            scope: t.scope,
            phase: TicketPhase.personReview,
            follows: t.follows,
          );
        }).toList();
        final session = tester
            .element(find.byType(MaterialApp))
            .read<MainSessionBloc>();
        session.add(const MainSessionPolled());
        await tester.pumpAndSettle();
        expect(
          session.state.routerHistory
              .firstWhere((e) => e.ticketId == 'T-103')
              .replyPreview,
          'Done: board shipped.',
        );

        // The router card now shows the delivered result with the single
        // top-right close action & Telegram quote-reply action, without a
        // duplicate bottom satisfy button or inline phase badge.
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerStage')),
            matching: find.text('待验收'),
          ),
          findsNothing,
        );
        final reqId = session.state.routerHistory.single.requestId;
        expect(
          find.byKey(const Key('shell.routerCloseTicket.T-103')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.routerSatisfied.T-103')),
          findsNothing,
        );
        expect(find.byKey(Key('shell.routerReply.$reqId')), findsOneWidget);

        // Clicking Reply selects the agent reply into the bottom composer's
        // Telegram reply preview bar (defaulting to same-ticket continue) and
        // focuses the main composer input.
        await tester.tap(find.byKey(Key('shell.routerReply.$reqId')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerCard')),
            matching: find.byKey(const Key('shell.composerReplyBar')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('同工单继续'),
          ),
          findsOneWidget,
        );
        final mainField = tester.widget<SaTextField>(
          find.byKey(const Key('shell.composerField')),
        );
        expect(mainField.focusNode?.hasFocus, isTrue);
        expect(mainField.bare, isTrue);
        final composerContainer = tester.widget<AnimatedContainer>(
          find
              .descendant(
                of: find.byKey(const Key('shell.composerField')),
                matching: find.byType(AnimatedContainer),
              )
              .first,
        );
        expect(composerContainer.decoration, isNull);

        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'also add a card for it',
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('reply:T-103:also add a card for it'));
        expect(
          fake.calls.where((c) => c.startsWith('ask:')).length,
          1, // only the original ask
        );
        expect(find.byKey(const Key('shell.composerReplyBar')), findsNothing);

        // Selecting Reply again and clicking Cancel clears the reply target.
        await tester.tap(find.byKey(Key('shell.routerReply.$reqId')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerCard')),
            matching: find.byKey(const Key('shell.composerReplyBar')),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.composerReplyCancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.composerReplyBar')), findsNothing);

        // Clicking 结束 after a reply lands closes the ticket with a
        // `satisfied` reason; once ended, the session card leaves the Router
        // main stage.
        await tester.tap(
          find.byKey(const Key('shell.routerCloseTicket.T-103')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('close:T-103'));
        expect(
          fake.currentTickets.firstWhere((t) => t.id == 'T-103').endedReason,
          'satisfied',
        );
        expect(
          find.byKey(const Key('shell.routerOpenTicket.T-103')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.routerSatisfied.T-103')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.routerCloseTicket.T-103')),
          findsNothing,
        );
        expect(find.byKey(Key('shell.routerReply.$reqId')), findsNothing);

        // A later poll on the ended ticket keeps the delivered result in
        // history — the "was closed" service notice never replaces it.
        fake.ticketMessages['T-103'] = [
          ...fake.ticketMessages['T-103']!,
          const TicketMessage(
            id: 12,
            body: 'T-103 was closed by alice: satisfied',
            at: 7000,
          ),
        ];
        session.add(const MainSessionPolled());
        await tester.pumpAndSettle();
        expect(
          session.state.routerHistory
              .firstWhere((e) => e.ticketId == 'T-103')
              .replyPreview,
          'Done: board shipped.',
        );
      },
    );

    testWidgets('router cards survive a restart and re-resolve their ticket', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport();
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final layoutCubit = ShellLayoutCubit();

      tester.view.physicalSize = const Size(1280, 800);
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

      await tester.enterText(
        find.byKey(const Key('shell.composerField')),
        'collect weather',
      );
      await tester.tap(find.byKey(const Key('shell.composerSendButton')));
      // Bounded pumps: the working card's spinner never settles.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final session = tester
          .element(find.byType(MaterialApp))
          .read<MainSessionBloc>();
      session.add(const MainSessionPolled());
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(session.state.routerHistory.single.ticketId, 'T-103');
      expect(
        find.byKey(const Key('shell.routerOpenTicket.T-103')),
        findsOneWidget,
      );

      // Restart: disconnect and reconnect over the same storage — the
      // router conversation is restored and the still-working card
      // reappears on the stage.
      bloc.add(const ConnectionDisconnected());
      await tester.pumpAndSettle();
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'alice-token',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(session.state.routerHistory, hasLength(1));
      expect(session.state.routerHistory.single.text, 'collect weather');
      expect(session.state.routerHistory.single.ticketId, 'T-103');
      expect(
        find.byKey(const Key('shell.routerOpenTicket.T-103')),
        findsOneWidget,
      );
      // Still working — no actions yet.
      expect(
        find.byKey(const Key('shell.routerSatisfied.T-103')),
        findsNothing,
      );

      // The worker finished while the app was closed: the first poll
      // after reconnect brings the result and the actions back.
      fake.ticketMessages['T-103'] = [
        ...fake.ticketMessages['T-103']!,
        const TicketMessage(id: 11, body: 'Done: board shipped.', at: 6000),
      ];
      fake.currentTickets = fake.currentTickets.map((t) {
        if (t.id != 'T-103') return t;
        return TicketSummary(
          id: t.id,
          shortName: t.shortName,
          title: t.title,
          scope: t.scope,
          phase: TicketPhase.personReview,
          follows: t.follows,
        );
      }).toList();
      session.add(const MainSessionPolled());
      await tester.pumpAndSettle();
      expect(
        session.state.routerHistory.single.replyPreview,
        'Done: board shipped.',
      );
      expect(find.text('Done: board shipped.'), findsOneWidget);
      expect(
        find.byKey(const Key('shell.routerCloseTicket.T-103')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.routerSatisfied.T-103')),
        findsNothing,
      );

      // The restored card is re-persisted with the resolved preview.
      final restored = storage.loadRouterHistory('http://127.0.0.1:7788');
      expect(restored.single.replyPreview, 'Done: board shipped.');
    });

    testWidgets(
      'heartbeat shows an offline banner when the Hub stops answering and clears it after recovery',
      (tester) async {
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          healthCheckInterval: const Duration(seconds: 5),
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 800);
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

        expect(find.byKey(const Key('shell.hubStatusDot')), findsOneWidget);
        expect(find.byKey(const Key('shell.hubOfflineBanner')), findsNothing);

        // The Hub goes away (e.g. local `serve` stopped): the next heartbeat
        // probe marks the connection unreachable.
        fake.statusError = const SuperAgentApiException(503, 'network error');
        await tester.pump(const Duration(seconds: 5));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.hubOfflineBanner')), findsOneWidget);
        expect(find.byKey(const Key('shell.hubRetryButton')), findsOneWidget);

        // Manual retry while the Hub is still down keeps the banner.
        await tester.tap(find.byKey(const Key('shell.hubRetryButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.hubOfflineBanner')), findsOneWidget);

        // The Hub comes back: the retry probe clears the banner and refreshes.
        fake.statusError = null;
        await tester.tap(find.byKey(const Key('shell.hubRetryButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.hubOfflineBanner')), findsNothing);
        // tickets() ran once at connect and once again after recovery.
        expect(
          fake.calls.where((c) => c == 'tickets').length,
          greaterThanOrEqualTo(2),
        );

        // Disconnecting stops the periodic health timer (no pending timers
        // may outlive the test body).
        bloc.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'G7: renders main-session instruct stream, role bubbles, ticket role badges, and configured roles',
      (tester) async {
        final fake = FakeTransport(
          initialConversation: const [
            ConversationItemView(
              id: 1,
              speaker: 'person',
              author: 'alice',
              source: 'gui',
              text: 'Fix cumulative token tracking',
              at: 1000,
            ),
            ConversationItemView(
              id: 2,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              ticketId: 'T-101',
              status: 'ready',
              text: 'Fixed token tracking in Claude parser.',
              at: 1100,
              originMeta: ConversationOriginMeta(
                sourceKind: 'role',
                ticketId: 'T-101',
                role: 'coder',
                answersTo: ConversationReplyRef(
                  id: 1,
                  author: 'alice',
                  preview: 'Fix cumulative token tracking',
                ),
              ),
            ),
            ConversationItemView(
              id: 3,
              speaker: 'role',
              author: 'reviewer',
              role: 'reviewer',
              ticketId: 'T-101',
              status: 'ready',
              verdict: 'approve',
              text: 'Approved: unit tests cover both paths.',
              at: 1200,
            ),
            ConversationItemView(
              id: 4,
              speaker: 'router',
              author: 'router',
              ticketId: 'T-101',
              text: '已修复 token 统计并通过 reviewer 审查，请验收。',
              at: 1300,
            ),
            ConversationItemView(
              id: 7,
              speaker: 'router',
              author: 'router',
              text: '无角色认领的通用问题已由默认角色直接回复。',
              at: 1400,
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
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
        layoutCubit.openInspector();
        await tester.pumpAndSettle();

        // Main stage renders unified conversation bubbles.
        expect(find.byKey(const Key('shell.conversation.1')), findsOneWidget);
        // Local GUI user bubbles omit the redundant source avatar — external
        // channel bubbles (cli/github/…) still carry a compact source header.
        expect(find.byKey(const Key('shell.personAvatar.gui')), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.1')),
            matching: find.byType(PersonSourceAvatar),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.1')),
            matching: find.byKey(const Key('shell.conversation.reaction.1')),
          ),
          findsOneWidget,
        );
        final bubble1Rect = tester.getRect(
          find.byKey(const Key('shell.conversation.1')),
        );
        final reaction1Rect = tester.getRect(
          find.byKey(const Key('shell.conversation.reaction.1')),
        );
        expect(reaction1Rect.top, greaterThanOrEqualTo(bubble1Rect.top));
        expect(reaction1Rect.bottom, lessThanOrEqualTo(bubble1Rect.bottom));
        expect(find.text('🫡 coder'), findsOneWidget);
        expect(find.textContaining('已接单'), findsNothing);
        expect(find.byKey(const Key('shell.roleBubble.2')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.conversation.quote.2')),
          findsOneWidget,
        );
        final leftBubbleRect = tester.getRect(
          find.byKey(const Key('shell.conversation.2')),
        );
        final leftQuoteRect = tester.getRect(
          find.byKey(const Key('shell.conversation.quote.2')),
        );
        expect(
          (leftBubbleRect.width - leftQuoteRect.width).abs(),
          lessThanOrEqualTo(34),
        );
        // Clicking the quote jumps to and briefly highlights the original prompt
        // without changing its rendered height.
        final conv1SizeBefore = tester.getSize(
          find.byKey(const Key('shell.conversation.1')),
        );
        await tester.tap(find.byKey(const Key('shell.conversation.quote.2')));
        await tester.pump(const Duration(milliseconds: 300));
        final conv1Highlighted = tester.widget<AnimatedContainer>(
          find.byKey(const Key('shell.conversation.1')),
        );
        expect(
          ((conv1Highlighted.foregroundDecoration as BoxDecoration).border
                  as Border)
              .top
              .color
              .a,
          greaterThan(0.5),
        );
        expect(
          tester.getSize(find.byKey(const Key('shell.conversation.1'))).height,
          conv1SizeBefore.height,
        );
        await tester.pump(const Duration(milliseconds: 1300));
        final conv1Settled = tester.widget<AnimatedContainer>(
          find.byKey(const Key('shell.conversation.1')),
        );
        expect(
          ((conv1Settled.foregroundDecoration as BoxDecoration).border
                  as Border)
              .top
              .color
              .a,
          0.0,
        );
        expect(find.byKey(const Key('shell.roleBubble.3')), findsOneWidget);
        // When a role owns the ticket, the duplicate Router echo is suppressed;
        // Router/default role speaks only when no custom role claimed it.
        expect(find.byKey(const Key('shell.conversation.4')), findsNothing);
        expect(find.byKey(const Key('shell.conversation.7')), findsOneWidget);
        expect(find.text('审核通过'), findsOneWidget);
        expect(find.text('approve'), findsNothing);
        expect(find.text('ready'), findsNothing);
        // Ticket IDs belong in the diagnostic Inspector, not the main stage or sidebar.
        expect(find.textContaining('T-101'), findsNothing);
        expect(find.textContaining('T-102'), findsNothing);

        // Work stage ticket card displays the assigned role avatar badge.
        layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();
        final card101 = find.byKey(const Key('shell.board.card.T-101'));
        expect(card101, findsOneWidget);
        final roleAvatar = tester.widget<RoleAvatar>(
          find.descendant(of: card101, matching: find.byType(RoleAvatar)),
        );
        expect(roleAvatar.roleName, 'coder');
        layoutCubit.selectSection(NavSection.workbench);
        await tester.pumpAndSettle();

        // Sending an instruction from the main stage invokes `instruct` without
        // duplicating the prompt into both a RouterHistoryCard and a separate
        // person bubble, and live polling still appends role bubbles.
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'audit auth edge cases',
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(fake.calls, contains('instruct:audit auth edge cases'));
        expect(find.byKey(const Key('shell.conversation.5')), findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerStage')),
            matching: find.text('audit auth edge cases'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('T-103'), findsNothing);
        final session = tester
            .element(find.byType(MaterialApp))
            .read<MainSessionBloc>();
        final askReqId = session.state.routerHistory.last.requestId;
        expect(
          find.byKey(Key('shell.routerReaction.$askReqId')),
          findsOneWidget,
        );
        expect(find.byKey(Key('shell.routerQuote.$askReqId')), findsOneWidget);

        fake.currentConversation = [
          ...fake.currentConversation,
          const ConversationItemView(
            id: 9,
            speaker: 'role',
            author: 'coder',
            role: 'coder',
            ticketId: 'T-103',
            status: 'waiting',
            text: 'Need decision on token TTL.',
            at: 5000,
          ),
        ];
        session.add(const MainSessionPolled());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const Key('shell.roleBubble.9')), findsOneWidget);
        expect(find.text('Need decision on token TTL.'), findsOneWidget);

        // Multi-turn follow-up on T-103: Turn 1 keeps its own reply on the
        // card while Turn 2 prompt + reply render chronologically below it.
        fake.ticketMessages['T-103'] = [
          ...?fake.ticketMessages['T-103'],
          const TicketMessage(
            id: 11,
            body: 'Updated token TTL to 15m.',
            at: 5200,
          ),
        ];
        fake.currentConversation = [
          ...fake.currentConversation,
          const ConversationItemView(
            id: 10,
            speaker: 'person',
            author: 'alice',
            text: 'Use 15m TTL please',
            at: 5100,
          ),
          const ConversationItemView(
            id: 11,
            speaker: 'role',
            author: 'coder',
            role: 'coder',
            ticketId: 'T-103',
            status: 'ready',
            text: 'Updated token TTL to 15m.',
            at: 5200,
            originMeta: ConversationOriginMeta(
              sourceKind: 'role',
              ticketId: 'T-103',
              role: 'coder',
              answersTo: ConversationReplyRef(
                id: 10,
                author: 'alice',
                preview: 'Use 15m TTL please',
              ),
            ),
          ),
        ];
        session.add(const MainSessionPolled());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.descendant(
            of: find.byKey(Key('shell.routerHistory.$askReqId')),
            matching: find.text('Need decision on token TTL.'),
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.conversation.10')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.10')),
            matching: find.byKey(const Key('shell.conversation.reaction.10')),
          ),
          findsOneWidget,
        );
        final bubble10Rect = tester.getRect(
          find.byKey(const Key('shell.conversation.10')),
        );
        final reaction10Rect = tester.getRect(
          find.byKey(const Key('shell.conversation.reaction.10')),
        );
        expect(reaction10Rect.top, greaterThanOrEqualTo(bubble10Rect.top));
        expect(reaction10Rect.bottom, lessThanOrEqualTo(bubble10Rect.bottom));
        expect(find.byKey(const Key('shell.conversation.11')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.conversation.quote.11')),
          findsOneWidget,
        );
        expect(
          tester
              .getBottomLeft(find.byKey(Key('shell.routerHistory.$askReqId')))
              .dy,
          lessThanOrEqualTo(
            tester
                .getTopLeft(find.byKey(const Key('shell.conversation.10')))
                .dy,
          ),
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.conversation.quote.11')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const Key('shell.conversation.quote.11')));
        await tester.pump(const Duration(milliseconds: 300));
        final conv10Highlighted = tester.widget<AnimatedContainer>(
          find.byKey(const Key('shell.conversation.10')),
        );
        expect(
          ((conv10Highlighted.foregroundDecoration as BoxDecoration).border
                  as Border)
              .top
              .color
              .a,
          greaterThan(0.5),
        );
        await tester.pump(const Duration(milliseconds: 1300));

        // Jumping to T-101 from a conversation card opens the inline ticket inspector.
        await tester.scrollUntilVisible(
          find.byKey(const Key('shell.conversation.openTicket.2')),
          200,
          scrollable: find.descendant(
            of: find.byKey(const Key('shell.routerStage')),
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(
          find.byKey(const Key('shell.conversation.openTicket.2')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          find.byKey(const Key('shell.rightPanel.taskDetail')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.rightPanel.taskMeta')),
            matching: find.text('acme/app'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('person/review'), findsNothing);
        await tester.scrollUntilVisible(
          find.byKey(const Key('shell.rightPanel.conversation.2')),
          120,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('shell.rightPanel.taskDetail')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.conversation.2')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.conversation.3')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.closeRightInspectorButton')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));

        // Roles tab (under nav.fleet) shows configured roles from roles.yaml at the top,
        // without duplicating an extra Roles entry card inside the ticket list pane
        // or redundant new-ticket / refresh icon buttons in the sidebar header.
        expect(find.byKey(const Key('shell.rolesEntryTile')), findsNothing);
        expect(find.byKey(const Key('shell.newTicketButton')), findsNothing);
        expect(find.byKey(const Key('shell.refreshButton')), findsNothing);
        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.fleet')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.roles.section')), findsOneWidget);
        expect(find.byKey(const Key('shell.roles.card.coder')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.roles.card.reviewer')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'admin can create, edit, and delete roles directly from the GUI',
      (tester) async {
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        // Can jump straight to role config via Settings -> Fleet.
        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.fleet')));
        await tester.pumpAndSettle();

        // Create a new role via the modal editor dialog.
        await tester.tap(find.byKey(const Key('shell.roles.openEditorButton')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.roles.editorDialog')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.roles.editorCard')), findsOneWidget);
        // Pure-Chinese form: no English labels, no data-safety-level field,
        // workers/collab/maxRework use dropdowns, and scheduling model lives
        // behind the collapsible advanced toggle.
        expect(find.text('Provider Name'), findsNothing);
        expect(find.text('Provider Kind'), findsNothing);
        expect(find.text('Model ID'), findsNothing);
        expect(find.textContaining('Workers'), findsNothing);
        expect(find.text('数据安全级别'), findsNothing);
        expect(
          find.byKey(const Key('shell.roles.providerKindSelect')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.roles.providerNameSelect')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.roles.modelIdSelect')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.roles.workersSelect')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.roles.advancedToggle')),
          findsOneWidget,
        );

        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.advancedToggle')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.advancedToggle')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.roles.providerNameSelect')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.roles.modelIdSelect')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.roles.thinkingSelect')),
          findsOneWidget,
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.thinkingSelect')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.thinkingSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('高 (high)').last);
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('shell.roles.nameField')),
          'researcher',
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.avatarPreset.🔍')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.avatarPreset.🔍')));
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.collabSelect')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.collabSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('委派协同（拆分任务分配）').last);
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.maxReworkSelect')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.maxReworkSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('最多 2 次').last);
        await tester.pumpAndSettle();

        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.promptField')),
        );
        await tester.enterText(
          find.byKey(const Key('shell.roles.promptField')),
          'Investigate questions and summarize clearly.',
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.saveButton')));
        await tester.pumpAndSettle();

        expect(fake.calls, contains('roles/save:researcher'));
        final savedResearcher = fake.currentRoles.firstWhere(
          (r) => r.name == 'researcher',
        );
        expect(savedResearcher.avatar, '🔍');
        expect(savedResearcher.collaboration, 'delegate');
        expect(savedResearcher.maxRework, 2);
        expect(savedResearcher.thinkingLevel, 'high');
        expect(savedResearcher.workers, isNotEmpty);
        await tester.scrollUntilVisible(
          find.byKey(const Key('shell.roles.card.researcher')),
          200,
          scrollable: find
              .descendant(
                of: find.byKey(const Key('shell.fleetStage')),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        expect(
          find.byKey(const Key('shell.roles.card.researcher')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.roles.card.researcher')),
            matching: find.text('🔍'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.roles.card.researcher')),
            matching: find.text('委派协同'),
          ),
          findsOneWidget,
        );

        // Edit the created role (both collaboration mode and avatar).
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.edit.researcher')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.edit.researcher')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.avatarField')),
        );
        await tester.enterText(
          find.byKey(const Key('shell.roles.avatarField')),
          '🦊',
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.collabSelect')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.collabSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('独立完成（直接交付结果）').last);
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.saveButton')));
        await tester.pumpAndSettle();
        expect(
          fake.currentRoles
              .firstWhere((r) => r.name == 'researcher')
              .collaboration,
          'solo',
        );
        expect(
          fake.currentRoles.firstWhere((r) => r.name == 'researcher').avatar,
          '🦊',
        );

        // Delete the role from GUI (confirms high-risk action via dialog).
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.delete.researcher')),
        );
        await tester.tap(
          find.byKey(const Key('shell.roles.delete.researcher')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('roles/delete:researcher'));
        expect(
          find.byKey(const Key('shell.roles.card.researcher')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'admin can create, edit, and delete local executors independently from roles',
      (tester) async {
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.executors')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.executorsStage')), findsOneWidget);

        // Open executor editor dialog and validate empty ID error.
        await tester.tap(
          find.byKey(const Key('shell.executors.openEditorButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.executors.editorDialog')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.executors.editorCard')),
          findsOneWidget,
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.executors.saveButton')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.executors.formError')),
          findsOneWidget,
        );

        // Create a new local executor with model and inspect advanced fields.
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.idField')),
        );
        await tester.enterText(
          find.byKey(const Key('shell.executors.idField')),
          'claude-opus',
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.modelSelect')),
        );
        await tester.tap(find.byKey(const Key('shell.executors.modelSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('opus').last);
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.effortSelect')),
        );
        await tester.tap(find.byKey(const Key('shell.executors.effortSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('高 (high)').last);
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.advancedToggle')),
        );
        await tester.tap(
          find.byKey(const Key('shell.executors.advancedToggle')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.executors.providerNameField')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.executors.providerKindSelect')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.executors.capabilitiesField')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.executors.binField')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.executors.argsField')),
          findsOneWidget,
        );

        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.executors.saveButton')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('profiles/save:claude-opus'));
        expect(
          fake.currentProfiles.firstWhere((p) => p.id == 'claude-opus').effort,
          'high',
        );
        expect(
          find.byKey(const Key('shell.executors.card.claude-opus')),
          findsOneWidget,
        );

        // Newly created executor is immediately available in the Roles editor.
        await tester.tap(find.byKey(const Key('shell.nav.fleet')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.roles.openEditorButton')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.workersSelect')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('shell.roles.workersSelect')),
            matching: find.byType(GestureDetector),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('claude-opus（claude_code）'), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.roles.cancelButton')));
        await tester.pumpAndSettle();

        // Return to Executors: edit with unsaved-cancel confirmation, then rename.
        await tester.tap(find.byKey(const Key('shell.nav.executors')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.edit.claude-opus')),
        );
        await tester.tap(
          find.byKey(const Key('shell.executors.edit.claude-opus')),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.modelSelect')),
        );
        await tester.tap(find.byKey(const Key('shell.executors.modelSelect')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('手动输入其他模型…').last);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.executors.customModelField')),
          'custom/coder-2.1',
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.cancelButton')),
        );
        await tester.tap(find.byKey(const Key('shell.executors.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.executors.editorCard')),
          findsNothing,
        );

        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.edit.claude-opus')),
        );
        await tester.tap(
          find.byKey(const Key('shell.executors.edit.claude-opus')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.executors.idField')),
          'claude-main',
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.executors.saveButton')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('profiles/save:claude-main'));
        expect(
          find.byKey(const Key('shell.executors.card.claude-main')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.executors.card.claude-opus')),
          findsNothing,
        );

        // Delete the renamed executor.
        await tester.ensureVisible(
          find.byKey(const Key('shell.executors.delete.claude-main')),
        );
        await tester.tap(
          find.byKey(const Key('shell.executors.delete.claude-main')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('profiles/delete:claude-main'));
        expect(
          find.byKey(const Key('shell.executors.card.claude-main')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'admin can view and hot-switch main session model in Settings -> Main Session',
      (tester) async {
        final fake =
            FakeTransport(
                initialMainSessionModel: const MainSessionModelView(
                  provider: 'local-gateway',
                  modelId: 'claude-sonnet-5-5',
                ),
              )
              ..currentModelCatalog = const ModelCatalogView(
                providers: [
                  ModelCatalogProviderView(
                    id: 'local-gateway',
                    models: [
                      ModelCatalogEntryView(id: 'claude-sonnet-5-5'),
                      ModelCatalogEntryView(id: 'gemini-3-pro'),
                    ],
                  ),
                  ModelCatalogProviderView(
                    id: 'anthropic',
                    models: [ModelCatalogEntryView(id: 'claude-opus-5-5')],
                  ),
                ],
                defaultProvider: 'local-gateway',
                defaultModelId: 'claude-sonnet-5-5',
              );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.mainSession')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.mainSessionStage')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.mainSession.currentModel')),
          findsOneWidget,
        );

        // Select another model and thinking level from the catalog and save.
        await tester.tap(
          find.byKey(const Key('shell.mainSession.modelSelect')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('gemini-3-pro').last);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.mainSession.thinkingSelect')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('中 (medium)').last);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.mainSession.saveButton')));
        await tester.pumpAndSettle();
        expect(
          fake.calls,
          contains('main-session/save:local-gateway/gemini-3-pro'),
        );
        expect(
          fake.currentMainSessionModel,
          const MainSessionModelView(
            provider: 'local-gateway',
            modelId: 'gemini-3-pro',
            thinkingLevel: 'medium',
          ),
        );
      },
    );

    testWidgets(
      'prunes stale routerHistory cards on connect when the Hub database was reset',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveRouterHistory('http://127.0.0.1:8787', const [
          RouterChatEntry(
            requestId: 'stale-req-1',
            triggerId: 'cli:ask:stale-req-1',
            text: 'old weather query',
            disposition: 'queued',
            ticketId: 'T-999',
            replyPreview: 'old weather forecast',
          ),
        ]);

        final resetHub = FakeTransport(
          initialTickets: const [],
          initialMessages: const {},
          initialInputs: const {},
          initialConversation: const [],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => resetHub,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 800);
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
            hubUrl: 'http://127.0.0.1:8787',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();
        layoutCubit.openInspector();
        await tester.pumpAndSettle();

        final session = tester
            .element(find.byType(MaterialApp))
            .read<MainSessionBloc>();
        expect(session.state.routerHistory, isEmpty);
        expect(storage.loadRouterHistory('http://127.0.0.1:8787'), isEmpty);
        expect(find.text('old weather query'), findsNothing);
        expect(find.text('old weather forecast'), findsNothing);
      },
    );

    testWidgets(
      'pairs concurrent interleaved asks and follow-ups without cross-quoting',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveRouterHistory('http://127.0.0.1:7788', const [
          RouterChatEntry(
            requestId: 'req-201',
            triggerId: 'gui:instruct:req-201',
            text: 'Compare GPT-6.2',
            disposition: 'queued',
            ticketId: 'T-201',
          ),
          RouterChatEntry(
            requestId: 'req-202',
            triggerId: 'gui:instruct:req-202',
            text: 'Best route to Beijing',
            disposition: 'queued',
            ticketId: 'T-202',
          ),
        ]);

        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-201',
              shortName: 't-201',
              title: 'Compare GPT-6.2',
              role: 'coder',
              phase: TicketPhase.personReview,
            ),
            TicketSummary(
              id: 'T-202',
              shortName: 't-202',
              title: 'Best route to Beijing',
              role: 'coder',
              phase: TicketPhase.personReview,
            ),
          ],
          initialInputs: {},
          initialMessages: {},
          initialConversation: const [
            ConversationItemView(
              id: 1,
              speaker: 'person',
              author: 'alice',
              text: 'Compare GPT-6.2',
              at: 1000,
            ),
            ConversationItemView(
              id: 2,
              speaker: 'person',
              author: 'alice',
              text: 'Best route to Beijing',
              at: 1100,
            ),
            ConversationItemView(
              id: 3,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              ticketId: 'T-202',
              status: 'ready',
              text: 'Take high-speed rail to Beijing.',
              at: 1200,
            ),
            ConversationItemView(
              id: 4,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              ticketId: 'T-201',
              status: 'ready',
              text: 'GPT-6.2 overview summary.',
              at: 1300,
            ),
            ConversationItemView(
              id: 5,
              speaker: 'person',
              author: 'alice',
              text: 'How about Gemini 4?',
              at: 1400,
            ),
            ConversationItemView(
              id: 6,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              ticketId: 'T-201',
              status: 'ready',
              text: 'GPT-6.2 vs Gemini 4 comparison.',
              at: 1500,
              originMeta: ConversationOriginMeta(
                sourceKind: 'role',
                ticketId: 'T-201',
                role: 'coder',
                answersTo: ConversationReplyRef(
                  id: 5,
                  author: 'alice',
                  preview: 'How about Gemini 4?',
                ),
              ),
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerHistory.req-201')),
            matching: find.text('GPT-6.2 overview summary.'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerHistory.req-201')),
            matching: find.text('Take high-speed rail to Beijing.'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerHistory.req-202')),
            matching: find.text('Take high-speed rail to Beijing.'),
          ),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.conversation.5')), findsOneWidget);
        expect(find.byKey(const Key('shell.conversation.6')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.conversation.quote.6')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.quote.6')),
            matching: find.textContaining('How about Gemini 4?'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.quote.6')),
            matching: find.textContaining('Best route to Beijing'),
          ),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Telegram-style quote reply supports hybrid same-ticket/fork routing and linked-list quotes',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-201',
              shortName: 't-201',
              title: 'Active research',
              scope: 'acme/gui',
              role: 'assistant',
              phase: TicketPhase.personReview,
            ),
            TicketSummary(
              id: 'T-202',
              shortName: 't-202',
              title: 'Ended research',
              scope: 'acme/gui',
              role: 'assistant',
              phase: TicketPhase.ended,
              endedReason: 'satisfied',
            ),
          ],
          initialInputs: {},
          initialMessages: {},
          initialConversation: const [
            ConversationItemView(
              id: 1,
              speaker: 'person',
              author: 'alice',
              text: 'Check Gemini 4 pricing',
              at: 1000,
              ticketId: 'T-201',
            ),
            ConversationItemView(
              id: 2,
              speaker: 'role',
              author: 'assistant',
              role: 'assistant',
              text: 'Gemini 4 Carbon is \$4/\$20.',
              at: 2000,
              ticketId: 'T-201',
              replyToId: 1,
            ),
            ConversationItemView(
              id: 3,
              speaker: 'person',
              author: 'alice',
              text: 'Check old ended topic',
              at: 3000,
              ticketId: 'T-202',
            ),
            ConversationItemView(
              id: 4,
              speaker: 'role',
              author: 'assistant',
              role: 'assistant',
              text: 'Old ended answer.',
              at: 4000,
              ticketId: 'T-202',
              replyToId: 3,
            ),
          ],
        );

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        // Quoting an active ticket's latest turn (#2) defaults to same-ticket
        // continue, and can be toggled to Fork.
        await tester.tap(find.byKey(const Key('shell.conversation.reply.2')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.composerReplyBar')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('同工单继续'),
          ),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.composerReplyModeToggle')),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('新建任务'),
          ),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'Compare with GPT-6.2 instead',
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));

        expect(bloc.state.errorMessage, isNull);
        expect(
          fake.calls,
          contains('instruct-meta:fork:2:Compare with GPT-6.2 instead'),
        );
        expect(find.byKey(const Key('shell.composerReplyBar')), findsNothing);

        // User entry created by instruct(replyToId: 2) renders as a
        // _RouterHistoryCard containing the Telegram quote referencing #2.
        final session = tester
            .element(find.byType(MaterialApp))
            .read<MainSessionBloc>();
        final board = tester
            .element(find.byType(MaterialApp))
            .read<TicketBoardCubit>();
        expect(session.state.routerHistory, isNotEmpty);
        final forkReqId = session.state.routerHistory.last.requestId;
        expect(
          find.byKey(Key('shell.routerUserQuote.$forkReqId')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(Key('shell.routerUserQuote.$forkReqId')),
            matching: find.textContaining('Gemini 4 Carbon'),
          ),
          findsOneWidget,
        );

        // Quoting the active ticket's latest turn (#2) without toggling sends
        // a same-ticket reply with replyToId: 2.
        await tester.ensureVisible(
          find.byKey(const Key('shell.conversation.reply.2')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.byKey(const Key('shell.conversation.reply.2')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('同工单继续'),
          ),
          findsOneWidget,
        );
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'And what about Haiku pricing?',
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          fake.calls,
          contains('reply:T-201:And what about Haiku pricing?'),
        );
        expect(fake.calls, contains('reply-to:T-201:2'));

        // Quoting an ended ticket's latest reply (#4) defaults to reopening
        // and continuing on the original ticket, while allowing Fork toggle.
        await tester.ensureVisible(
          find.byKey(const Key('shell.conversation.reply.4')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.byKey(const Key('shell.conversation.reply.4')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const Key('shell.composerReplyBar')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('重开并继续'),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.composerReplyModeToggle')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('新建任务'),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.composerReplyModeToggle')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('重开并继续'),
          ),
          findsOneWidget,
        );
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'Please recheck Windows edge case',
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          fake.calls,
          contains('reopen:T-202:Please recheck Windows edge case'),
        );
        expect(fake.calls, contains('reply-to:T-202:4'));
        expect(
          fake.calls,
          isNot(
            contains('instruct-meta:fork:4:Please recheck Windows edge case'),
          ),
        );
        expect(
          board.state.tickets.firstWhere((t) => t.id == 'T-202').phase,
          TicketPhase.working,
        );
        expect(find.byKey(const Key('shell.composerReplyBar')), findsNothing);

        expect(fake.currentConversation.length, greaterThanOrEqualTo(5));
        expect(session.state.routerHistory.last.replyToId, 2);
      },
    );

    testWidgets(
      'replying to an ended ticket reopens it by default, allows explicit fork toggle, and clears reply target on ticket switch',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveRouterHistory('http://127.0.0.1:7788', const [
          RouterChatEntry(
            requestId: 'req-ended-hist-1',
            triggerId: 'gui:instruct:req-ended-hist-1',
            text: 'First turn ask',
            disposition: 'queued',
            ticketId: 'T-210',
          ),
        ]);
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-210',
              shortName: 't-210',
              title: 'Multi-turn ended',
              scope: 'acme/gui',
              role: 'coder',
              phase: TicketPhase.ended,
              endedReason: 'satisfied',
            ),
            TicketSummary(
              id: 'T-211',
              shortName: 't-211',
              title: 'Other active ticket',
              scope: 'acme/gui',
              role: 'coder',
              phase: TicketPhase.personReview,
            ),
          ],
          initialInputs: {},
          initialMessages: {},
          initialConversation: const [
            ConversationItemView(
              id: 1,
              speaker: 'person',
              author: 'alice',
              text: 'First turn ask',
              at: 1000,
            ),
            ConversationItemView(
              id: 2,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              text: 'First turn answer',
              at: 2000,
              ticketId: 'T-210',
              replyToId: 1,
            ),
            ConversationItemView(
              id: 3,
              speaker: 'person',
              author: 'alice',
              text: 'Second turn follow-up',
              at: 3000,
              ticketId: 'T-210',
              replyToId: 2,
            ),
            ConversationItemView(
              id: 4,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              text: 'Second turn answer',
              at: 4000,
              ticketId: 'T-210',
              replyToId: 3,
            ),
          ],
        );

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        // Quoting superseded Turn 1 user bubble (#1, without direct ticketId)
        // resolves T-210 from ended routerHistory, defaults to Fork, and can
        // toggle to 重开并继续.
        await tester.ensureVisible(
          find.byKey(const Key('shell.conversation.reply.1')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.conversation.reply.1')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('新建任务'),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.composerReplyModeToggle')),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('重开并继续'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.composerReplyCancel')));
        await tester.pumpAndSettle();

        // Quoting superseded Turn 1 role bubble (#2) defaults to Fork.
        await tester.ensureVisible(
          find.byKey(const Key('shell.conversation.reply.2')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.conversation.reply.2')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('新建任务'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.composerReplyCancel')));
        await tester.pumpAndSettle();

        // Quoting latest turn (#4) of ended T-210 defaults to 重开并继续, and
        // explicit toggle to Fork sends instruct(fork: true).
        await tester.ensureVisible(
          find.byKey(const Key('shell.conversation.reply.4')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.conversation.reply.4')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('重开并继续'),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.composerReplyModeToggle')),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerReplyModeToggle')),
            matching: find.text('新建任务'),
          ),
          findsOneWidget,
        );
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'Start fresh topic from old answer',
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          fake.calls,
          contains('instruct-meta:fork:4:Start fresh topic from old answer'),
        );
        expect(
          fake.calls,
          isNot(contains('reopen:T-210:Start fresh topic from old answer')),
        );

        // Selecting #4 as a reply target in Router view and then switching to
        // ticket T-211 clears the stale reply target so sending in T-211
        // targets T-211 rather than reopening T-210.
        await tester.ensureVisible(
          find.byKey(const Key('shell.conversation.reply.4')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.byKey(const Key('shell.conversation.reply.4')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const Key('shell.composerReplyBar')), findsOneWidget);

        layoutCubit.openWork(mode: 'kanban');
        tester
            .element(find.byType(MaterialApp))
            .read<TicketDetailBloc>()
            .add(const TicketPanelOpened('T-211'));
        layoutCubit.openInspector();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        final panelField = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerField')),
        );
        final panelSend = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerSendButton')),
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.rightPanel.taskDetail')),
            matching: find.byKey(const Key('shell.composerReplyBar')),
          ),
          findsNothing,
        );

        await tester.enterText(panelField, 'Follow up inside T-211');
        await tester.tap(panelSend);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(fake.calls, contains('reply:T-211:Follow up inside T-211'));
        expect(
          fake.calls,
          isNot(contains('reopen:T-210:Follow up inside T-211')),
        );
      },
    );

    testWidgets(
      'configured role avatars render distinctly across chat bubbles, reaction pills, and router cards',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveRouterHistory('http://127.0.0.1:7788', const [
          RouterChatEntry(
            requestId: 'req-avatar-1',
            triggerId: 'gui:instruct:req-avatar-1',
            text: 'Ship the parser fix',
            disposition: 'queued',
            ticketId: 'T-301',
          ),
        ]);
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-301',
              shortName: 't-301',
              title: 'Ship parser fix',
              scope: 'acme/gui',
              role: 'coder',
              phase: TicketPhase.personReview,
            ),
            TicketSummary(
              id: 'T-302',
              shortName: 't-302',
              title: 'Security audit',
              scope: 'acme/gui',
              role: 'reviewer',
              phase: TicketPhase.personReview,
            ),
          ],
          initialInputs: {},
          initialMessages: {},
          initialConversation: const [
            ConversationItemView(
              id: 1,
              speaker: 'person',
              author: 'alice',
              text: 'Ship the parser fix',
              at: 1000,
              ticketId: 'T-301',
            ),
            ConversationItemView(
              id: 2,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              ticketId: 'T-301',
              status: 'ready',
              text: 'Parser fix ready for review.',
              at: 2000,
            ),
            ConversationItemView(
              id: 3,
              speaker: 'person',
              author: 'alice',
              text: 'Audit auth module',
              at: 3000,
              ticketId: 'T-302',
            ),
            ConversationItemView(
              id: 4,
              speaker: 'role',
              author: 'reviewer',
              role: 'reviewer',
              ticketId: 'T-302',
              status: 'ready',
              verdict: 'approve',
              text: 'No security findings.',
              at: 4000,
            ),
          ],
        );
        fake.currentRoles = const [
          RoleView(
            name: 'coder',
            avatar: '🦊',
            prompt: 'Write code.',
            providerKind: 'approved_saas',
            providerName: 'anthropic',
            modelId: 'claude-opus-5-5',
            workers: ['claude-high'],
            collaboration: 'review',
          ),
          RoleView(
            name: 'reviewer',
            avatar: '🛡️',
            prompt: 'Review carefully.',
            providerKind: 'approved_saas',
            providerName: 'openai',
            modelId: 'gpt-5.5',
            workers: ['claude-high'],
            collaboration: 'solo',
          ),
        ];

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        // Router history card reaction & response header both show coder's 🦊.
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerReaction.req-avatar-1')),
            matching: find.text('🦊 coder'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.roleBubble.2')),
            matching: find.text('🦊'),
          ),
          findsOneWidget,
        );

        // Standalone conversation bubbles for reviewer show 🛡️.
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.reaction.3')),
            matching: find.text('🛡️ reviewer'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.roleBubble.4')),
            matching: find.text('🛡️'),
          ),
          findsOneWidget,
        );
        // Send times appear on both router-card bubbles and conversation bubbles.
        expect(
          find.byKey(const Key('shell.routerUserTime.req-avatar-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.routerReplyTime.req-avatar-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.conversation.time.3')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.conversation.time.4')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'preserves scroll position across tab/ticket switches and scrolls to bottom after sending',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final initialConversation = [
          for (var i = 1; i <= 18; i++)
            ConversationItemView(
              id: i,
              speaker: i.isOdd ? 'person' : 'router',
              author: i.isOdd ? 'alice' : 'router',
              text:
                  'Conversation turn #$i — detailed context line\nSecond line of turn $i for reliable scroll height.',
              at: 1000 * i,
            ),
        ];
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-101',
              shortName: 't-101',
              title: 'Long ticket discussion',
              scope: 'acme/gui',
              phase: TicketPhase.personReview,
            ),
            TicketSummary(
              id: 'T-102',
              shortName: 't-102',
              title: 'Short second ticket',
              scope: 'acme/gui',
              phase: TicketPhase.personReview,
            ),
          ],
          initialInputs: {
            'T-101': [
              for (var i = 1; i <= 10; i++)
                TicketInput(
                  id: 'in-$i',
                  author: 'alice',
                  source: 'cli',
                  text:
                      'Ticket T-101 prompt #$i\nExtra details for height calculation.',
                  at: 100 * i,
                ),
            ],
            'T-102': [
              for (var i = 1; i <= 8; i++)
                TicketInput(
                  id: 'in-20$i',
                  author: 'alice',
                  source: 'cli',
                  text:
                      'Prompt #$i for T-102\nExtra context line for T-102 height.',
                  at: 100 * i,
                ),
            ],
          },
          initialMessages: {
            'T-101': [
              for (var i = 1; i <= 10; i++)
                TicketMessage(
                  id: i,
                  body:
                      'Agent reply #$i for T-101\nSupporting analysis line $i.',
                  at: 100 * i + 50,
                ),
            ],
            'T-102': [
              for (var i = 1; i <= 8; i++)
                TicketMessage(
                  id: 200 + i,
                  body: 'Working reply #$i for T-102\nDetails line $i.',
                  at: 100 * i + 50,
                ),
            ],
          },
          initialConversation: initialConversation,
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        ScrollPosition routerScrollPos() {
          final scrollableFinder = find.descendant(
            of: find.byKey(const Key('shell.routerStage')),
            matching: find.byType(Scrollable),
          );
          return tester.state<ScrollableState>(scrollableFinder.first).position;
        }

        ScrollPosition ticketScrollPos() {
          final scrollableFinder = find.descendant(
            of: find.byKey(const Key('shell.rightPanel.conclusiveChat')),
            matching: find.byType(Scrollable),
          );
          return tester.state<ScrollableState>(scrollableFinder.first).position;
        }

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

        // 1. Router opens at bottom by default and preserves scroll across tab switches.
        expect(routerScrollPos().maxScrollExtent, greaterThan(300));
        expect(
          routerScrollPos().pixels,
          closeTo(routerScrollPos().minScrollExtent, 1.0),
        );
        await tester.drag(
          find.byKey(const Key('shell.routerStage')),
          const Offset(0, 400),
        );
        await tester.pumpAndSettle();
        final savedRouterOffset = routerScrollPos().pixels;
        expect(
          savedRouterOffset,
          greaterThan(routerScrollPos().minScrollExtent + 100),
        );

        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.column.working')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.column.archived')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
        await tester.pumpAndSettle();
        expect(routerScrollPos().pixels, closeTo(savedRouterOffset, 1.0));

        // 2. Router send auto-scrolls back to bottom even when at top.
        final routerTop = routerScrollPos().maxScrollExtent;
        routerScrollPos().jumpTo(routerTop);
        await tester.pumpAndSettle();
        expect(routerScrollPos().pixels, closeTo(routerTop, 1.0));

        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'Auto-scroll router check',
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerStage')),
            matching: find.text('Auto-scroll router check'),
          ),
          findsOneWidget,
        );
        expect(
          routerScrollPos().pixels,
          closeTo(routerScrollPos().minScrollExtent, 1.0),
        );

        // 3. Ticket opens at bottom by default inside Work inline TicketInspectorPane, preserves scroll across tabs, and keeps per-ticket offsets.
        layoutCubit.openWork(mode: 'kanban');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(ticketScrollPos().maxScrollExtent, greaterThan(100));
        expect(
          ticketScrollPos().pixels,
          closeTo(ticketScrollPos().minScrollExtent, 1.0),
        );

        await tester.drag(
          find.byKey(const Key('shell.rightPanel.conclusiveChat')),
          const Offset(0, 400),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        final savedTicketOffset = ticketScrollPos().pixels;
        expect(
          savedTicketOffset,
          greaterThan(ticketScrollPos().minScrollExtent + 80),
        );

        await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(ticketScrollPos().pixels, closeTo(savedTicketOffset, 1.0));

        // 4. Ticket reply send inside Right Panel auto-scrolls to bottom.
        final ticketTop = ticketScrollPos().maxScrollExtent;
        ticketScrollPos().jumpTo(ticketTop);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(ticketScrollPos().pixels, closeTo(ticketTop, 1.0));

        final panelField = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerField')),
        );
        final panelSend = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerSendButton')),
        );
        await tester.enterText(panelField, 'Follow-up auto-scroll check');
        await tester.pump();
        await tester.tap(panelSend);
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }
        expect(fake.calls, contains('reply:T-101:Follow-up auto-scroll check'));
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.rightPanel.conclusiveChat')),
            matching: find.text('Follow-up auto-scroll check'),
          ),
          findsOneWidget,
        );
        expect(
          ticketScrollPos().pixels,
          closeTo(ticketScrollPos().minScrollExtent, 1.0),
        );
      },
    );

    testWidgets(
      'admin can create, edit, start chat from, and delete local and git projects',
      (tester) async {
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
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

        // Jump to Projects stage via bottom Settings entry.
        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.projects.section')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.projects.emptyCard')),
          findsOneWidget,
        );

        // Create a local directory project assigned to coder.
        await tester.tap(
          find.byKey(const Key('shell.projects.openEditorButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.projects.editorDialog')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.projects.editorCard')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('shell.projects.nameField')),
          'backend',
        );
        await tester.enterText(
          find.byKey(const Key('shell.projects.pathField')),
          '/Users/alice/projects/backend',
        );
        await tester.tap(
          find.byKey(const Key('shell.projects.ownerRoleSelect')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('coder').last);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.projects.descriptionField')),
          'Core API service',
        );
        await tester.tap(find.byKey(const Key('shell.projects.saveButton')));
        await tester.pumpAndSettle();

        expect(fake.calls, contains('projects/save:backend'));
        expect(
          fake.currentProjects.firstWhere((p) => p.name == 'backend').isolation,
          'worktree',
        );
        expect(
          find.byKey(const Key('shell.projects.card.backend')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.projects.isolationBadge.backend')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.projects.owner.backend')),
            matching: find.textContaining('coder'),
          ),
          findsOneWidget,
        );

        // Create a remote git project.
        await tester.tap(
          find.byKey(const Key('shell.projects.openEditorButton')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.projects.nameField')),
          'web-ui',
        );
        expect(
          find.byKey(const Key('shell.projects.kindSelect')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.projects.kind.git')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.projects.gitUrlField')),
          'https://github.com/acme/web-ui.git',
        );
        await tester.enterText(
          find.byKey(const Key('shell.projects.branchField')),
          'main',
        );
        await tester.tap(find.byKey(const Key('shell.projects.saveButton')));
        await tester.pumpAndSettle();

        expect(fake.calls, contains('projects/save:web-ui'));
        final savedGit = fake.currentProjects.firstWhere(
          (p) => p.name == 'web-ui',
        );
        expect(savedGit.kind, 'git');
        expect(savedGit.gitUrl, 'https://github.com/acme/web-ui.git');
        expect(savedGit.branch, 'main');

        // Edit backend project description and switch isolation mode to direct.
        await tester.tap(find.byKey(const Key('shell.projects.edit.backend')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.projects.isolationSelect')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.projects.isolation.direct')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.projects.descriptionField')),
          'Updated backend API',
        );
        await tester.tap(find.byKey(const Key('shell.projects.saveButton')));
        await tester.pumpAndSettle();
        final updatedBackend = fake.currentProjects.firstWhere(
          (p) => p.name == 'backend',
        );
        expect(updatedBackend.description, 'Updated backend API');
        expect(updatedBackend.isolation, 'direct');

        // Tap 去对话 -> navigates back to Router workbench and prefills '@backend '.
        await tester.tap(find.byKey(const Key('shell.projects.chat.backend')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.routerStage')), findsOneWidget);
        expect(find.textContaining('@backend '), findsOneWidget);

        // Go back to Settings -> projects and delete web-ui (confirms via dialog).
        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.projects')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.projects.delete.web-ui')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('projects/delete:web-ui'));
        expect(
          find.byKey(const Key('shell.projects.card.web-ui')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'composer @ autocomplete filters projects, supports keyboard/tap selection and Esc, and ignores emails',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'api-core',
              kind: 'local',
              path: '/tmp/api-core',
              ownerRole: 'coder',
              description: 'Backend REST API',
            ),
            ProjectView(
              name: 'app-mobile',
              kind: 'git',
              gitUrl: 'https://github.com/acme/app-mobile.git',
              ownerRole: 'reviewer',
              description: 'Flutter mobile client',
            ),
            ProjectView(
              name: 'docs',
              kind: 'local',
              path: '/tmp/docs',
              description: 'Architecture docs',
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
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

        final composer = find.byKey(const Key('shell.composerField'));

        // Email address does NOT trigger autocomplete popup.
        await tester.enterText(composer, 'email alice@example.com');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsNothing,
        );

        // Typing '@' opens popup with all projects.
        await tester.enterText(composer, '@');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.api-core')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.app-mobile')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.docs')),
          findsOneWidget,
        );

        // Typing '@ap' narrows options.
        await tester.enterText(composer, '@ap');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionOption.api-core')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.app-mobile')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.docs')),
          findsNothing,
        );

        // ArrowDown moves selection to app-mobile, Enter inserts '@app-mobile '.
        await tester.tap(composer);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsNothing,
        );
        expect(find.text('@app-mobile '), findsOneWidget);
        // Should NOT have sent the message prematurely on autocomplete Enter.
        expect(
          fake.calls.where((c) => c.startsWith('instruct:')).isEmpty,
          isTrue,
        );

        // Typing another '@' and pressing Tab completes first candidate.
        await tester.enterText(composer, '看看 @doc');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(find.text('看看 @docs '), findsOneWidget);
        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsNothing,
        );

        // Clicking an option also inserts '@api-core '.
        await tester.enterText(composer, '检查 @api');
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.composer.mentionOption.api-core')),
        );
        await tester.pumpAndSettle();
        expect(find.text('检查 @api-core '), findsOneWidget);
        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsNothing,
        );

        // Pressing Esc dismisses popup and allows normal submit.
        await tester.enterText(composer, '聊聊 @ap');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(fake.calls, contains('instruct:聊聊 @ap'));
      },
    );

    testWidgets(
      'Hub directory picker modal browses, filters, toggles hidden dirs, updates project name on re-pick, and keeps manual name for same path',
      (tester) async {
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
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

        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.projects.openEditorButton')),
        );
        await tester.pumpAndSettle();

        // Ensure Hub dialog path is exercised even if the host is macOS/Windows/Linux.
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        try {
          await tester.tap(
            find.byKey(const Key('shell.projects.pickDirButton')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.dirPicker.currentPath')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('shell.dirPicker.entry..config')),
            findsNothing,
          );

          // Toggle hidden directories on.
          await tester.tap(
            find.byKey(const Key('shell.dirPicker.toggleHidden')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.dirPicker.entry..config')),
            findsOneWidget,
          );

          // Navigate into Documents -> projects, filter to superagent, and select it.
          await tester.tap(
            find.byKey(const Key('shell.dirPicker.entry.Documents')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('shell.dirPicker.entry.projects')),
          );
          await tester.pumpAndSettle();
          await tester.enterText(
            find.byKey(const Key('shell.dirPicker.filterField')),
            'super',
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.dirPicker.entry.web-app')),
            findsNothing,
          );
          await tester.tap(
            find.byKey(const Key('shell.dirPicker.select.superagent')),
          );
          await tester.pumpAndSettle();

          expect(
            find.descendant(
              of: find.byKey(const Key('shell.projects.pathField')),
              matching: find.text('/Users/alice/Documents/projects/superagent'),
            ),
            findsOneWidget,
          );
          // Empty project name auto-fills from directory basename.
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.projects.nameField')),
              matching: find.text('superagent'),
            ),
            findsOneWidget,
          );

          // Selecting a different directory automatically updates project name.
          await tester.enterText(
            find.byKey(const Key('shell.projects.nameField')),
            'custom-portal',
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('shell.projects.pickDirButton')),
          );
          await tester.pumpAndSettle();
          // initialPath (/Users/alice/Documents/projects/superagent) has parent /projects; step up and pick web-app.
          await tester.tap(find.byKey(const Key('shell.dirPicker.upButton')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('shell.dirPicker.select.web-app')),
          );
          await tester.pumpAndSettle();

          expect(
            find.descendant(
              of: find.byKey(const Key('shell.projects.pathField')),
              matching: find.text('/Users/alice/Documents/projects/web-app'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.projects.nameField')),
              matching: find.text('web-app'),
            ),
            findsOneWidget,
          );

          // Re-picking the exact same directory preserves a non-empty manual name.
          await tester.enterText(
            find.byKey(const Key('shell.projects.nameField')),
            'custom-portal',
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('shell.projects.pickDirButton')),
          );
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('shell.dirPicker.confirmButton')),
          );
          await tester.pumpAndSettle();

          expect(
            find.descendant(
              of: find.byKey(const Key('shell.projects.pathField')),
              matching: find.text('/Users/alice/Documents/projects/web-app'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.projects.nameField')),
              matching: find.text('custom-portal'),
            ),
            findsOneWidget,
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'macOS native directory picker fills path, respects cancel without fallback, and falls back when plugin is missing',
      (tester) async {
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;

        String mode = 'pick';
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          NativeDirectoryPicker.channel,
          (call) async {
            expect(call.method, 'pickDirectory');
            if (mode == 'pick') {
              return '/Users/alice/Documents/projects/superagent';
            }
            if (mode == 'cancel') return null;
            throw MissingPluginException('not built');
          },
        );
        addTearDown(() {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            NativeDirectoryPicker.channel,
            null,
          );
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        try {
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

          await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
          await tester.pumpAndSettle();
          await tester.tap(
            find.byKey(const Key('shell.projects.openEditorButton')),
          );
          await tester.pumpAndSettle();

          // 1. Native NSOpenPanel selection populates path and auto-fills name.
          await tester.tap(
            find.byKey(const Key('shell.projects.pickDirButton')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.dirPicker.currentPath')),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.projects.pathField')),
              matching: find.text('/Users/alice/Documents/projects/superagent'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.projects.nameField')),
              matching: find.text('superagent'),
            ),
            findsOneWidget,
          );

          // 2. Native cancel leaves path intact and does NOT open Hub fallback dialog.
          mode = 'cancel';
          await tester.tap(
            find.byKey(const Key('shell.projects.pickDirButton')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.dirPicker.currentPath')),
            findsNothing,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.projects.pathField')),
              matching: find.text('/Users/alice/Documents/projects/superagent'),
            ),
            findsOneWidget,
          );

          // 3. MissingPluginException falls back seamlessly to Hub directory picker modal.
          mode = 'missing';
          await tester.tap(
            find.byKey(const Key('shell.projects.pickDirButton')),
          );
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.dirPicker.currentPath')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('shell.dirPicker.cancelButton')),
          );
          await tester.pumpAndSettle();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'main session echoes live worker progress (status, tool calls, interim text) and collapses cleanly once finished',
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

        tester.view.physicalSize = const Size(1280, 1000);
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

        // 1. Submit an ask; before any worker step arrives, the reply bubble
        // echoes the live queued status inside the card instead of blank space.
        final session = tester
            .element(find.byType(MaterialApp))
            .read<MainSessionBloc>();
        final board = tester
            .element(find.byType(MaterialApp))
            .read<TicketBoardCubit>();
        session.add(
          const MainSessionAskSubmitted(
            text: 'Optimize toggleLeftSidebarButton tabbar animation',
            requestId: 'req-prog-1',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(
          find.byKey(
            const Key('shell.routerProgress.status.router:req-prog-1'),
          ),
          findsOneWidget,
        );
        expect(find.text('正在排队等待执行…'), findsOneWidget);

        // 2. Worker starts running and streams 5 steps (interim text + tools).
        fake.currentTickets = [
          for (final t in fake.currentTickets)
            t.id == 'T-103'
                ? TicketSummary(
                    id: t.id,
                    shortName: t.shortName,
                    title: 'TabBar animation polish',
                    scope: t.scope,
                    role: t.role,
                    phase: TicketPhase.working,
                  )
                : t,
        ];
        fake.ticketActivity['T-103'] = const [
          TicketActivity(
            id: 1,
            assignmentId: 'A-103',
            kind: 'text',
            text: 'Inspecting sidebar toggle and TabBar layout',
            at: 4100,
          ),
          TicketActivity(
            id: 2,
            assignmentId: 'A-103',
            kind: 'tool',
            text: 'Read',
            at: 4150,
          ),
          TicketActivity(
            id: 3,
            assignmentId: 'A-103',
            kind: 'tool',
            text: 'Grep',
            at: 4200,
          ),
          TicketActivity(
            id: 4,
            assignmentId: 'A-103',
            kind: 'text',
            text: 'Patching AnimatedSize curve for TabBar transition',
            at: 4250,
          ),
          TicketActivity(
            id: 5,
            assignmentId: 'A-103',
            kind: 'tool',
            text: 'Bash',
            at: 4300,
          ),
        ];

        session.add(const MainSessionPolled());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(board.state.activities['T-103']?.length, 5);
        // Live: Main Session stays terse — one status line, no per-step
        // narration and nothing folded behind a second toggle.
        expect(
          find.byKey(
            const Key('shell.routerProgress.status.router:req-prog-1'),
          ),
          findsOneWidget,
        );
        expect(find.text('正在处理 · 已调用 3 个工具'), findsOneWidget);
        for (final id in [1, 2, 3, 4, 5]) {
          expect(
            find.byKey(Key('shell.routerProgress.step.$id')),
            findsNothing,
          );
        }
        expect(find.text('调用工具 Read'), findsNothing);
        expect(find.text('调用工具 Bash'), findsNothing);
        expect(
          find.text('Patching AnimatedSize curve for TabBar transition'),
          findsNothing,
        );
        expect(find.text('已隐藏前 3 步 · 展开全部（共 5 步）'), findsNothing);

        // Shimmer highlights the status line itself.
        expect(
          find.descendant(
            of: find.byKey(
              const Key('shell.routerProgress.status.router:req-prog-1'),
            ),
            matching: find.byType(ShaderMask),
          ),
          findsOneWidget,
        );

        // Incremental poll appends only new steps without duplicates.
        fake.ticketActivity['T-103'] = [
          ...fake.ticketActivity['T-103']!,
          const TicketActivity(
            id: 6,
            assignmentId: 'A-103',
            kind: 'text',
            text: 'All widget tests passing.',
            at: 4350,
          ),
        ];
        session.add(const MainSessionPolled());
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(board.state.activities['T-103']?.length, 6);
        expect(
          find.byKey(const Key('shell.routerProgress.step.6')),
          findsNothing,
        );
        expect(find.text('正在处理 · 已调用 3 个工具'), findsOneWidget);

        // 3. Worker writes one trailing step, ends the ticket, and delivers its
        // final role reply in the same poll window: the ended transition still
        // catches the trailing step before freezing the card.
        fake.ticketActivity['T-103'] = [
          ...fake.ticketActivity['T-103']!,
          const TicketActivity(
            id: 7,
            assignmentId: 'A-103',
            kind: 'text',
            text: 'Final diff verified.',
            at: 4450,
          ),
        ];
        fake.currentTickets = [
          for (final t in fake.currentTickets)
            t.id == 'T-103'
                ? TicketSummary(
                    id: t.id,
                    shortName: t.shortName,
                    title: 'TabBar animation polish',
                    scope: t.scope,
                    role: t.role,
                    phase: TicketPhase.ended,
                    endedReason: 'ready',
                  )
                : t,
        ];
        fake.ticketMessages['T-103'] = [
          ...?fake.ticketMessages['T-103'],
          const TicketMessage(
            id: 20,
            body: 'TabBar transition animation is now smooth.',
            at: 4500,
          ),
        ];
        fake.currentConversation = [
          ...fake.currentConversation,
          const ConversationItemView(
            id: 99,
            speaker: 'role',
            author: 'coder',
            role: 'coder',
            ticketId: 'T-103',
            status: 'ready',
            text: 'TabBar transition animation is now smooth.',
            at: 4500,
          ),
        ];

        session.add(const MainSessionPolled());
        await tester.pumpAndSettle();

        expect(find.text('已调用 3 个工具 · 点击查看过程'), findsOneWidget);
        expect(
          find.text('TabBar transition animation is now smooth.'),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.routerProgress.step.7')),
          findsNothing,
        );
        expect(find.byType(ShaderMask), findsNothing);

        // Tapping the folded summary on the transitioned ended conversation bubble
        // expands all 7 steps (including trailing #7) statically.
        await tester.tap(
          find.byKey(const Key('shell.routerProgress.toggle.conv:99')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.routerProgress.step.1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.routerProgress.step.7')),
          findsOneWidget,
        );
        expect(find.byType(ShaderMask), findsNothing);

        // Once settled & final activity caught up, subsequent polls stop hitting updates for this ended card.
        fake.calls.clear();
        session.add(const MainSessionPolled());
        await tester.pumpAndSettle();
        expect(fake.calls.where((c) => c.startsWith('updates:')), isEmpty);
      },
    );

    testWidgets(
      'main session echoes live Turn 2 follow-up progress beneath the new user bubble without re-activating Turn 1',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveRouterHistory('http://127.0.0.1:7788', const [
          RouterChatEntry(
            requestId: 'req-mt-1',
            triggerId: 'gui:instruct:req-mt-1',
            text: 'Compare GPT-6.2',
            disposition: 'accepted',
            ticketId: 'T-201',
            replyPreview: 'GPT-6.2 overview summary.',
            at: 1000,
          ),
        ]);
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-201',
              shortName: 't-201',
              title: 'Model comparison',
              role: 'coder',
              phase: TicketPhase.working,
            ),
          ],
          initialInputs: const {
            'T-201': [
              TicketInput(
                id: 'trigger:gui:instruct:req-mt-1',
                author: 'alice',
                source: 'gui',
                text: 'Compare GPT-6.2',
                at: 1000,
              ),
            ],
          },
          initialMessages: const {},
          initialActivity: const {
            'T-201': [
              TicketActivity(
                id: 1,
                assignmentId: 'A-1',
                kind: 'tool',
                text: 'Read',
                at: 1500,
              ),
              TicketActivity(
                id: 2,
                assignmentId: 'A-2',
                kind: 'text',
                text: 'Checking Gemini 4 benchmarks',
                at: 3100,
              ),
              TicketActivity(
                id: 3,
                assignmentId: 'A-2',
                kind: 'tool',
                text: 'WebSearch',
                at: 3200,
              ),
            ],
          },
          initialConversation: const [
            ConversationItemView(
              id: 1,
              speaker: 'person',
              author: 'alice',
              text: 'Compare GPT-6.2',
              ticketId: 'T-201',
              at: 1000,
            ),
            ConversationItemView(
              id: 2,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              ticketId: 'T-201',
              status: 'ready',
              text: 'GPT-6.2 overview summary.',
              at: 2000,
            ),
            ConversationItemView(
              id: 3,
              speaker: 'person',
              author: 'alice',
              text: 'Also compare Gemini 4',
              ticketId: 'T-201',
              at: 3000,
              replyToId: 2,
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Turn 1's card stays settled with its 1 step folded.
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerHistory.req-mt-1')),
            matching: find.text('已调用 1 个工具 · 点击查看过程'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerHistory.req-mt-1')),
            matching: find.byType(ShaderMask),
          ),
          findsNothing,
        );

        // Turn 2 renders a live working reply card quoting #3 with Turn 2's
        // progress as one status line — Turn 1's steps never leak back in.
        final workingReply = find.byKey(
          const Key('shell.conversation.workingReply.3'),
        );
        expect(workingReply, findsOneWidget);
        expect(
          find.descendant(
            of: workingReply,
            matching: find.text('正在处理 · 已调用 1 个工具'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: workingReply,
            matching: find.text('Checking Gemini 4 benchmarks'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: workingReply,
            matching: find.text('调用工具 WebSearch'),
          ),
          findsNothing,
        );
        expect(
          find.descendant(of: workingReply, matching: find.text('调用工具 Read')),
          findsNothing,
        );

        // Once Turn 2 delivers its role reply, the live card is replaced by the
        // completed role bubble with Turn 2's 2 steps folded statically.
        fake.currentTickets = const [
          TicketSummary(
            id: 'T-201',
            shortName: 't-201',
            title: 'Model comparison',
            role: 'coder',
            phase: TicketPhase.personReview,
          ),
        ];
        fake.currentConversation = [
          ...fake.currentConversation,
          const ConversationItemView(
            id: 4,
            speaker: 'role',
            author: 'coder',
            role: 'coder',
            ticketId: 'T-201',
            status: 'ready',
            text: 'Gemini 4 benchmark comparison ready.',
            at: 3500,
          ),
        ];

        tester
            .element(find.byType(MaterialApp))
            .read<MainSessionBloc>()
            .add(const MainSessionPolled());
        await tester.pumpAndSettle();

        expect(workingReply, findsNothing);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.4')),
            matching: find.text('已调用 1 个工具 · 点击查看过程'),
          ),
          findsOneWidget,
        );
        expect(
          find.text('Gemini 4 benchmark comparison ready.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'task close button rides the latest turn of a multi-turn ticket, not the first card',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveRouterHistory('http://127.0.0.1:7788', const [
          RouterChatEntry(
            requestId: 'req-close-1',
            triggerId: 'gui:instruct:req-close-1',
            text: 'Compare GPT-6.2',
            disposition: 'accepted',
            ticketId: 'T-201',
            replyPreview: 'GPT-6.2 overview summary.',
            at: 1000,
          ),
        ]);
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-201',
              shortName: 't-201',
              title: 'Model comparison',
              role: 'coder',
              phase: TicketPhase.personReview,
            ),
          ],
          initialConversation: const [
            ConversationItemView(
              id: 1,
              speaker: 'person',
              author: 'alice',
              text: 'Compare GPT-6.2',
              ticketId: 'T-201',
              at: 1000,
            ),
            ConversationItemView(
              id: 2,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              ticketId: 'T-201',
              status: 'ready',
              text: 'GPT-6.2 overview summary.',
              at: 2000,
            ),
            // Turn 2's person item deliberately carries NO ticketId — that is
            // what the Hub produces for same-ticket follow-ups whose
            // trigger/actor lookup doesn't resolve — so the button must adopt
            // the ticket from the thread it replies in.
            ConversationItemView(
              id: 3,
              speaker: 'person',
              author: 'alice',
              text: 'Also compare Gemini 4',
              at: 3000,
              replyToId: 2,
            ),
            ConversationItemView(
              id: 4,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              ticketId: 'T-201',
              status: 'ready',
              text: 'Gemini 4 benchmark comparison ready.',
              at: 3500,
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        // Turn 1's history card no longer offers 结束 — the ticket's latest
        // turn is Turn 2.
        expect(
          find.byKey(const Key('shell.routerCloseTicket.T-201')),
          findsNothing,
        );
        // The button rides the latest message of the ticket (role reply #4),
        // not an earlier bubble.
        expect(
          find.byKey(const Key('shell.conversation.closeTicket.4')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.conversation.closeTicket.3')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.conversation.closeTicket.2')),
          findsNothing,
        );
        // Exactly one close button for this ticket on the whole stage.
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerStage')),
            matching: find.byIcon(LucideIcons.circleCheck),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerStage')),
            matching: find.byWidgetPredicate(
              (widget) => widget is AppTooltip && widget.message == '结束工单',
            ),
          ),
          findsOneWidget,
        );

        // Tapping it closes the ticket; once ended the button disappears.
        await tester.tap(
          find.byKey(const Key('shell.conversation.closeTicket.4')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('close:T-201'));
        expect(
          find.byKey(const Key('shell.conversation.closeTicket.4')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.routerCloseTicket.T-201')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'composer @ autocomplete supports @role, @file search, removable chips, and held Enter guard',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'api-core',
              kind: 'local',
              path: '/Users/alice/Documents/projects/superagent',
              ownerRole: 'coder',
            ),
            ProjectView(
              name: 'app-mobile',
              kind: 'git',
              gitUrl: 'https://github.com/acme/app-mobile.git',
              ownerRole: 'reviewer',
            ),
          ],
          initialRoles: const [
            RoleView(
              name: 'coder',
              prompt: 'Implement changes cleanly',
              providerKind: 'approved_saas',
              providerName: 'anthropic',
              modelId: 'claude-opus-5-5',
              collaboration: 'solo',
            ),
            RoleView(
              name: 'reviewer',
              prompt: 'Review diffs and edge cases',
              providerKind: 'approved_saas',
              providerName: 'anthropic',
              modelId: 'claude-sonnet-5-5',
              collaboration: 'solo',
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        final composerField = find.descendant(
          of: find.byKey(const Key('shell.composerField')),
          matching: find.byType(EditableText),
        );
        await tester.tap(composerField);
        await tester.pump();

        // Typing `@` shows projects, roles, and the file trigger together.
        await tester.enterText(composerField, '@');
        await tester.pump();
        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.api-core')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.role.reviewer')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.fileTrigger')),
          findsOneWidget,
        );

        // Filtering to `@re` selects role `reviewer` on Enter. The explicit
        // role is represented only by the bottom routing selector, not a
        // duplicated context chip above the input.
        await tester.enterText(composerField, '@re');
        await tester.pump();
        expect(
          find.byKey(const Key('shell.composer.mentionOption.role.reviewer')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsNothing,
        );
        expect(find.text('@reviewer '), findsOneWidget);
        expect(
          find.byKey(const Key('shell.composer.contextChips')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composer.routeTrigger')),
            matching: find.text('reviewer'),
          ),
          findsOneWidget,
        );

        // Simulating a KeyRepeatEvent for Enter (held Enter) must not auto-submit.
        await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(fake.calls.where((c) => c.startsWith('ask:')).isEmpty, isTrue);

        // Typing `@file:hub` searches workspace files and inserts file chip on tap.
        await tester.enterText(composerField, '@reviewer @file:hub');
        await tester.pumpAndSettle();
        expect(fake.calls.any((c) => c.startsWith('searchFiles:')), isTrue);
        const hubPath = '/Users/alice/Documents/projects/superagent/src/hub.ts';
        final fileOption = find.byKey(
          const Key('shell.composer.mentionOption.file.$hubPath'),
        );
        expect(fileOption, findsOneWidget);
        await tester.tap(fileOption);
        await tester.pump();

        expect(
          find.byKey(const Key('shell.composer.chip.file.$hubPath')),
          findsOneWidget,
        );

        // Toggling the same role in the bottom routing selector strips
        // `@reviewer` while keeping `@file:...`.
        await tester.tap(find.byKey(const Key('shell.composer.routeTrigger')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.composer.routeRole.reviewer')),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composer.routeTrigger')),
            matching: find.text('自动分配'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.chip.file.$hubPath')),
          findsOneWidget,
        );
        expect(find.textContaining('@file:$hubPath'), findsOneWidget);
        expect(
          tester
              .widget<EditableText>(composerField)
              .controller
              .text
              .contains('@reviewer'),
          isFalse,
        );
        await tester.pump(const Duration(milliseconds: 150));
      },
    );

    testWidgets(
      'composer @file shows inline autocomplete results and inserts file tokens',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'api-core',
              kind: 'local',
              path: '/Users/alice/Documents/projects/superagent',
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        final composerField = find.descendant(
          of: find.byKey(const Key('shell.composerField')),
          matching: find.byType(EditableText),
        );
        await tester.tap(composerField);

        // 1. The `文件… (@file)` trigger on bare `@` rewrites the query to
        // `@file:` and the popup lists fs/search results inline.
        await tester.enterText(composerField, '@');
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.composer.mentionOption.fileTrigger')),
        );
        await tester.pumpAndSettle();
        expect(find.text('@file:'), findsOneWidget);
        expect(fake.calls.any((c) => c.startsWith('searchFiles:')), isTrue);
        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.fileTrigger')),
          findsNothing,
        );
        const hubPath = '/Users/alice/Documents/projects/superagent/src/hub.ts';
        final fileOption = find.byKey(
          const Key('shell.composer.mentionOption.file.$hubPath'),
        );
        expect(fileOption, findsOneWidget);

        // 2. Tapping a result inserts an `@file:<path>` token and renders the file chip.
        await tester.tap(fileOption);
        await tester.pump();
        expect(find.textContaining('@file:$hubPath'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.composer.chip.file.$hubPath')),
          findsOneWidget,
        );

        // 3. A path-style query (`@./readme`) also resolves through search results,
        // and keyboard selection (Enter) inserts the token without a picker.
        await tester.enterText(composerField, '@./readme');
        await tester.pumpAndSettle();
        const readmePath =
            '/Users/alice/Documents/projects/superagent/README.md';
        expect(
          find.byKey(
            const Key('shell.composer.mentionOption.file.$readmePath'),
          ),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(find.textContaining('@file:$readmePath'), findsOneWidget);
      },
    );

    testWidgets(
      'composer @ autocomplete does not bold selected row and auto-scrolls item into view without clipping',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final projects = [
          for (var i = 0; i < 6; i++)
            ProjectView(
              name: 'proj-$i',
              kind: 'local',
              path: '/Users/alice/Documents/projects/proj-$i',
            ),
        ];
        final roles = [
          for (var i = 0; i < 3; i++)
            RoleView(
              name: 'role-$i',
              prompt: 'Role $i instructions',
              providerKind: 'approved_saas',
              providerName: 'anthropic',
              modelId: 'claude-sonnet-5-5',
              collaboration: 'solo',
            ),
        ];
        final fake = FakeTransport(
          initialProjects: projects,
          initialRoles: roles,
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        final composerField = find.descendant(
          of: find.byKey(const Key('shell.composerField')),
          matching: find.byType(EditableText),
        );
        await tester.tap(composerField);
        await tester.enterText(composerField, '@');
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsOneWidget,
        );

        // Selected item (proj-0) and unselected item (proj-1) share FontWeight.w500 (no bolding).
        final selectedTitle = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('shell.composer.mentionOption.proj-0')),
            matching: find.text('@proj-0'),
          ),
        );
        final unselectedTitle = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('shell.composer.mentionOption.proj-1')),
            matching: find.text('@proj-1'),
          ),
        );
        expect(selectedTitle.style?.fontWeight, FontWeight.w500);
        expect(unselectedTitle.style?.fontWeight, FontWeight.w500);

        Rect globalRectOf(Key key) {
          final box = tester.renderObject<RenderBox>(find.byKey(key));
          return box.localToGlobal(Offset.zero) & box.size;
        }

        final scrollKey = const Key('shell.composer.mentionScroll');
        final scrollBoxRect = globalRectOf(scrollKey);
        final firstInitialRect = globalRectOf(
          const Key('shell.composer.mentionOption.proj-0'),
        );
        expect(firstInitialRect.top, greaterThanOrEqualTo(scrollBoxRect.top));

        // Navigate down to `role-2` (index 8 of 10) which starts
        // well below the 240px viewport.
        for (var i = 0; i < 8; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
          await tester.pump();
        }
        await tester.pumpAndSettle();

        final role2Rect = globalRectOf(
          const Key('shell.composer.mentionOption.role.role-2'),
        );
        expect(role2Rect.top, greaterThanOrEqualTo(scrollBoxRect.top - 0.5));
        expect(role2Rect.bottom, lessThanOrEqualTo(scrollBoxRect.bottom + 0.5));

        // Navigate down once more to the last item (the `文件… (@file)` trigger)
        // and then wrap back to item 0 (`proj-0`), verifying it is scrolled back
        // completely into view with no top clipping.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        final triggerRect = globalRectOf(
          const Key('shell.composer.mentionOption.fileTrigger'),
        );
        expect(
          triggerRect.bottom,
          lessThanOrEqualTo(scrollBoxRect.bottom + 0.5),
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        final firstWrappedRect = globalRectOf(
          const Key('shell.composer.mentionOption.proj-0'),
        );
        expect(
          firstWrappedRect.top,
          greaterThanOrEqualTo(scrollBoxRect.top - 0.5),
        );
        expect(
          firstWrappedRect.bottom,
          lessThanOrEqualTo(scrollBoxRect.bottom + 0.5),
        );
      },
    );

    testWidgets(
      'archives from attention bar and header, unarchives back to ended, and reopens archived tickets via composer',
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

        tester.view.physicalSize = const Size(1280, 1000);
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
        layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        // Open T-101 (person/review) directly in Work inline TicketInspectorPane.
        await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.attentionCard')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.attentionArchiveButton')),
          findsOneWidget,
        );
        // Header avoids duplicating close/archive buttons while AttentionDecisionBar is active.
        expect(
          find.byKey(const Key('shell.rightPanel.archiveTicket')),
          findsNothing,
        );

        // Archive directly from the attention bar.
        await tester.tap(find.byKey(const Key('shell.attentionArchiveButton')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('archive:T-101'));
        expect(
          find.byKey(const Key('shell.rightPanel.unarchiveTicket')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.archiveTicket')),
          findsNothing,
        );
        expect(find.byKey(const Key('shell.attentionCard')), findsNothing);
        expect(find.text('工单已归档，发送消息即可取消归档并继续…'), findsOneWidget);

        // Unarchive from the action bar -> returns to ended.
        await tester.tap(
          find.byKey(const Key('shell.rightPanel.unarchiveTicket')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('unarchive:T-101'));
        expect(
          find.byKey(const Key('shell.rightPanel.archiveTicket')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.unarchiveTicket')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.closeTicket')),
          findsNothing,
        );

        // Re-archive via action button, then send a message in Right Panel composer to reopen.
        await tester.tap(
          find.byKey(const Key('shell.rightPanel.archiveTicket')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightPanel.unarchiveTicket')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);

        final panelField = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerField')),
        );
        final panelSend = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerSendButton')),
        );
        await tester.enterText(panelField, 'reopen from archived');
        await tester.tap(panelSend);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(fake.calls, contains('reopen:T-101:reopen from archived'));
        // Closing ticket tab shows T-101 back in the working column.
        await tester.tap(find.byKey(const Key('shell.rightDock.close.ticket')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.board.column.working')),
            matching: find.byKey(const Key('shell.board.card.T-101')),
          ),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'RouterHistoryCard displays outcomeError and stops showing routing spinner when eval fails',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _EvalFailedFakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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

        final session = tester
            .element(find.byType(MaterialApp))
            .read<MainSessionBloc>();
        session.add(
          const MainSessionAskSubmitted(
            text: 'Fix autocomplete picker',
            requestId: 'req-eval-fail-1',
          ),
        );
        await tester.pumpAndSettle();

        final errorCard = find.byKey(
          const Key('shell.routerOutcomeError.req-eval-fail-1'),
        );
        expect(errorCard, findsOneWidget);
        expect(
          find.descendant(
            of: errorCard,
            matching: find.textContaining('429 usage limit reached'),
          ),
          findsOneWidget,
        );
        expect(find.text('分单失败'), findsOneWidget);
        expect(find.text('正在由主会话分单…'), findsNothing);
        expect(storage.loadRouterHistory('http://127.0.0.1:7788'), isEmpty);
      },
    );

    testWidgets(
      'RouterHistoryCard suppresses stale replyPreview on newly attached turn when Role stream exists for ticket',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        await storage.saveRouterHistory('http://127.0.0.1:7788', const [
          RouterChatEntry(
            requestId: 'req-follow-2',
            triggerId: 'gui:instruct:req-follow-2',
            text: '可不可以把 shimmer 做成参数，方便复用？',
            disposition: 'attached',
            ticketId: 'T-101',
            replyPreview: '第一轮已完成的旧回复',
          ),
        ]);
        final fake = FakeTransport(
          initialTickets: [
            TicketSummary(
              id: 'T-101',
              shortName: 'shimmer',
              title: '把 shimmer 动画的时长调长',
              role: 'Coder',
              phase: TicketPhase.working,
              follows: const [],
            ),
          ],
          initialConversation: const [
            ConversationItemView(
              id: 1,
              speaker: 'person',
              author: 'alice',
              ticketId: 'T-101',
              text: '把 shimmer 动画的时长调长',
              at: 1000,
            ),
            ConversationItemView(
              id: 2,
              speaker: 'role',
              author: 'Coder',
              role: 'Coder',
              ticketId: 'T-101',
              status: 'ready',
              text: '第一轮已完成的旧回复',
              at: 2000,
            ),
            ConversationItemView(
              id: 3,
              speaker: 'person',
              author: 'alice',
              ticketId: 'T-101',
              text: '可不可以把 shimmer 做成参数，方便复用？',
              at: 3000,
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.text('可不可以把 shimmer 做成参数，方便复用？'), findsOneWidget);
        // The old turn's role reply appears once on turn 1, not duplicated onto turn 2's card.
        expect(find.text('第一轮已完成的旧回复'), findsOneWidget);
      },
    );

    testWidgets(
      'RouterConversationView lazy-loads latest 30 items at bottom and loads batches of 20 on upward scroll without scroll jump',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = FakeTransport(
          initialTickets: const [],
          initialConversation: [
            for (var i = 1; i <= 75; i++)
              ConversationItemView(
                id: i,
                speaker: i.isOdd ? 'person' : 'router',
                author: i.isOdd ? 'alice' : 'router',
                text:
                    'Lazy router turn #$i\nSecond line of turn $i for stable height.',
                at: 1000 * i,
              ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 720);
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

        ScrollPosition routerScrollPos() {
          final scrollableFinder = find.descendant(
            of: find.byKey(const Key('shell.routerStage')),
            matching: find.byType(Scrollable),
          );
          return tester.state<ScrollableState>(scrollableFinder.first).position;
        }

        final session = tester
            .element(find.byType(MaterialApp))
            .read<MainSessionBloc>();
        expect(fake.calls, contains('conversation:0:limit=30'));
        expect(session.state.conversationItems.map((c) => c.id).first, 46);
        expect(session.state.conversationItems.map((c) => c.id).last, 75);
        expect(session.state.hasMoreOlder, isTrue);
        expect(session.state.remainingOlderCount, 45);

        // Once settled at bottom, the list is revealed at opacity 1.0.
        final settledOpacity = tester.widget<Opacity>(
          find
              .ancestor(
                of: find.byKey(const Key('shell.routerStage')),
                matching: find.byType(Opacity),
              )
              .first,
        );
        expect(settledOpacity.opacity, 1.0);

        // Initially positioned at bottom showing latest turn #75, while
        // off-screen top item #46 is virtualized and #1..#45 are not loaded.
        expect(
          routerScrollPos().pixels,
          closeTo(routerScrollPos().minScrollExtent, 1.0),
        );
        expect(find.byKey(const Key('shell.conversation.75')), findsOneWidget);
        expect(find.byKey(const Key('shell.conversation.46')), findsNothing);

        // Scroll upward to the top of the initial 30-item batch; this triggers
        // loading the next 20 older items (26..45) without jumping back down.
        for (var step = 0; step < 10; step++) {
          if (session.state.conversationItems.length > 30) break;
          await tester.drag(
            find.byKey(const Key('shell.routerStage')),
            const Offset(0, 450),
          );
          await tester.pumpAndSettle();
        }
        expect(fake.calls, contains('conversation:before=46:limit=20'));
        expect(session.state.conversationItems.first.id, 26);
        expect(session.state.conversationItems.length, 50);
        expect(session.state.hasMoreOlder, isTrue);
        expect(session.state.remainingOlderCount, 25);
        expect(
          routerScrollPos().pixels,
          greaterThan(routerScrollPos().minScrollExtent + 100),
        );

        // Continue scrolling up to exhaust the remaining older pages (6..25, 1..5).
        for (var step = 0; step < 20; step++) {
          if (!session.state.hasMoreOlder) break;
          await tester.drag(
            find.byKey(const Key('shell.routerStage')),
            const Offset(0, 600),
          );
          await tester.pumpAndSettle();
        }
        expect(fake.calls, contains('conversation:before=26:limit=20'));
        expect(fake.calls, contains('conversation:before=6:limit=20'));
        expect(session.state.conversationItems.first.id, 1);
        expect(session.state.hasMoreOlder, isFalse);
        expect(session.state.remainingOlderCount, 0);

        // Scroll to the very top to confirm earliest item renders cleanly.
        await tester.drag(
          find.byKey(const Key('shell.routerStage')),
          const Offset(0, 800),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.conversation.1')), findsOneWidget);

        // Sending a new message after paginating still auto-scrolls to bottom.
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'Post-pagination router send',
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerStage')),
            matching: find.text('Post-pagination router send'),
          ),
          findsOneWidget,
        );
        expect(
          routerScrollPos().pixels,
          closeTo(routerScrollPos().minScrollExtent, 1.0),
        );
      },
    );

    testWidgets(
      'TicketConversationView lazy-windows latest 30 entries at bottom and reveals older batches of 20 on upward scroll',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-500',
              shortName: 't-500',
              title: 'Long multi-turn ticket',
              scope: 'acme/gui',
              phase: TicketPhase.personReview,
            ),
          ],
          initialInputs: {
            'T-500': [
              for (var i = 1; i <= 30; i++)
                TicketInput(
                  id: 'in-$i',
                  author: 'alice',
                  source: 'cli',
                  text: 'Ticket prompt #$i\nExtra line for height.',
                  at: i * 100,
                ),
            ],
          },
          initialMessages: {
            'T-500': [
              for (var i = 1; i <= 30; i++)
                TicketMessage(
                  id: i,
                  body: 'Ticket reply #$i\nSupporting line.',
                  at: i * 100 + 50,
                ),
            ],
          },
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 720);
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
        layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.board.card.T-500')));
        await tester.pumpAndSettle();

        ScrollPosition ticketScrollPos() {
          final scrollableFinder = find.descendant(
            of: find.byKey(const Key('shell.rightPanel.conclusiveChat')),
            matching: find.byType(Scrollable),
          );
          return tester.state<ScrollableState>(scrollableFinder.first).position;
        }

        // Starts at bottom showing newest reply (#30); earliest entries are
        // windowed out while the right-panel close button stays pinned.
        expect(
          ticketScrollPos().pixels,
          closeTo(ticketScrollPos().minScrollExtent, 1.0),
        );
        expect(find.textContaining('Ticket reply #30'), findsOneWidget);
        expect(find.textContaining('Ticket prompt #1\n'), findsNothing);

        // Scroll up until the load-older banner reveals the remaining batches
        // and the earliest entry appears at the top.
        for (var step = 0; step < 35; step++) {
          if (find.textContaining('Ticket prompt #1\n').evaluate().isNotEmpty) {
            break;
          }
          await tester.drag(
            find.byKey(const Key('shell.rightPanel.conclusiveChat')),
            const Offset(0, 600),
          );
          await tester.pumpAndSettle();
        }
        expect(find.textContaining('Ticket prompt #1\n'), findsOneWidget);
      },
    );

    testWidgets(
      'Phase 4 P0 UX: banner dismiss, deduped Pause, Stop working ticket, draft restore, archive Undo toast, confirmations, and form error preservation',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 1000);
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
        layoutCubit.openInspector();
        await tester.pumpAndSettle();

        // 1. ErrorNotificationBanner dismiss × button clears the banner.
        bloc.add(const ConnectionErrorReported('测试错误横幅'));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.errorBanner')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.errorBanner.dismiss')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.errorBanner')), findsNothing);

        // 2. Pause in Settings -> General requires confirmation, can cancel safely, and PauseBanner allows resuming.
        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.general')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.pauseToggleButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(fake.calls, isNot(contains('pause')));

        await tester.tap(find.byKey(const Key('shell.pauseToggleButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('pause'));
        expect(find.byKey(const Key('shell.pauseBanner')), findsOneWidget);
        expect(find.byKey(const Key('shell.pauseToggleButton')), findsNothing);
        await tester.tap(find.byKey(const Key('shell.resumeBannerButton')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('resume'));
        expect(find.byKey(const Key('shell.pauseBanner')), findsNothing);
        expect(
          find.byKey(const Key('shell.pauseToggleButton')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.nav.workbench')));
        await tester.pumpAndSettle();

        // 3. Failed send restores draft in composerField without clearing user input.
        fake.instructError = const SuperAgentApiException(500, '发送异常');
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'preserve failed prompt',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.composerField')),
            matching: find.text('preserve failed prompt'),
          ),
          findsOneWidget,
        );
        expect(find.textContaining('发送异常'), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.errorBanner.dismiss')));
        await tester.pumpAndSettle();
        fake.instructError = null;

        // 4. Working ticket T-102 in Work inline inspector shows Stop button; closing working ticket asks confirmation; Stop moves it to stopped state.
        layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.card.T-102')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const Key('shell.rightPanel.stopTicket')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.rightPanel.closeTicket')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pump(const Duration(milliseconds: 200));
        expect(fake.calls, isNot(contains('close:T-102')));

        await tester.tap(find.byKey(const Key('shell.rightPanel.stopTicket')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('stop:T-102'));
        expect(find.text('已停止 · 等待下一步'), findsAtLeastNWidgets(1));

        // 5. Inline diagnostics feedback shows selected state + confirmation + toast.
        await tester.tap(find.byKey(const Key('shell.rightDock.close.ticket')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.inspectorTab.execution')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.execution.mode.diagnostics')),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.execution.feedback.correct')),
        );
        await tester.tap(
          find.byKey(const Key('shell.execution.feedback.correct')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('feedback:T-101:correct'));
        expect(
          find.byKey(const Key('shell.feedback.confirmation')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.inspectorTab.tasks')));
        await tester.pump(const Duration(seconds: 6));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.attentionArchiveButton')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('archive:T-101'));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.actionToast.undo')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('unarchive:T-101'));
        expect(find.byKey(const Key('shell.actionToast.undo')), findsNothing);
        expect(find.text('已取消归档工单 T-101'), findsOneWidget);

        // 6. Role editor inline validation + server saveError keeps editor open; Decisions inline validation + server error keeps text.
        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.fleet')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.roles.openEditorButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.roles.saveButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.roles.formError')), findsOneWidget);

        fake.saveRoleError = const SuperAgentApiException(400, '模型不存在');
        await tester.enterText(
          find.byKey(const Key('shell.roles.nameField')),
          'qa',
        );
        await tester.tap(find.byKey(const Key('shell.roles.saveButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.roles.editorCard')), findsOneWidget);
        expect(
          tester
              .widget<Text>(find.byKey(const Key('shell.roles.formError')))
              .data,
          contains('模型不存在'),
        );
        fake.saveRoleError = null;
        await tester.tap(find.byKey(const Key('shell.roles.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();

        await tester.tap(find.text('返回对话'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.decisions')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.memories.openEditorButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.memories.saveButton')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.formError')),
          findsOneWidget,
        );

        fake.saveMemoryError = const SuperAgentApiException(500, '写入失败');
        await tester.enterText(
          find.byKey(const Key('shell.memories.keyField')),
          'git.push_policy',
        );
        await tester.enterText(
          find.byKey(const Key('shell.memories.abstractField')),
          '失败时不清空输入',
        );
        await tester.tap(find.byKey(const Key('shell.memories.saveButton')));
        await tester.pumpAndSettle();
        // A failed save keeps the dialog open with the draft intact.
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.memories.keyField')),
            matching: find.text('git.push_policy'),
          ),
          findsOneWidget,
        );
        fake.saveMemoryError = null;
        await tester.tap(find.byKey(const Key('shell.memories.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsNothing,
        );

        // 7. Disconnect in Settings -> General requires confirmation and cancels safely.
        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.general')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.disconnectButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(bloc.state.isConnected, isTrue);
      },
    );

    testWidgets(
      'Phase 5 P1 UX: URL normalization, Chinese labels, composer drafts/@/Escape, sidebar & board filters, Inspector & observability, smart Role/Project forms',
      (tester) async {
        final fake =
            FakeTransport(
                currentStatus: const HubStatus(
                  code: 0,
                  items: [
                    HubStatusItem(
                      id: 51,
                      kind: 'effect_gave_up',
                      title: 'PR #45 评论同步失败',
                    ),
                  ],
                ),
                initialProjects: const [
                  ProjectView(name: 'app', kind: 'local', path: '/repos/app'),
                  ProjectView(name: 'gui', kind: 'local', path: '/repos/gui'),
                ],
                initialConversation: const [
                  ConversationItemView(
                    id: 901,
                    speaker: 'role',
                    author: 'coder',
                    role: 'coder',
                    ticketId: 'T-101',
                    text: '已修复累计用量统计问题，请查收。',
                    at: 2100,
                  ),
                ],
                initialUsage: const UsageSummaryView(
                  runs: 3,
                  durationMs: 12000,
                  inputTokens: 4500,
                  outputTokens: 1200,
                  costUsd: 0.0825,
                  tickets: [
                    TicketUsageItem(
                      ticketId: 'T-101',
                      title: 'Fix Claude cumulative token usage',
                      runs: 2,
                      durationMs: 4200,
                      inputTokens: 1200,
                      outputTokens: 300,
                      costUsd: 0.04,
                    ),
                  ],
                ),
              )
              ..currentModelCatalog = const ModelCatalogView(
                defaultProvider: 'anthropic',
                defaultModelId: 'claude-sonnet-4-5',
                providers: [
                  ModelCatalogProviderView(
                    id: 'anthropic',
                    models: [
                      ModelCatalogEntryView(id: 'claude-sonnet-4-5'),
                      ModelCatalogEntryView(id: 'claude-opus-4'),
                    ],
                  ),
                ],
              );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 800);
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

        // 1. Connect screen has no v0.5 badge and auto-prefixes http:// on submit.
        expect(find.text('v0.5'), findsNothing);
        await tester.enterText(
          find.byKey(const Key('connect.hubUrlField')),
          '127.0.0.1:7788',
        );
        await tester.enterText(
          find.byKey(const Key('connect.tokenField')),
          'alice-token',
        );
        await tester.tap(find.byKey(const Key('connect.submitButton')));
        await tester.pumpAndSettle();
        layoutCubit.openInspector();
        await tester.pumpAndSettle();
        expect(bloc.state.isConnected, isTrue);
        expect(bloc.state.hubUrl, 'http://127.0.0.1:7788');

        // 2. Unified Work search + Board per-project counts + clear search & scope filters.
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.board.searchField')),
          'nonexistent-query',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.board.searchChip')), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.board.clearSearchButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.board.card.T-101')), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.header.projectScopeSelector')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.app')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.projectScopePill')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.header.projectScopeSelector')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.all')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
        await tester.pumpAndSettle();

        // 3. Per-session composer drafts, @ / attach buttons, @file: empty hint, role reply & Esc.
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'router draft note',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
        await tester.pumpAndSettle();
        // Opening T-101 in inline TicketInspectorPane shows PR link and isolates its composer draft from Router.
        expect(
          find.byKey(const Key('shell.rightPanel.prLink.0')),
          findsOneWidget,
        );
        final panelField = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerField')),
        );
        expect(
          find.descendant(
            of: panelField,
            matching: find.text('router draft note'),
          ),
          findsNothing,
        );

        // Role reply on ticket conversation & Escape clears reply target without losing draft.
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('shell.rightPanel.taskDetail')),
            matching: find.byKey(const Key('shell.composer.attachMenuButton')),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composer.mentionAction')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: panelField, matching: find.text('@')),
          findsOneWidget,
        );
        await tester.enterText(panelField, '@file:no_such_path_xyz');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsOneWidget,
        );

        await tester.enterText(panelField, 'ticket draft note');
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.rightPanel.reply.901')),
        );
        await tester.tap(find.byKey(const Key('shell.rightPanel.reply.901')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.rightPanel.taskDetail')),
            matching: find.byKey(const Key('shell.composerReplyBar')),
          ),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.rightPanel.taskDetail')),
            matching: find.byKey(const Key('shell.composerReplyBar')),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: panelField,
            matching: find.text('ticket draft note'),
          ),
          findsOneWidget,
        );

        // Router draft remains intact when returning to main session.
        await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
        await tester.pumpAndSettle();
        final routerField = find.descendant(
          of: find.byKey(const Key('shell.centerStage')),
          matching: find.byKey(const Key('shell.composerField')),
        );
        expect(
          find.descendant(
            of: routerField,
            matching: find.text('router draft note'),
          ),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();

        // 4. Inline diagnostics tab shows trace raw toggle & Chinese feedback labels.
        await tester.tap(find.byKey(const Key('shell.inspectorTab.execution')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.execution.mode.diagnostics')),
        );
        await tester.pumpAndSettle();
        expect(find.text('准确'), findsOneWidget);
        expect(find.text('误触发'), findsOneWidget);
        expect(find.text('漏处理'), findsOneWidget);
        expect(find.text('结果不满意'), findsOneWidget);
        await tester.ensureVisible(
          find.byKey(const Key('shell.execution.traceRaw.1')),
        );
        await tester.tap(find.byKey(const Key('shell.execution.traceRaw.1')));
        await tester.pumpAndSettle();
        expect(find.textContaining('fix-claude-usage'), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.inspectorTab.tasks')));
        await tester.pumpAndSettle();

        // 5. Decisions edit & delete, Observability health retry & ticket jump (promoted top-level sidebar views).
        await tester.tap(find.byKey(const Key('shell.nav.decisions')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.decisions.edit.1')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.decisions.quoteField')),
          '统一使用 Flutter GUI',
        );
        await tester.tap(
          find.byKey(const Key('shell.decisions.addDecidedButton')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('decision-log/update:1'));
        expect(find.text('统一使用 Flutter GUI'), findsOneWidget);

        // Delete is a low-frequency action behind the card's overflow menu.
        await tester.tap(find.byKey(const Key('shell.decisions.moreMenu.1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.decisions.delete.1')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('decision-log/delete:1'));

        await tester.tap(find.byKey(const Key('shell.nav.observability')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.observability.tab.health')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.health.retry.51')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.health.retry.51')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('health/retry:effect:51'));

        await tester.tap(
          find.byKey(const Key('shell.observability.tab.overview')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.observability.jumpTicket.T-101')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightPanel.taskDetail')),
          findsOneWidget,
        );

        // 6. Role editor hides maxRework in solo & confirms unsaved cancel; Project editor smart Git detection keeps manual name.
        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.fleet')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.edit.reviewer')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.edit.reviewer')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.roles.maxReworkSelect')),
          findsNothing,
        );
        await tester.enterText(
          find.byKey(const Key('shell.roles.promptField')),
          'edited solo prompt',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.roles.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.roles.editorCard')), findsNothing);

        await tester.tap(find.byKey(const Key('shell.nav.projects')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.projects.openEditorButton')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.projects.nameField')),
          'my-custom-app',
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.projects.pathField')),
          'https://github.com/acme/backend.git',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.projects.gitUrlField')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.projects.nameField')),
            matching: find.text('my-custom-app'),
          ),
          findsOneWidget,
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.projects.cancelButton')),
        );
        await tester.tap(find.byKey(const Key('shell.projects.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.projects.editorCard')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Phase 5 P1 UX: non-admin user sees read-only hints in Decisions, Fleet, and Projects',
      (tester) async {
        final fake = FakeTransport(
          user: const HubUser(login: 'bob', admin: false),
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 800);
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
            token: 'bob-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.nav.decisions')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.fleet')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.nav.executors')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.executors.openEditorButton')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('shell.nav.mainSession')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.mainSession.saveButton')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('shell.nav.projects')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.readOnlyHint')), findsOneWidget);
      },
    );

    testWidgets(
      'Memories: list-first stage, on-demand editor dialog, and trust control',
      (tester) async {
        final fake = FakeTransport();
        fake.currentMemories = const [
          MemoryEntryView(
            id: 7,
            horizon: 'long',
            scopeKind: 'global',
            trust: 'confirmed',
            key: 'git.push_policy',
            abstractText: '仅本地 commit，未复验禁止 push',
          ),
        ];
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 800);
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

        await tester.tap(find.byKey(const Key('shell.nav.decisions')));
        await tester.pumpAndSettle();

        // The list is the page: the editor stays closed until asked for.
        expect(find.byKey(const Key('shell.memories.item.7')), findsOneWidget);
        expect(find.byKey(const Key('shell.memories.keyField')), findsNothing);
        expect(
          find.byKey(const Key('shell.memories.openEditorButton')),
          findsOneWidget,
        );
        // Low-frequency actions hide behind the card's overflow menu.
        expect(
          find.byKey(const Key('shell.memories.moreMenu.7')),
          findsOneWidget,
        );

        // Editing opens the dialog prefilled with the existing entry.
        await tester.tap(find.byKey(const Key('shell.memories.edit.7')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.memories.keyField')),
            matching: find.text('git.push_policy'),
          ),
          findsOneWidget,
        );

        // Trust is editable: downgrade to an Agent note and save.
        await tester.tap(find.byKey(const Key('shell.memories.trust.note')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.memories.saveButton')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('memories/save:global:git.push_policy'));
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsNothing,
        );
        expect(
          fake.currentMemories.singleWhere((m) => m.id == 7).trust,
          'note',
        );

        // Cancel prompts before discarding a dirty draft without touching the Hub.
        final callsBeforeCancel = fake.calls.length;
        await tester.tap(
          find.byKey(const Key('shell.memories.openEditorButton')),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.memories.keyField')),
          'verify.device',
        );
        await tester.tap(find.byKey(const Key('shell.memories.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsNothing,
        );
        expect(fake.calls.length, callsBeforeCancel);
      },
    );

    testWidgets(
      'Compact mobile surfaces healthAlertCount on drawer button and observability entry instead of Settings tab',
      (tester) async {
        final fake = FakeTransport(
          currentStatus: const HubStatus(
            code: 1,
            items: [
              HubStatusItem(kind: 'warning', title: 'Alert 1'),
              HubStatusItem(kind: 'warning', title: 'Alert 2'),
              HubStatusItem(kind: 'error', title: 'Alert 3'),
            ],
          ),
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(480, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        final semanticsHandle = tester.ensureSemantics();
        try {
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

          final bottomNav = find.byKey(const Key('shell.bottomNavigationBar'));
          expect(
            find.descendant(
              of: bottomNav,
              matching: find.byKey(const Key('shell.nav.settingsBadge')),
            ),
            findsNothing,
          );

          String mergedSemanticsLabel(Finder finder) {
            final labels = <String>[];
            void collect(SemanticsNode node) {
              if (node.label.isNotEmpty) labels.add(node.label);
              node.visitChildren((child) {
                collect(child);
                return true;
              });
            }

            collect(tester.getSemantics(finder));
            return labels.join('\n');
          }

          final settingsTab = find.ancestor(
            of: find.descendant(of: bottomNav, matching: find.text('设置')),
            matching: find.byType(SaBottomNavItem),
          );
          expect(mergedSemanticsLabel(settingsTab), isNot(contains('健康告警')));

          // Health alert cue now surfaces on the mobile drawer button.
          final drawerBtn = find.byKey(
            const Key('shell.openMobileDrawerButton'),
          );
          expect(
            find.byKey(const Key('shell.header.sidebarHiddenAttentionBadge')),
            findsOneWidget,
          );
          final drawerSemLabel = mergedSemanticsLabel(drawerBtn);
          expect(drawerSemLabel, contains('打开导航菜单'));
          expect(drawerSemLabel, contains('3 项健康告警'));

          // Open mobile drawer and verify observability entry carries the badge.
          await tester.tap(drawerBtn);
          await tester.pumpAndSettle();

          final obsEntry = find.byKey(const Key('shell.nav.observability'));
          final obsBadge = find.byKey(
            const Key('shell.nav.observabilityBadge'),
          );
          expect(obsBadge, findsOneWidget);
          expect(
            find.descendant(of: obsBadge, matching: find.text('3')),
            findsOneWidget,
          );
          final obsSemLabel = mergedSemanticsLabel(obsEntry);
          expect(obsSemLabel, contains('健康与用量，3 项健康告警'));
          expect(
            RegExp('3 项健康告警').allMatches(obsSemLabel).length,
            1,
            reason: 'Alert count must be announced once in semantics',
          );

          // Over 99 alerts: visual badge caps at 99+, semantics announces exact integer.
          fake.currentStatus = HubStatus(
            code: 1,
            items: [
              for (var i = 0; i < 120; i++)
                HubStatusItem(kind: 'warning', title: 'Alert $i'),
            ],
          );
          bloc.add(const ConnectionHealthCheckTicked());
          await tester.pumpAndSettle();

          expect(
            find.descendant(of: obsBadge, matching: find.text('99+')),
            findsOneWidget,
          );
          final cappedSemLabel = mergedSemanticsLabel(obsEntry);
          expect(cappedSemLabel, contains('健康与用量，120 项健康告警'));
          expect(cappedSemLabel, isNot(contains('99+')));

          // Tapping 健康与用量 navigates directly to ObservabilityStage.
          await tester.tap(obsEntry);
          await tester.pumpAndSettle();
          expect(layoutCubit.state.section, NavSection.observability);
          expect(
            find.byKey(const Key('shell.observabilityStage')),
            findsOneWidget,
          );
        } finally {
          semanticsHandle.dispose();
        }
      },
    );

    testWidgets(
      'Phase 6 P2 UX: compact overflow & back button, unavailable ticket state, nav badge, shortcuts, scroll-to-bottom pill, and directory picker path bar',
      (tester) async {
        final fake = FakeTransport(
          initialConversation: [
            for (var i = 1; i <= 25; i++)
              ConversationItemView(
                id: i,
                speaker: i.isEven ? 'router' : 'person',
                author: i.isEven ? 'router' : 'alice',
                text:
                    'Long history message line #$i\nExtra detail line A\nExtra detail line B',
                at: 1000 + i * 100,
              ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        // 1. Start in Compact layout (480x800).
        tester.view.physicalSize = const Size(480, 800);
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

        // Compact root lands directly on 主会话 with workbench badge ('1' for T-101 personReview) and drawer menu button.
        expect(
          find.byKey(const Key('shell.openMobileDrawerButton')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.routerStage')), findsOneWidget);
        expect(
          find.descendant(
            of: find.descendant(
              of: find.byKey(const Key('shell.bottomNavigationBar')),
              matching: find.byKey(const Key('shell.nav.workbenchBadge')),
            ),
            matching: find.text('1'),
          ),
          findsOneWidget,
        );

        // Switching to Settings in compact keeps drawer button visible and shows overflow menu.
        await tester.tap(find.text('设置'));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.openMobileDrawerButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.compactOverflowMenu')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.settingsStage')), findsOneWidget);

        // Open drawer in compact Workbench, tap 主会话, open Right Panel via needsPerson pill, and drill into T-101.
        await tester.tap(find.text('对话'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.openMobileDrawerButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.openMobileDrawerButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.needsPersonPill')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.header.needsPersonPill')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.openMobileDrawerButton')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.rightDock.close.ticket')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.compactOverflowMenu')));
        await tester.pumpAndSettle();
        expect(find.text('切换深浅色主题'), findsOneWidget);
        await tester.tap(find.text('切换深浅色主题'));
        await tester.pumpAndSettle();
        expect(layoutCubit.state.darkModeOverride, isTrue);

        await tester.tap(find.byKey(const Key('shell.openMobileDrawerButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.mobileDrawer')), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.closeMobileDrawerButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.mobileDrawer')), findsNothing);

        // 2. Resize to Expanded desktop (1280x800): test scroll-to-bottom pill, unavailable ticket card, shortcuts, and directory picker.
        tester.view.physicalSize = const Size(1280, 800);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.nav.workbenchBadge')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
        await tester.pumpAndSettle();

        // Scroll up in Router conversation to reveal floating scroll-to-bottom pill, then tap it.
        await tester.drag(
          find.byKey(const Key('shell.routerStage')),
          const Offset(0, 1200),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.scrollToBottomPill')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.scrollToBottomPill')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.scrollToBottomPill')), findsNothing);

        // Unavailable openTicketId shows dedicated fallback card inside Work inline TicketInspectorPane.
        layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();
        final shellCtx = tester.element(
          find.byKey(const Key('shell.expandedLayout')),
        );
        BlocProvider.of<TicketDetailBloc>(shellCtx)
            .add(const TicketPanelOpened('T-MISSING'));
        layoutCubit.openInspector();
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.ticketUnavailable')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.ticketUnavailable.backToOverview')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.ticketUnavailable')), findsNothing);
        await tester.tap(find.byKey(const Key('shell.routerEntryTile')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.routerStage')), findsOneWidget);

        // Desktop shortcuts: Meta+, toggles Settings, Meta+1..4 -> Workbench/Plans/Board/Cron, Meta+5..9 unbound, Meta+\ toggles sidebar, Meta+K focuses searchField.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.comma);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.settingsStage')), findsOneWidget);
        expect(find.byKey(const Key('shell.projectsStage')), findsOneWidget);

        // Directory picker direct path bar + clear hidden toggle label.
        await tester.tap(
          find.byKey(const Key('shell.projects.openEditorButton')),
        );
        await tester.pumpAndSettle();
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        try {
          await tester.tap(
            find.byKey(const Key('shell.projects.pickDirButton')),
          );
          await tester.pumpAndSettle();
          expect(find.text('显示隐藏项'), findsOneWidget);
          await tester.enterText(
            find.byKey(const Key('shell.dirPicker.pathInput')),
            '/Users/alice/Documents/projects',
          );
          await tester.tap(find.byKey(const Key('shell.dirPicker.goButton')));
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.dirPicker.entry.superagent')),
            findsOneWidget,
          );
          await tester.tap(
            find.byKey(const Key('shell.dirPicker.cancelButton')),
          );
          await tester.pumpAndSettle();
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
        await tester.tap(find.byKey(const Key('shell.projects.cancelButton')));
        await tester.pumpAndSettle();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit3);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.cronStage')), findsOneWidget);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit4);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.decisionsStage')), findsOneWidget);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit5);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.observabilityStage')),
          findsOneWidget,
        );

        // Meta+6 through Meta+9 must not jump into Settings sub-pages.
        for (final key in const [
          LogicalKeyboardKey.digit6,
          LogicalKeyboardKey.digit7,
          LogicalKeyboardKey.digit8,
          LogicalKeyboardKey.digit9,
        ]) {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
          await tester.sendKeyEvent(key);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
          await tester.pumpAndSettle();
          expect(
            find.byKey(const Key('shell.observabilityStage')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('shell.settingsStage')), findsNothing);
        }

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.routerStage')), findsOneWidget);

        // The sidebar collapse/expand toggle lives in the sidebar top bar (and
        // reappears in the center header once the sidebar is collapsed).
        expect(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
          findsOneWidget,
        );
        expect(layoutCubit.state.leftSidebarOpen, isTrue);
        await tester.tap(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );
        await tester.pumpAndSettle();
        expect(layoutCubit.state.leftSidebarOpen, isFalse);
        await tester.tap(
          find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );
        await tester.pumpAndSettle();
        expect(layoutCubit.state.leftSidebarOpen, isTrue);
        expect(
          find.byKey(const Key('shell.centerStageHeader')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.toggleRightInspectorButton')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.leftSidebar')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerEntryTile')),
            matching: find.text('主会话'),
          ),
          findsOneWidget,
        );

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.leftSidebar')), findsOneWidget);
      },
    );

    testWidgets(
      'Phase 6 P2 UX: MainSessionProgressView preserves live expansion state and expands long steps',
      (tester) async {
        final longText = List.filled(18, '检查架构边界与异步状态同步细节').join('，');
        final steps = [
          TicketActivity(
            id: 1,
            assignmentId: 'A-1',
            at: 10,
            kind: 'text',
            text: longText,
          ),
          const TicketActivity(
            id: 2,
            assignmentId: 'A-1',
            at: 20,
            kind: 'tool',
            text: 'grep 2',
          ),
          const TicketActivity(
            id: 3,
            assignmentId: 'A-1',
            at: 30,
            kind: 'tool',
            text: 'grep 3',
          ),
          const TicketActivity(
            id: 4,
            assignmentId: 'A-1',
            at: 40,
            kind: 'tool',
            text: 'grep 4',
          ),
          const TicketActivity(
            id: 5,
            assignmentId: 'A-1',
            at: 50,
            kind: 'tool',
            text: 'grep 5',
          ),
        ];

        Widget wrap({required bool live}) => MaterialApp(
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(16),
                child: MainSessionProgressView(
                  key: const ValueKey<String>('progress-preserve'),
                  scopeKey: 's1',
                  activities: steps,
                  live: live,
                  emptyLiveLabel: '执行中',
                ),
              ),
            ),
          ),
        );

        await tester.pumpWidget(wrap(live: true));
        await tester.pump();
        // Live: one status line, no per-step narration and no folded groups.
        expect(
          find.byKey(const Key('shell.routerProgress.status.s1')),
          findsOneWidget,
        );
        expect(find.text('正在处理 · 已调用 4 个工具'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.routerProgress.step.1')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.routerProgress.step.5')),
          findsNothing,
        );
        expect(find.text('正在调用工具…'), findsNothing);

        // Settled: the whole run folds into one summary line.
        await tester.pumpWidget(wrap(live: false));
        await tester.pumpAndSettle();
        expect(find.text('已调用 4 个工具 · 点击查看过程'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.routerProgress.step.1')),
          findsNothing,
        );

        // Tapping it replays every step in order.
        await tester.tap(
          find.byKey(const Key('shell.routerProgress.toggle.s1')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.routerProgress.step.1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.routerProgress.step.5')),
          findsOneWidget,
        );

        // Expand long step #1; it stays expanded across rebuilds.
        await tester.tap(
          find.byKey(const Key('shell.routerProgress.stepToggle.1')),
        );
        await tester.pump();
        expect(find.text('收起完整内容'), findsOneWidget);

        await tester.pumpWidget(wrap(live: false));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.routerProgress.step.1')),
          findsOneWidget,
        );
        expect(find.text('收起完整内容'), findsOneWidget);
      },
    );

    testWidgets(
      'LeftSidebarPane polish: honest empty states, auto-expanded archived search, single filtered hint, and Chinese admin badge',
      (tester) async {
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-ARC-9',
              shortName: 't-arc-9',
              title: 'Legacy archived token cleanup',
              phase: TicketPhase.archived,
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 800);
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
        layoutCubit.openInspector();
        await tester.pumpAndSettle();

        // 1. No redundant '总控' badge in router card; bottom bar shows 'alice', Hub status dot, and opens Settings.
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.routerEntryTile')),
            matching: find.text('总控'),
          ),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.openSettingsButton')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.hubStatusDot')), findsOneWidget);
        expect(find.text('alice'), findsOneWidget);

        // 2. When 0 tickets are in progress (only archived), empty state honestly says so
        // 2. Work stage shows archived ticket T-ARC-9 in archived column and supports inline search filtering.
        await tester.tap(find.byKey(const Key('shell.nav.work')));
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.board.column.archived')),
            matching: find.byKey(const Key('shell.board.card.T-ARC-9')),
          ),
          findsOneWidget,
        );

        // 3. Searching an archived ticket matches T-ARC-9.
        await tester.enterText(
          find.byKey(const Key('shell.board.searchField')),
          'Legacy archived',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.card.T-ARC-9')),
          findsOneWidget,
        );

        // 4. Unmatched filter hides T-ARC-9 and clearing restores it.
        await tester.enterText(
          find.byKey(const Key('shell.board.searchField')),
          'no-match-anywhere',
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.board.card.T-ARC-9')), findsNothing);
        expect(find.byKey(const Key('shell.board.searchChip')), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.board.clearSearchButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.card.T-ARC-9')),
          findsOneWidget,
        );

        // 5. Settings is split: Appearance owns theme controls; Connection owns account/Hub details.
        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.settingsStage')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.nav.appearance')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.appearanceSettingsStage')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.theme.dark')));
        await tester.pumpAndSettle();
        expect(layoutCubit.state.darkModeOverride, isTrue);
        await tester.tap(find.byKey(const Key('shell.theme.system')));
        await tester.pumpAndSettle();
        expect(layoutCubit.state.darkModeOverride, isNull);
        await tester.tap(find.byKey(const Key('shell.nav.general')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.generalSettingsStage')),
          findsOneWidget,
        );
        expect(find.text('管理员'), findsOneWidget);
        expect(find.textContaining('127.0.0.1:7788'), findsOneWidget);
      },
    );

    testWidgets(
      'Paseo composer card: + menu stages picked images as thumbnails, inserts local files, and sends cleanly',
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
        final pngBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
        );
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        final pickerCalls = <Map<String, dynamic>>[];
        var imagePickCalls = 0;
        final fakeImagePicker = _FakeImagePickerPort(() async {
          imagePickCalls += 1;
          return [
            PickedImageFile(
              name: 'mockup.png',
              bytes: pngBytes,
              mimeType: 'image/png',
            ),
          ];
        });

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(NativeDirectoryPicker.channel, (
              call,
            ) async {
              if (call.method == 'pickFile') {
                final args = Map<String, dynamic>.from(
                  (call.arguments as Map?) ?? const <String, dynamic>{},
                );
                pickerCalls.add(args);
                return '/tmp/spec.pdf';
              }
              return null;
            });

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(NativeDirectoryPicker.channel, null);
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: bloc,
            layoutCubit: layoutCubit,
            imagePicker: fakeImagePicker,
          ),
        );
        await tester.pumpAndSettle();
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.composerCard')), findsOneWidget);
        // Unfiltered router view keeps the composer card clean without '范围：全部项目'.
        expect(
          find.byKey(const Key('shell.composer.projectScopePill')),
          findsNothing,
        );

        // 1. Open '+' menu and verify all 4 attachment/mention actions + clean alignment above card.
        await tester.tap(
          find.byKey(const Key('shell.composer.attachMenuButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.attachImage')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.attachLocalFile')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.attachWorkspaceFile')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionAction')),
          findsOneWidget,
        );
        final cardRect = tester.getRect(
          find.byKey(const Key('shell.composerCard')),
        );
        final firstItemRect = tester.getRect(
          find.byKey(const Key('shell.composer.attachImage')),
        );
        final lastItemRect = tester.getRect(
          find.byKey(const Key('shell.composer.mentionAction')),
        );
        expect(lastItemRect.bottom, lessThan(cardRect.top));
        expect(
          (firstItemRect.left - cardRect.left).abs(),
          lessThanOrEqualTo(12),
        );

        // 2. Pick an image -> invokes ImagePickerPort and stages thumbnail (not @file: text).
        await tester.tap(find.byKey(const Key('shell.composer.attachImage')));
        await tester.pumpAndSettle();
        expect(imagePickCalls, 1);
        expect(pickerCalls, isEmpty);
        expect(
          find.byKey(const Key('shell.composerImageStaging')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composerImageRemove.0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.chip.file./tmp/mockup.png')),
          findsNothing,
        );

        // 3. Pick a generic local file -> invokes NativeDirectoryPicker.pickFile and shows file chip.
        await tester.tap(
          find.byKey(const Key('shell.composer.attachMenuButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.composer.attachLocalFile')),
        );
        await tester.pumpAndSettle();
        expect(pickerCalls.length, 1);
        expect(pickerCalls.last.containsKey('imagesOnly'), isFalse);
        expect(
          find.byKey(const Key('shell.composer.chip.file./tmp/spec.pdf')),
          findsOneWidget,
        );
        expect(find.text('文件: spec.pdf'), findsOneWidget);

        // 4. '搜索工作区文件' inserts '@file:' token and right-side send submits text + image bytes.
        await tester.tap(
          find.byKey(const Key('shell.composer.attachMenuButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.composer.attachWorkspaceFile')),
        );
        await tester.pumpAndSettle();
        final field = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.composerField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(field.controller.text, '@file:/tmp/spec.pdf @file:');

        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          fake.calls.where((c) => c.startsWith('instruct:')).single,
          contains('@file:/tmp/spec.pdf'),
        );
        expect(fake.lastInstructImages, isNotNull);
        expect(fake.lastInstructImages!.length, 1);
        expect(fake.lastInstructImages!.first.mimeType, 'image/png');
        expect(fake.lastInstructImages!.first.bytes, pngBytes.length);
      },
    );

    testWidgets(
      'Remote Hub hides Add Local File and stages Insert Image thumbnails for RPC transport',
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
        final pngBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
        );
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        final fakeImagePicker = _FakeImagePickerPort(
          () async => [PickedImageFile(name: 'remote.png', bytes: pngBytes)],
        );

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: bloc,
            layoutCubit: layoutCubit,
            imagePicker: fakeImagePicker,
          ),
        );
        await tester.pumpAndSettle();
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'https://hub.example.com',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.composer.attachMenuButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.attachImage')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.attachLocalFile')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.composer.attachWorkspaceFile')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionAction')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.composer.attachImage')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composerImageStaging')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composerImageRemove.0')),
          findsOneWidget,
        );

        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'remote screenshot',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(fake.lastInstructImages, isNotNull);
        expect(fake.lastInstructImages!.length, 1);
        expect(fake.lastInstructImages!.first.mimeType, 'image/png');
      },
    );

    testWidgets(
      'Composer attachment errors show dismissible inline banner without inserting @file:',
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        var mode = 'oversized';
        final fakeImagePicker = _FakeImagePickerPort(() async {
          switch (mode) {
            case 'oversized':
              return [
                PickedImageFile(
                  name: 'huge.png',
                  bytes: Uint8List(0),
                  mimeType: 'image/png',
                  tooLarge: true,
                ),
              ];
            case 'missing_plugin':
              throw MissingPluginException('No implementation found');
            default:
              return const [];
          }
        });

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(NativeDirectoryPicker.channel, (
              call,
            ) async {
              if (call.method == 'pickFile') {
                throw PlatformException(code: 'picker_failed');
              }
              return null;
            });

        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(NativeDirectoryPicker.channel, null);
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layoutCubit.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(
            connectionBloc: bloc,
            layoutCubit: layoutCubit,
            imagePicker: fakeImagePicker,
          ),
        );
        await tester.pumpAndSettle();
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        String composerText() => tester
            .widget<EditableText>(
              find.descendant(
                of: find.byKey(const Key('shell.composerField')),
                matching: find.byType(EditableText),
              ),
            )
            .controller
            .text;

        // 1. Oversized image shows inline error banner without modifying text.
        await tester.tap(
          find.byKey(const Key('shell.composer.attachMenuButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composer.attachImage')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composerImageStaging')),
          findsOneWidget,
        );
        expect(find.textContaining('4 MiB'), findsOneWidget);
        expect(fakeImagePicker.lastMaxImageBytes, 4 << 20);
        expect(composerText(), isEmpty);

        // Dismiss banner clears error.
        await tester.tap(
          find.byKey(const Key('shell.composerPasteErrorDismiss')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composerImageStaging')),
          findsNothing,
        );

        // 2. MissingPluginException from image picker shows inline error and never inserts @file:.
        mode = 'missing_plugin';
        await tester.tap(
          find.byKey(const Key('shell.composer.attachMenuButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composer.attachImage')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composerImageStaging')),
          findsOneWidget,
        );
        expect(find.textContaining('无法打开图片选择器'), findsOneWidget);
        expect(composerText(), isEmpty);

        await tester.tap(
          find.byKey(const Key('shell.composerPasteErrorDismiss')),
        );
        await tester.pumpAndSettle();

        // 3. PlatformException from local file picker shows inline error and never inserts @file:.
        await tester.tap(
          find.byKey(const Key('shell.composer.attachMenuButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.composer.attachLocalFile')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composerImageStaging')),
          findsOneWidget,
        );
        expect(find.textContaining('无法打开本地文件选择器'), findsOneWidget);
        expect(composerText(), isEmpty);
      },
    );

    testWidgets(
      'Pasting an image stages thumbnails, removal works, and sending attaches images',
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
      (tester) async {
        // 1x1 PNG bytes used as pasteboard content.
        final pngBytes = base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
        );
        var pasteboardImageAvailable = true;
        String? clipboardText;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, (call) async {
              if (call.method == 'Clipboard.setData') {
                clipboardText = (call.arguments as Map?)?['text'] as String?;
                return null;
              }
              if (call.method == 'Clipboard.getData') {
                return <String, dynamic>{'text': clipboardText ?? ''};
              }
              return null;
            });
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(NativePasteboardImages.channel, (
              call,
            ) async {
              if (call.method == 'readImages') {
                if (!pasteboardImageAvailable) return <dynamic>[];
                return <dynamic>[
                  <String, dynamic>{'bytes': pngBytes, 'mimeType': 'image/png'},
                ];
              }
              return null;
            });

        final fake = FakeTransport();
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(SystemChannels.platform, null);
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(NativePasteboardImages.channel, null);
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
        expect(find.byKey(const Key('shell.composerField')), findsOneWidget);

        // Focus the composer and paste with Cmd+V -> image is staged as a thumbnail.
        await tester.tap(find.byKey(const Key('shell.composerField')));
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composerImageStaging')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composerImageRemove.0')),
          findsOneWidget,
        );

        // Removing the thumbnail clears the staging area.
        await tester.tap(find.byKey(const Key('shell.composerImageRemove.0')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composerImageRemove.0')),
          findsNothing,
        );

        // When the pasteboard has no image, Cmd+V falls back to clipboard text insertion.
        pasteboardImageAvailable = false;
        await Clipboard.setData(const ClipboardData(text: 'hello paste'));
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        final field = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.composerField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(field.controller.text, contains('hello paste'));

        // Paste an image again and send with text: the image rides along to instruct().
        // This must come last — once sent, the in-flight router card animates until the
        // ticket settles, so pumpAndSettle never returns afterwards.
        pasteboardImageAvailable = true;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composerImageRemove.0')),
          findsOneWidget,
        );
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'check this image',
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        // Not pumpAndSettle: the in-flight send card animates until the answer arrives.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(fake.lastInstructImages, isNotNull);
        expect(fake.lastInstructImages!.length, 1);
        expect(fake.lastInstructImages!.first.mimeType, 'image/png');
        // Staging clears after sending.
        expect(
          find.byKey(const Key('shell.composerImageRemove.0')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Person bubble polish: compact width on short quotes, cleaned quote markdown, top meta header, and in-bubble reaction pill',
      (tester) async {
        final fake = FakeTransport(
          initialConversation: const [
            ConversationItemView(
              id: 20,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              ticketId: 'T-201',
              status: 'ready',
              text: 'Fixed `5c37337` in **widget**',
              at: 1000,
            ),
            ConversationItemView(
              id: 21,
              speaker: 'person',
              author: 'alice',
              source: 'gui',
              ticketId: 'T-201',
              replyToId: 20,
              text: 'commit',
              at: 2000,
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-201',
              shortName: 't-201',
              title: 'Polish chat bubbles',
              role: 'coder',
              phase: TicketPhase.personReview,
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 800);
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

        final bubbleRect = tester.getRect(
          find.byKey(const Key('shell.conversation.21')),
        );
        final timeRect = tester.getRect(
          find.byKey(const Key('shell.conversation.time.21')),
        );
        final reactionRect = tester.getRect(
          find.byKey(const Key('shell.conversation.reaction.21')),
        );

        // Short quote + 'commit' shrinks naturally instead of stretching to 580px.
        expect(bubbleRect.width, lessThan(360));
        // Timestamp + hover actions sit cleanly below the bubble pill.
        expect(timeRect.top, greaterThanOrEqualTo(bubbleRect.bottom - 1));
        // Claimed role pill sits inside the bottom of the bubble without a border.
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.21')),
            matching: find.byKey(const Key('shell.conversation.reaction.21')),
          ),
          findsOneWidget,
        );
        expect(reactionRect.top, greaterThanOrEqualTo(bubbleRect.top));
        expect(reactionRect.bottom, lessThanOrEqualTo(bubbleRect.bottom));
        final reactionBox = tester.widget<Container>(
          find.byKey(const Key('shell.conversation.reaction.21')),
        );
        final reactionDec = reactionBox.decoration! as BoxDecoration;
        expect(reactionDec.border, isNull);
        expect(reactionDec.borderRadius, BorderRadius.circular(999));
        // Quote preview strips raw backticks & bold markers.
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.conversation.21')),
            matching: find.textContaining('Fixed 5c37337 in widget'),
          ),
          findsOneWidget,
        );
        // Detail icon button sits at the far right, after the copy button.
        final copyRect = tester.getRect(
          find.byKey(const Key('shell.conversation.copy.20')),
        );
        final openRect = tester.getRect(
          find.byKey(const Key('shell.conversation.openTicket.20')),
        );
        expect(openRect.left, greaterThanOrEqualTo(copyRect.right - 1));
      },
    );

    testWidgets(
      'Reply cards flatten nested progress/quote boxes and soften working borders in light/dark themes',
      (tester) async {
        const steps = [
          TicketActivity(
            id: 1,
            assignmentId: 'A-flat',
            kind: 'tool',
            text: 'Coder: ticket_context',
            at: 100,
          ),
          TicketActivity(
            id: 2,
            assignmentId: 'A-flat',
            kind: 'tool',
            text: 'Coder: bash',
            at: 200,
          ),
        ];

        // 1. MainSessionProgressView: live has no inner boxed Container; settled
        //    expanded uses a left-only hairline border.
        Widget wrapProgress({required bool live}) => MaterialApp(
          home: AppTheme(
            data: systemCjkDarkDesktopTheme,
            child: Scaffold(
              body: MainSessionProgressView(
                key: const ValueKey<String>('flat-progress'),
                scopeKey: 'flat',
                activities: steps,
                live: live,
                emptyLiveLabel: '执行中',
              ),
            ),
          ),
        );

        await tester.pumpWidget(wrapProgress(live: true));
        await tester.pump();
        final liveProgress = find.byKey(const Key('shell.routerProgress.flat'));
        expect(liveProgress, findsOneWidget);
        expect(
          find.descendant(of: liveProgress, matching: find.byType(Container)),
          findsNothing,
        );

        await tester.pumpWidget(wrapProgress(live: false));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.routerProgress.toggle.flat')),
        );
        await tester.pumpAndSettle();
        final settledProgress = find.byKey(
          const Key('shell.routerProgress.flat'),
        );
        final railContainers = tester.widgetList<Container>(
          find.descendant(
            of: settledProgress,
            matching: find.byType(Container),
          ),
        );
        expect(railContainers, hasLength(1));
        final railDecoration =
            railContainers.single.decoration! as BoxDecoration;
        expect(railDecoration.color, isNull);
        final railBorder = railDecoration.border! as Border;
        expect(railBorder.top, BorderSide.none);
        expect(railBorder.right, BorderSide.none);
        expect(railBorder.bottom, BorderSide.none);
        expect(railBorder.left, isNot(BorderSide.none));

        // 2. TelegramReplyQuote: transparent background at rest (no filled box).
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkDarkDesktopTheme,
              child: const Scaffold(
                body: TelegramReplyQuote(
                  quoteKey: Key('flat.quote'),
                  author: 'alice',
                  preview: '@superagent 把 shinner 动画时长调长些',
                  expandWidth: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final quoteAnimated = tester.widget<AnimatedContainer>(
          find
              .descendant(
                of: find.byKey(const Key('flat.quote')),
                matching: find.byType(AnimatedContainer),
              )
              .first,
        );
        final quoteDecoration = quoteAnimated.decoration! as BoxDecoration;
        expect(quoteDecoration.color, Colors.transparent);
        expect(quoteDecoration.border, isNull);

        // 3. LiveWorkingReplyCard: translucent working border in both dark & light themes.
        for (final fTheme in [
          systemCjkDarkDesktopTheme,
          systemCjkLightDesktopTheme,
        ]) {
          await tester.pumpWidget(
            MaterialApp(
              home: AppTheme(
                data: fTheme,
                child: const Scaffold(
                  body: Padding(
                    padding: EdgeInsets.all(16),
                    child: LiveWorkingReplyCard(
                      personItem: ConversationItemView(
                        id: 77,
                        speaker: 'person',
                        author: 'alice',
                        text: '把 shinner 动画时长调长些',
                        at: 1000,
                      ),
                      ticket: TicketSummary(
                        id: 'T-FLAT',
                        shortName: 't-flat',
                        title: '把 shinner 动画时长调长些',
                        role: 'Coder',
                        phase: TicketPhase.working,
                      ),
                      activities: steps,
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(milliseconds: 600));
          final workingCard = find.byKey(
            const Key('shell.conversation.workingReply.77'),
          );
          // Frameless design: no filled rounded reply card — the live progress
          // stream carries only a subtle 1.5px left hairline rail.
          final boxedCards = tester
              .widgetList<Container>(
                find.descendant(
                  of: workingCard,
                  matching: find.byType(Container),
                ),
              )
              .where((c) {
                final dec = c.decoration;
                return dec is BoxDecoration &&
                    dec.shape != BoxShape.circle &&
                    dec.border is Border &&
                    (dec.border! as Border).top.width == 1;
              })
              .toList();
          expect(boxedCards, isEmpty);
          final railContainers = tester
              .widgetList<Container>(
                find.descendant(
                  of: workingCard,
                  matching: find.byType(Container),
                ),
              )
              .where((c) {
                final dec = c.decoration;
                if (dec is! BoxDecoration || dec.border is! Border) {
                  return false;
                }
                final border = dec.border! as Border;
                return border.left.width == 1.5 &&
                    border.top == BorderSide.none &&
                    border.right == BorderSide.none &&
                    border.bottom == BorderSide.none;
              })
              .toList();
          expect(railContainers, hasLength(1));
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.conversation.workingStop.77')),
              matching: find.byIcon(LucideIcons.circleStop),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: find.byKey(const Key('shell.conversation.workingClose.77')),
              matching: find.byIcon(LucideIcons.circleCheck),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(of: workingCard, matching: find.text('停止')),
            findsNothing,
          );
          expect(
            find.descendant(of: workingCard, matching: find.text('结束')),
            findsNothing,
          );
        }

        // 4. Overflow toggle appears ONLY when text actually exceeds maxLines.
        const shortButOver120 =
            'API Error: 502 Devin: This model is no longer available for your account. Please switch to a different model. (HTTP 502). Try again soon.';
        final trulyLong = List.filled(24, '检查架构边界与异步状态同步细节').join('，');
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkDarkDesktopTheme,
              child: Scaffold(
                body: SizedBox(
                  width: 640,
                  child: MainSessionProgressView(
                    scopeKey: 'overflow-check',
                    activities: [
                      TicketActivity(
                        id: 1,
                        assignmentId: 'A-ov',
                        kind: 'text',
                        text: shortButOver120,
                        at: 10,
                      ),
                      TicketActivity(
                        id: 2,
                        assignmentId: 'A-ov',
                        kind: 'text',
                        text: trulyLong,
                        at: 20,
                      ),
                    ],
                    live: false,
                    emptyLiveLabel: '执行中',
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.routerProgress.toggle.overflow-check')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.routerProgress.stepToggle.1')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.routerProgress.stepToggle.2')),
          findsOneWidget,
        );

        // 5. Pending retry state surfaces without infinite spin when phase is idle + retryAt set.
        final retryAt = DateTime.now()
            .add(const Duration(minutes: 5))
            .millisecondsSinceEpoch;
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkDarkDesktopTheme,
              child: Scaffold(
                body: Padding(
                  padding: const EdgeInsets.all(16),
                  child: LiveWorkingReplyCard(
                    personItem: const ConversationItemView(
                      id: 88,
                      speaker: 'person',
                      author: 'alice',
                      text: '继续执行',
                      at: 1000,
                    ),
                    ticket: TicketSummary(
                      id: 'T-RETRY',
                      shortName: 't-retry',
                      title: '继续执行',
                      role: 'Coder',
                      phase: TicketPhase.idle,
                      retryAt: retryAt,
                      retryAttempt: 1,
                    ),
                    activities: steps,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.conversation.workingRetry.88')),
          findsOneWidget,
        );
        expect(find.textContaining('等待第 2 次重试'), findsOneWidget);
      },
    );

    testWidgets(
      'Direct messages sent inside TicketConversationView set to: ticketId and are filtered from main-session to: main queries',
      (tester) async {
        final fake = FakeTransport(
          echoRepliesToConversation: true,
          initialTickets: const [
            TicketSummary(
              id: 'T-ECHO',
              shortName: 't-echo',
              title: 'Ticket echo check',
              role: 'coder',
              phase: TicketPhase.ended,
              endedReason: 'ready',
            ),
          ],
          initialConversation: const [
            ConversationItemView(
              id: 1,
              speaker: 'person',
              author: 'alice',
              source: 'gui',
              ticketId: 'T-ECHO',
              text: 'Initial ask',
              at: 1000,
            ),
            ConversationItemView(
              id: 2,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              ticketId: 'T-ECHO',
              status: 'ready',
              text: 'Initial reply',
              at: 2000,
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 800);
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

        // 1. Reply from Main Session (via reply affordance on #2) -> to: 'main'.
        await tester.tap(find.byKey(const Key('shell.conversation.reply.2')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'from main session',
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(fake.calls, contains('reopen:T-ECHO:from main session'));
        expect(fake.replyTargets.last, 'main');
        expect(fake.conversationToFilters, everyElement('main'));
        expect(
          tester
              .element(find.byType(MaterialApp))
              .read<MainSessionBloc>()
              .state
              .conversationItems
              .any(
                (c) => c.speaker == 'person' && c.text == 'from main session',
              ),
          isTrue,
        );

        // 2. Open TicketConversationView and send directly inside the worker chat -> to: 'T-ECHO'.
        await tester.tap(
          find.byKey(const Key('shell.conversation.openTicket.2')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        fake.calls.clear();
        fake.replyTargets.clear();
        final panelField = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerField')),
        );
        final panelSend = find.descendant(
          of: find.byKey(const Key('shell.rightPanel.taskDetail')),
          matching: find.byKey(const Key('shell.composerSendButton')),
        );
        await tester.enterText(panelField, 'from worker chat');
        await tester.pump();
        await tester.tap(panelSend);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(fake.calls, contains('reply:T-ECHO:from worker chat'));
        expect(fake.replyTargets, ['T-ECHO']);
        expect(
          fake.currentConversation.any(
            (c) =>
                c.speaker == 'person' &&
                c.text == 'from worker chat' &&
                c.to == 'T-ECHO',
          ),
          isTrue,
        );
        expect(
          tester
              .element(find.byType(MaterialApp))
              .read<MainSessionBloc>()
              .state
              .conversationItems
              .any((c) => c.text == 'from worker chat'),
          isFalse,
        );
      },
    );

    testWidgets(
      'Eta Phase 1 (E1–E3): Composer routing bar, Inspector timing/effects bar, and inline retry card',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport(
          initialTickets: [
            const TicketSummary(
              id: 'T-ERR1',
              shortName: 't-err1',
              title: 'Unplaced build task',
              scope: 'acme/app',
              role: 'coder',
              phase: TicketPhase.personFailed,
              statusDetail: 'unplaced: no worker profile satisfies coder.high',
              canRetry: true,
            ),
          ],
          initialMessages: {
            'T-ERR1': const [
              TicketMessage(id: 1, body: 'Execution failed', at: 2000),
            ],
          },
          initialInputs: {
            'T-ERR1': const [
              TicketInput(
                id: 'trigger:t-err1',
                author: 'alice',
                source: 'gui',
                text: 'Run build check',
                at: 1000,
              ),
            ],
          },
        )..currentDefaultRole = 'coder';
        fake.runArchives['A-1'] = const TraceEntryView(
          seq: 2,
          at: 2000,
          kind: 'assignment.ended',
          assignmentId: 'A-1',
          data: {'durationMs': 5000},
          analysis: RunAnalysisView(
            timingBreakdown: RunTimingBreakdown(
              generationMs: 3000,
              readSearchMs: 600,
              commandMs: 1000,
              toolMs: 400,
              totalMs: 5000,
            ),
            effects: [
              RunEffectEntry(kind: 'fs.read', target: 'src/main.ts', count: 2),
              RunEffectEntry(
                kind: 'shell',
                target: 'npm test',
                failed: true,
                count: 1,
              ),
            ],
            steps: [
              RunStepEntry(index: 1, kind: 'thinking', label: '思考推理'),
              RunStepEntry(index: 2, kind: 'tool', label: 'Read src/main.ts'),
            ],
            stepCount: 2,
          ),
        );

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() {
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

        // E2: The collapsed composer routing trigger opens a popover menu of
        // role targets and inserts @role on selection.
        expect(
          find.byKey(const Key('shell.composer.routingBar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.routeTrigger')),
          findsOneWidget,
        );
        expect(find.text('自动分配'), findsOneWidget);
        expect(find.text('将由主会话自动分派'), findsNothing);
        // Menu items stay hidden until the trigger opens the popover.
        expect(
          find.byKey(const Key('shell.composer.routeRole.coder')),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('shell.composer.routeTrigger')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.routeAuto')),
          findsOneWidget,
        );
        final coderBtn = find.byKey(
          const Key('shell.composer.routeRole.coder'),
        );
        expect(coderBtn, findsOneWidget);
        await tester.tap(coderBtn);
        await tester.pumpAndSettle();
        final composerField = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.composerField')),
            matching: find.byType(EditableText),
          ),
        );
        expect(composerField.controller.text, '@coder ');

        // Open failed ticket -> inspect inline diagnostics for timing bar & effects,
        // and switch back to conversation tab for E3 inline retry card.
        await tester.tap(find.text('Unplaced build task').first);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.inspectorTab.execution')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.execution.mode.diagnostics')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.inspector.runTiming.A-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspector.runEffects.A-1')),
          findsOneWidget,
        );
        expect(find.textContaining('fs.read: src/main.ts ×2'), findsOneWidget);
        expect(find.textContaining('shell: npm test [失败]'), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.inspectorTab.tasks')));
        await tester.pumpAndSettle();

        // E3 inline retry card & retry button work directly inside Right Panel.
        expect(
          find.byKey(const Key('shell.ticket.statusActionCard')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.ticket.openExecutorsButton')),
          findsOneWidget,
        );

        // Tap inline retry button -> calls retry:T-ERR1.
        await tester.tap(find.byKey(const Key('shell.ticket.retryButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(fake.calls, contains('retry:T-ERR1'));
      },
    );

    testWidgets(
      'Status action card exposes inline Retry Fresh and Switch Executor actions on retrying tickets',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport(
          initialTickets: [
            TicketSummary(
              id: 'T-QUOTA1',
              shortName: 't-quota1',
              title: 'Quota paused ticket',
              scope: 'acme/app',
              role: 'coder',
              worker: const TicketWorker(
                profile: 'claude-primary',
                agent: 'claude',
                kind: 'work',
              ),
              phase: TicketPhase.idle,
              statusReason: 'retrying',
              statusDetail: 'Usage quota limit reached',
              retryAt: DateTime.now()
                  .add(const Duration(minutes: 45))
                  .millisecondsSinceEpoch,
              canRetry: true,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
          ],
          initialProfiles: const [
            FleetProfileView(
              id: 'claude-primary',
              agent: 'claude',
              providerKind: 'approved_saas',
              providerName: 'anthropic',
              model: 'claude-sonnet-4-5',
            ),
            FleetProfileView(
              id: 'codex-alt',
              agent: 'codex',
              providerKind: 'approved_saas',
              providerName: 'openai',
              model: 'gpt-5.3-codex',
            ),
          ],
        );

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() {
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

        await tester.tap(find.textContaining('Quota paused ticket').first);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.ticket.statusActionCard')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.ticket.retryOptionsButton')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.ticket.retryOptionsButton')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.ticket.retryFreshItem')),
          findsOneWidget,
        );
        expect(find.text('claude-primary（当前执行器）'), findsOneWidget);
        expect(find.text('切换至 codex-alt'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.ticket.retryProfile.codex-alt')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.ticket.retryProfile.codex-alt')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          fake.retryRequests,
          contains((ticketId: 'T-QUOTA1', fresh: true, profile: 'codex-alt')),
        );
      },
    );

    testWidgets(
      'Status action card renders direct Retry Fresh button when no profiles are configured',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport(
          initialTickets: [
            TicketSummary(
              id: 'T-QUOTA2',
              shortName: 't-quota2',
              title: 'Empty profiles retrying ticket',
              scope: 'acme/app',
              phase: TicketPhase.idle,
              statusReason: 'retrying',
              statusDetail: 'Usage quota limit reached',
              retryAt: DateTime.now()
                  .add(const Duration(minutes: 20))
                  .millisecondsSinceEpoch,
              canRetry: true,
              updatedAt: DateTime.now().millisecondsSinceEpoch,
            ),
          ],
          initialProfiles: const [],
        );

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() {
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

        await tester.tap(
          find.textContaining('Empty profiles retrying ticket').first,
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.ticket.retryOptionsButton')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          fake.retryRequests,
          contains((ticketId: 'T-QUOTA2', fresh: true, profile: null)),
        );
      },
    );

    testWidgets(
      'Eta Phase 1: Inspector shows honest empty state when run archive has no analysis',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport(
          initialTickets: [
            const TicketSummary(
              id: 'T-NOARCH',
              shortName: 't-noarch',
              title: 'Stopped early ticket',
              scope: 'acme/app',
              role: 'coder',
              phase: TicketPhase.personAnswer,
              statusReason: 'stopped',
              canRetry: true,
            ),
          ],
        );
        // A-1 returns no `analysis` and no `archive` field.
        fake.runArchives['A-1'] = const TraceEntryView(
          seq: 2,
          at: 2000,
          kind: 'assignment.ended',
          assignmentId: 'A-1',
          data: {'outcome': 'stopped'},
        );

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() {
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

        await tester.tap(find.text('Stopped early ticket').first);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.inspectorTab.execution')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.execution.mode.diagnostics')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.execution.runAnalysisEmpty.A-1')),
          findsOneWidget,
        );
        expect(find.textContaining('该次执行无运行留档'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.execution.reloadRunAnalysis.A-1')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Eta Phase 2 (E4): RoleEditorCard shows, toggles, and saves leadFirstAnswer and maxLeadAnswers',
      (tester) async {
        RoleView? saved;
        const initial = RoleView(
          name: 'coder',
          prompt: 'Write clean code',
          providerKind: 'approved_saas',
          providerName: 'anthropic',
          modelId: 'claude-opus-5-5',
          workers: ['w-coder'],
          collaboration: 'delegate',
          leadFirstAnswer: true,
          maxLeadAnswers: 3,
        );
        final gov = GovernanceState(
          roles: const [initial],
          profiles: const [
            FleetProfileView(
              id: 'w-coder',
              agent: 'claude_code',
              providerKind: 'approved_saas',
              providerName: 'anthropic',
              model: 'claude-opus-5-5',
              satisfies: ['coder.high'],
            ),
          ],
        );

        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: SingleChildScrollView(
                  child: RoleEditorCard(
                    gov: gov,
                    initialRole: initial,
                    onCancel: () {},
                    onSave: (role, _) => saved = role,
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.roles.leadFirstSwitch')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.roles.maxLeadAnswersSelect')),
          findsOneWidget,
        );

        // Save unchanged -> echoes leadFirstAnswer=true and maxLeadAnswers=3.
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.saveButton')));
        await tester.pumpAndSettle();
        expect(saved?.leadFirstAnswer, isTrue);
        expect(saved?.maxLeadAnswers, 3);

        // Toggle off -> hides maxLeadAnswersSelect and saves leadFirstAnswer=false.
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.leadFirstSwitch')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.leadFirstSwitch')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.roles.maxLeadAnswersSelect')),
          findsNothing,
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.roles.saveButton')),
        );
        await tester.tap(find.byKey(const Key('shell.roles.saveButton')));
        await tester.pumpAndSettle();
        expect(saved?.leadFirstAnswer, isFalse);
        expect(saved?.maxLeadAnswers, isNull);
      },
    );

    testWidgets(
      'Eta Phase 2 (E5 & E6): Inspector Context & Deliverables tabs, desktop resize handles, and Minimap/Auto-Archive settings',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-E56',
              shortName: 'export-csv',
              title: 'Export CSV feature',
              role: 'coder',
              phase: TicketPhase.ended,
            ),
          ],
        );
        fake.currentDeliverables = const [
          DeliverableView(
            reportId: 77,
            ticketId: 'T-E56',
            assignmentId: 'A-77',
            role: 'coder',
            status: 'ready',
            title: 'CSV Export Deliverable',
            body: 'Streaming CSV export is ready.',
            links: ['https://example.com/csv'],
            pr: 'https://github.com/acme/app/pull/77',
            at: 3000,
          ),
        ];

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        tester.view.physicalSize = const Size(1400, 960);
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
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        // Desktop left resize handle is mounted in expanded layout.
        expect(find.byKey(const Key('shell.leftResizeHandle')), findsOneWidget);

        // Open ticket T-E56 in Work inline TicketInspectorPane and also open Right Dock resize handle.
        layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.card.T-E56')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.add.context')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.rightResizeHandle')),
          findsOneWidget,
        );
        // Context tab is now on-demand inside the unified Right Dock.
        final rightDock = find.byKey(const Key('shell.rightInspector'));
        expect(
          find.descendant(
            of: rightDock,
            matching: find.byKey(const Key('shell.rightDock.activeContext')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: rightDock,
            matching: find.byKey(const Key('shell.inspector.contextTab')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: rightDock,
            matching: find.byKey(
              const Key('shell.inspector.contextZone.adaptive'),
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: rightDock,
            matching: find.byKey(
              const Key('shell.inspector.contextCacheBadge'),
            ),
          ),
          findsOneWidget,
        );

        // Expand Stable section -> shows text preview.
        await tester.tap(
          find.descendant(
            of: rightDock,
            matching: find.byKey(
              const Key('shell.inspector.contextSection.stable.base'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Protocol rules.'), findsWidgets);

        // Switch back to Ticket tab -> Artifacts tab shows compact Artifact row.
        await tester.tap(find.byKey(const Key('shell.rightDock.tab.ticket')));
        await tester.pumpAndSettle();

        // Switch to Artifacts tab -> compact Artifact row appears, tapping opens ArtifactDetailDialog.
        await tester.tap(find.byKey(const Key('shell.inspectorTab.artifacts')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightPanel.taskArtifactsTab')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspector.deliverable.77')),
          findsOneWidget,
        );
        expect(find.text('CSV Export Deliverable'), findsOneWidget);
        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.77')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.artifactDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.artifactDialog.close')));
        await tester.pumpAndSettle();

        // Open Appearance & Hub Service Settings -> Minimap switch & Auto-Archive selector present.
        layoutCubit.openSettings(NavSection.appearance);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.settings.minimapSwitch')),
          findsOneWidget,
        );
        layoutCubit.selectSection(NavSection.hubService);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.settings.autoArchiveSelect')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'ConversationMinimap renders turn dots, shows Antigravity hover preview card, and jumps to off-screen messages without toast error',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final items = <ConversationItemView>[];
        var nextId = 1;
        for (var turn = 1; turn <= 10; turn++) {
          items.add(
            ConversationItemView(
              id: nextId++,
              speaker: 'person',
              author: 'alice',
              text: 'Turn $turn prompt: implement feature #$turn with details',
              at: 1700000000000 + turn * 60000,
            ),
          );
          items.add(
            ConversationItemView(
              id: nextId++,
              speaker: 'role',
              author: 'coder',
              role: 'coder',
              text:
                  'Turn $turn reply: completed feature #$turn.\n'
                  'Line 2 of detailed summary for turn $turn.\n'
                  'Line 3 of detailed summary for turn $turn.\n'
                  'Line 4 of detailed summary for turn $turn.\n'
                  'Line 5 of detailed summary for turn $turn.\n'
                  'Line 6 of detailed summary for turn $turn.',
              at: 1700000030000 + turn * 60000,
            ),
          );
        }

        final fake = FakeTransport(initialConversation: items);
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        layoutCubit.setConversationMinimapEnabled(true);

        tester.view.physicalSize = const Size(1400, 760);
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
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        // Minimap renders 1 dot per turn (10 dots), not 20 bars.
        expect(
          find.byKey(const Key('shell.conversation.minimap')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.conversation.minimap.conv-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.conversation.minimap.conv-2')),
          findsNothing,
        );

        // Turn 1 is initially scrolled off-screen (lazy sliver unmounted).
        expect(
          find.textContaining('Turn 1 prompt: implement feature #1'),
          findsNothing,
        );

        // Hover over Turn 1 dot -> floating preview card displays prompt, reply, and "1 of 10".
        final gesture = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        addTearDown(gesture.removePointer);
        await gesture.addPointer(location: Offset.zero);
        await tester.pump();
        await gesture.moveTo(
          tester.getCenter(
            find.byKey(const Key('shell.conversation.minimap.conv-1')),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.conversation.minimap.preview')),
          findsOneWidget,
        );
        expect(find.text('第 1 / 10 轮'), findsOneWidget);
        expect(
          find.textContaining('Turn 1 prompt: implement feature #1'),
          findsOneWidget,
        );
        expect(
          find.textContaining('Turn 1 reply: completed feature #1.'),
          findsOneWidget,
        );

        // Click Turn 1 dot -> seeks to off-screen message, mounts it, and shows NO error toast.
        await tester.tap(
          find.byKey(const Key('shell.conversation.minimap.conv-1')),
        );
        await tester.pumpAndSettle();

        expect(find.text('未在当前记录中找到被引用的消息'), findsNothing);
        expect(
          find.textContaining('Turn 1 prompt: implement feature #1'),
          findsWidgets,
        );
      },
    );

    testWidgets(
      'Inspector Runs tab displays solo direct role executions alongside worker runs with computed duration',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-SOLO1',
              shortName: 'solo-runs',
              title: 'Solo direct runs test',
              role: 'Coder',
              phase: TicketPhase.ended,
            ),
          ],
        );
        fake.ticketTraces['T-SOLO1'] = const [
          TraceEntryView(
            seq: 10,
            at: 1700000000000,
            kind: 'assignment.ended',
            assignmentId: 'A-work-1',
            data: {
              'outcome': 'error',
              'failure': 'transient',
              'durationMs': 5000,
            },
          ),
          TraceEntryView(
            seq: 11,
            at: 1700000010000,
            kind: 'role.dispatched',
            data: {'role': 'Coder', 'kind': 'followup'},
          ),
          TraceEntryView(
            seq: 12,
            at: 1700000025000,
            kind: 'role.reported',
            assignmentId: 'A-solo-99',
            data: {'role': 'Coder', 'status': 'ready', 'direct': true},
          ),
        ];

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        tester.view.physicalSize = const Size(1400, 900);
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
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Solo direct runs test').first);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.inspectorTab.execution')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.execution.mode.diagnostics')),
        );
        await tester.pumpAndSettle();

        expect(find.text('执行记录与副作用 (2)'), findsAtLeastNWidgets(1));
        expect(find.textContaining('A-work-1'), findsOneWidget);
        expect(find.text('角色直接执行 · Coder · A-solo-99'), findsOneWidget);
        expect(
          find.textContaining('角色: Coder · 状态: ready · 耗时: 15 秒'),
          findsOneWidget,
        );
        expect(find.text('由角色直接执行完成，无独立执行器运行留档'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.execution.loadRunAnalysis.A-solo-99')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.execution.runAnalysisEmpty.A-solo-99')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'Eta Phase 3 (E7): CronStage creates, previews next runs, triggers run-now, toggles, and deletes jobs',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        fake.currentCronJobs = [
          const CronJobView(
            job: 'daily-digest',
            enabled: true,
            prompt: 'Summarize morning updates',
            at: ['09:00'],
          ),
        ];

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        tester.view.physicalSize = const Size(1400, 900);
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
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.nav.cron')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.nav.cron')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.cronStage')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.cron.item.daily-digest')),
          findsOneWidget,
        );

        // Trigger run-now from list tile and confirm dialog.
        await tester.tap(
          find.byKey(const Key('shell.cron.runNow.daily-digest')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('cron/run-now:daily-digest'));

        // Open detail view to verify next-runs preview, then go back to list.
        await tester.tap(find.byKey(const Key('shell.cron.item.daily-digest')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.cron.nextRunsPreview')),
          findsOneWidget,
        );
        expect(find.textContaining('1. '), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.cron.detail.back')));
        await tester.pumpAndSettle();

        // Create a new custom Cron job.
        await tester.tap(find.byKey(const Key('shell.cron.newButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.cron.nameField')),
          'ci-watch',
        );
        await tester.enterText(
          find.byKey(const Key('shell.cron.promptField')),
          'Check nightly CI failures',
        );
        await tester.tap(find.byKey(const Key('shell.cron.mode.expression')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.cron.exprField')),
          '30 8 * * 1-5',
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.saveButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.saveButton')));
        await tester.pumpAndSettle();

        expect(fake.calls, contains('cron/save:ci-watch'));
        expect(
          find.byKey(const Key('shell.cron.item.ci-watch')),
          findsOneWidget,
        );

        // Open ci-watch detail and delete via shared confirmation dialog (cancel first, then confirm).
        await tester.tap(find.byKey(const Key('shell.cron.item.ci-watch')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.deleteButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.deleteButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.confirmDialog.cancel')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.cron.confirmDeleteButton')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(fake.calls, isNot(contains('cron/delete:ci-watch')));
        expect(
          find.byKey(const Key('shell.cron.detail.ci-watch')),
          findsOneWidget,
        );

        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.deleteButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.deleteButton')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.cron.confirmDeleteButton')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('cron/delete:ci-watch'));
        expect(find.byKey(const Key('shell.cron.item.ci-watch')), findsNothing);
      },
    );

    testWidgets(
      'Eta Phase 3 (E8): SkillsStage browses files with frontmatter and ExecutorsSection displays runtime probe bar',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        fake.currentSkills = const [
          LocalSkillSummaryView(
            name: 'local/tdd',
            version: 'sha256:1234567890ab',
            bind: 'always',
            description: 'Red-green-refactor workflow',
            files: ['SKILL.md', 'refs/tips.md'],
          ),
          LocalSkillSummaryView(
            name: 'local/review',
            version: 'sha256:abcdef123456',
            bind: 'match',
            whenCapability: 'reviewer.readonly',
            description: 'Code review checklist',
            files: ['SKILL.md'],
          ),
        ];
        fake.skillFiles['local/tdd:SKILL.md'] = '---\nname: tdd\ndescription: Red-green-refactor workflow\n---\n# TDD Workflow\nAlways write a failing test first.';
        fake.skillFiles['local/tdd:refs/tips.md'] =
            '# Extra Tips\nKeep tests fast.';

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        tester.view.physicalSize = const Size(1400, 900);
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
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        // Open Skills stage -> shows both skills, loads SKILL.md, toggles frontmatter, switches file.
        layoutCubit.openSettings(NavSection.skills);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.skillsStage')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.skills.item.local/tdd')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.skills.item.local/review')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.skills.frontmatterToggle')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.skills.frontmatterToggle')),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('name: tdd'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.skills.file.refs/tips.md')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('skills/file:local/tdd:refs/tips.md'));

        // Filter by match using structured query -> only local/review visible.
        await tester.enterText(
          find.byKey(const Key('shell.skills.searchField')),
          'bind:match',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.skills.item.local/tdd')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.skills.item.local/review')),
          findsOneWidget,
        );

        // Reload skills button triggers skills/reload.
        await tester.tap(find.byKey(const Key('shell.skills.reloadButton')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('skills/reload'));

        // Open Executors stage -> runtime probe bar auto-probes and shows Claude Code v2.1.0 & Codex unavailable.
        layoutCubit.openSettings(NavSection.executors);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.executors.runtimeProbeBar')),
          findsOneWidget,
        );
        expect(find.text('Claude Code v2.1.0'), findsOneWidget);
        expect(find.text('Codex 未检测到'), findsOneWidget);
        expect(find.text('Pi v0.9.5'), findsOneWidget);

        // Open Roles stage (NavSection.fleet) -> create role editor shows skills multi-select.
        layoutCubit.openSettings(NavSection.fleet);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.roles.openEditorButton')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.roles.skillsSelect')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Eta Phase 3 (E9): BoardStage switches kanban/list/deps views, toggles token usage, starts backlog ticket, and creates task via modal',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-301',
              shortName: 't-301',
              title: 'Build schema',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.ended,
              blocks: ['T-302'],
              usageSummary: TicketUsageSummary(
                totalTokens: 15400,
                costUsd: 0.05,
              ),
            ),
            TicketSummary(
              id: 'T-302',
              shortName: 't-302',
              title: 'Build UI',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.idle,
              statusReason: 'backlog',
              dependsOn: ['T-301'],
            ),
          ],
        );

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        tester.view.physicalSize = const Size(1400, 900);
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
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);
        expect(find.byKey(const Key('shell.board.tokens.T-301')), findsNothing);

        // Toggle token & cost visibility via 视图 popover.
        await tester.tap(
          find.byKey(const Key('shell.board.viewOptionsButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.toggleTokens')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.tokens.T-301')),
          findsOneWidget,
        );

        // Switch to List view -> both rows visible.
        await tester.tap(find.byKey(const Key('shell.board.view.list')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.board.listView')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.board.list.row.T-301')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.list.row.T-302')),
          findsOneWidget,
        );

        // Unified Work stage exposes all 4 modes: Kanban, List, Plans, Deps.
        expect(find.byKey(const Key('shell.board.view.plans')), findsOneWidget);
        expect(find.byKey(const Key('shell.board.view.deps')), findsOneWidget);

        // Open + 新建任务 modal, fill prompt, choose 先放积压, and submit.
        await tester.tap(find.byKey(const Key('shell.board.createTaskButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.board.create.promptField')),
          'Write release notes',
        );
        await tester.tap(
          find.byKey(const Key('shell.board.create.mode.backlog')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.board.create.submitButton')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('instruct:Write release notes'));
        expect(fake.calls, contains('instruct-start:backlog'));

        // Work header has no ← 返回对话 back arrow, and clicking a board card opens
        // the unified 4-tab inline TicketInspectorPane inside BoardStage.
        expect(find.byKey(const Key('shell.nav.workbench')), findsNothing);
        await tester.tap(find.byKey(const Key('shell.board.view.kanban')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.card.T-301')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
        expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.inspectorTab.tasks')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspectorTab.execution')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspectorTab.artifacts')),
          findsOneWidget,
        );
        // Duplicate Context tab moved out of TicketInspectorPane to Right Dock.
        expect(
          find.byKey(const Key('shell.inspectorTab.context')),
          findsNothing,
        );
        await tester.tap(find.byKey(const Key('shell.inspectorTab.artifacts')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightPanel.taskArtifactsTab')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.rightDock.close.ticket')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);
        expect(find.byKey(const Key('shell.ticketInspector')), findsNothing);

        // Switch to Dependency Graph mode directly inside Work stage -> 2 layers (T-301 -> T-302).
        await tester.tap(find.byKey(const Key('shell.board.view.deps')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.board.depsView')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.board.deps.layer.0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.deps.layer.1')),
          findsOneWidget,
        );

        // Start backlog ticket T-302 directly from Work dependency graph.
        await tester.tap(find.byKey(const Key('shell.board.start.T-302')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('tickets/start:T-302'));

        // Clicking a dependency node opens the ticket in inline TicketInspectorPane.
        await tester.tap(find.byKey(const Key('shell.board.deps.card.T-301')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rightPanel.taskDetail')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'BoardStage ticket inspection keeps Right Dock multi-tab files accessible without modal blocking',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-401',
              shortName: 't-401',
              title: 'Unified inspector ticket',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.ended,
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        tester.view.physicalSize = const Size(1600, 1000);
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
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.board.card.T-401')));
        await tester.pumpAndSettle();

        // Inline TicketInspectorPane opens with all 4 tabs while Right Dock remains accessible.
        expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.inspectorTab.tasks')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspectorTab.execution')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspectorTab.artifacts')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspectorTab.context')),
          findsNothing,
        );

        // Add a Files tab, then open Active Context from `+` menu without losing T-401.
        await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.add.files')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.add.context')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.tab.ticket')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightPanel.taskDetail')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);
      },
    );

    testWidgets(
      'Right Workspace Panel: Main Session Overview (tasks/artifacts/roles/context), side-panel task detail with quick reply, Artifact modal, and Execution Log modal',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'acme/app',
              kind: 'git',
              gitUrl: 'https://github.com/acme/app.git',
            ),
          ],
        );
        fake.currentDeliverables = const [
          DeliverableView(
            reportId: 88,
            ticketId: 'T-101',
            ticketTitle: 'Fix cumulative usage',
            assignmentId: 'A-1',
            role: 'coder',
            status: 'ready',
            title: 'Usage Accounting Report',
            body: '## Summary\nFixed cumulative token accounting.',
            links: ['https://example.com/report'],
            pr: 'https://github.com/acme/app/pull/88',
            at: 2500,
          ),
        ];

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        tester.view.physicalSize = const Size(1400, 900);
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
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        // 1. Desktop 3-column layout: Left Sidebar places global nav above the Project Switcher
        // and project-scoped views (计划 / 看板) below it.
        // The Right Workspace Panel starts collapsed by default — open it for
        // the task/artifact interactions below.
        layoutCubit.openInspector();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.routerStage')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.sidebar.projectSwitcher')),
          findsNothing,
        );
        final switcherFinder = find.byKey(
          const Key('shell.header.projectScopeSelector'),
        );
        expect(switcherFinder, findsOneWidget);
        expect(find.byKey(const Key('shell.nav.welcome')), findsNothing);
        expect(
          tester.getRect(find.byKey(const Key('shell.routerEntryTile'))).bottom,
          lessThanOrEqualTo(
            tester.getRect(find.byKey(const Key('shell.nav.work'))).top,
          ),
        );
        expect(
          tester.getRect(find.byKey(const Key('shell.nav.work'))).bottom,
          lessThanOrEqualTo(
            tester.getRect(find.byKey(const Key('shell.nav.cron'))).top,
          ),
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.nav.work')),
            matching: find.text('3'),
          ),
          findsOneWidget,
        );
        await tester.tap(switcherFinder);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.header.projectScope.all')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.projectScope.acme/app')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.projectScope.manageProjects')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.leftSidebar')),
            matching: find.byKey(const Key('shell.ticketTile.T-101')),
          ),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.rightDock.launcher')),
          findsOneWidget,
        );

        // 1b. Selecting a project via Top Header Scope Selector updates Work count.
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.acme/app')),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: switcherFinder,
            matching: find.textContaining('acme/app'),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.nav.work')),
            matching: find.text('2'),
          ),
          findsOneWidget,
        );
        await tester.tap(switcherFinder);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.all')),
        );
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.nav.work')),
            matching: find.text('3'),
          ),
          findsOneWidget,
        );

        // One-click clear button resets back to 全部项目 without opening the menu.
        await tester.tap(switcherFinder);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.acme/app')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.clear')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.header.projectScope.clear')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.header.projectScope.all')),
          findsNothing,
        );

        // 1c. Closing Right Dock while needsPerson > 0 surfaces header pill; tapping it navigates to Work stage.
        await tester.tap(
          find.byKey(const Key('shell.closeRightInspectorButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.rightInspector')), findsNothing);
        expect(
          find.byKey(const Key('shell.header.needsPersonPill')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.header.needsPersonPill')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.boardStage')), findsOneWidget);

        // 2. Click T-101 on Work board -> opens inline 4-tab TicketInspectorPane.
        await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.ticketInspector')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rightPanel.taskDetail')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.taskMeta')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.taskActions')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.rightPanel.conclusiveChat')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.inspectorTab.roles')), findsNothing);

        // 3. Send a reply from the inline TicketInspectorPane composer.
        await tester.enterText(
          find.descendant(
            of: find.byKey(const Key('shell.rightPanel.taskDetail')),
            matching: find.byKey(const Key('shell.composerField')),
          ),
          'Looks great, ship it!',
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.descendant(
            of: find.byKey(const Key('shell.rightPanel.taskDetail')),
            matching: find.byKey(const Key('shell.composerSendButton')),
          ),
        );
        await tester.pumpAndSettle();
        expect(fake.calls, contains('reply:T-101:Looks great, ship it!'));

        // 4. Switch to inline Execution tab -> Diagnostics mode shows trace timeline.
        await tester.tap(find.byKey(const Key('shell.inspectorTab.execution')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.execution.mode.diagnostics')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.execution.diagnosticsTab')),
          findsOneWidget,
        );
        await tester.ensureVisible(
          find.byKey(const Key('shell.execution.trace.1')),
        );
        expect(
          find.byKey(const Key('shell.execution.trace.1')),
          findsOneWidget,
        );

        // 5. Switch to Task Artifacts tab -> opens ArtifactDetailDialog for T-101 deliverable.
        await tester.tap(find.byKey(const Key('shell.inspectorTab.artifacts')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightPanel.taskArtifactsTab')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.inspector.deliverable.88')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.artifactDialog')), findsOneWidget);
        expect(find.text('Usage Accounting Report'), findsWidgets);
        await tester.tap(find.byKey(const Key('shell.artifactDialog.close')));
        await tester.pumpAndSettle();

        // 6. Close button dismisses ticket tab cleanly.
        await tester.tap(find.byKey(const Key('shell.rightDock.close.ticket')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.ticketInspector')), findsNothing);
      },
    );

    testWidgets(
      'Right Workspace Panel mounts cleanly when resizing from medium to expanded with no selected ticket',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport(
          initialTickets: const [],
          initialConversation: const [],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);
        tester.view.physicalSize = const Size(900, 760);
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
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        layoutCubit.openInspector();
        await tester.pump();
        expect(layoutCubit.state.rightInspectorOpen, isTrue);

        tester.view.physicalSize = const Size(1440, 900);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.rightInspector')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rightPanel.taskDetail')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.rightDock.launcher')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.rightDock.launch.context')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.rightDock.activeContext')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.inspector.contextTab')),
          findsOneWidget,
        );
      },
    );
  });

  testWidgets(
    'router empty state renders the welcome screen and starter pills prefill the composer',
    (tester) async {
      final fake = FakeTransport(
        initialTickets: const [],
        initialConversation: const [],
        initialProjects: const [
          ProjectView(
            name: 'superagent',
            kind: 'local',
            path: '/tmp/superagent',
          ),
        ],
      );
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final layoutCubit = ShellLayoutCubit();
      tester.view.physicalSize = const Size(1280, 800);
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

      // Centered welcome screen with the editorial greeting and starter pills.
      expect(find.byKey(const Key('shell.routerWelcome')), findsOneWidget);
      expect(find.text('今天想让团队推进什么？'), findsOneWidget);
      expect(find.text('在 superagent 中推进任务'), findsOneWidget);
      expect(find.text('规划一个新功能'), findsOneWidget);
      expect(find.text('帮我查看当前所有进行中的任务进展'), findsOneWidget);

      // Tapping a project starter pill prefills the composer with the mention.
      await tester.tap(find.text('在 superagent 中推进任务'));
      await tester.pumpAndSettle();
      final composerField = tester.widget<EditableText>(
        find.descendant(
          of: find.byKey(const Key('shell.composerField')),
          matching: find.byType(EditableText),
        ),
      );
      expect(composerField.controller.text, '@superagent ');
    },
  );

  group('M1 Right Dock multi-tab container & monospace font settings', () {
    Future<(ConnectionBloc, ShellLayoutCubit, RightDockCubit)> pumpShell(
      WidgetTester tester, {
      FakeTransport? fake,
      ShellLayoutCubit? layoutCubit,
    }) async {
      final transport = fake ?? FakeTransport();
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => transport,
      );
      final layout = layoutCubit ?? ShellLayoutCubit();
      late RightDockCubit dock;
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        bloc.close();
        layout.close();
        dock.close();
      });
      final terminalRegistry = TerminalSessionRegistry(
        connection: bloc,
        adapterFactory: FakeTerminalEmulatorAdapter.new,
      );
      addTearDown(terminalRegistry.dispose);
      dock = RightDockCubit(
        connection: bloc,
        onTabClosed: (tab) => terminalRegistry.disposeTabById(tab.id),
        onReset: (tabs) =>
            terminalRegistry.disposeAllByIds(tabs.map((t) => t.id)),
      );
      await tester.pumpWidget(
        SuperAgentGuiApp(
          connectionBloc: bloc,
          layoutCubit: layout,
          rightDockCubit: dock,
          terminalSessionRegistry: terminalRegistry,
        ),
      );
      await tester.pumpAndSettle();
      bloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'alice-token',
        ),
      );
      await tester.pumpAndSettle();
      // The right inspector starts collapsed by default; the dock tests all
      // interact with it, so open it up front.
      layout.openInspector();
      await tester.pumpAndSettle();
      return (bloc, layout, dock);
    }

    testWidgets(
      'renders pinned workspace tab, adds files/terminal tabs, keeps them across collapse',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'superagent',
              kind: 'local',
              path: '/Users/alice/Documents/projects/superagent',
            ),
          ],
        );
        final (_, layout, dock) = await pumpShell(tester, fake: fake);

        // Default: exactly one shell.rightInspector showing the launcher menu.
        expect(find.byKey(const Key('shell.rightInspector')), findsOneWidget);
        expect(find.byKey(const Key('shell.rightDock.tabBar')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.rightDock.launcher')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.closeRightInspectorButton')),
          findsOneWidget,
        );

        // Open the + menu and add a files tab.
        await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.add.files')));
        await tester.pumpAndSettle();
        expect(dock.state.tabs.length, 1);
        expect(dock.state.activeTab?.kind, RightPanelTabKind.files);
        expect(
          dock.state.activeTab?.rootPath,
          '/Users/alice/Documents/projects/superagent',
        );
        expect(dock.state.activeTab?.projectName, 'superagent');
        expect(
          find.byKey(const Key('shell.fileBrowser.rootSelector')),
          findsOneWidget,
        );

        // Add a second files tab and a terminal tab: disambiguated titles.
        await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.add.files')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.add.terminal')));
        await tester.pumpAndSettle();
        expect(dock.state.tabs.length, 3);
        expect(dock.state.terminalTabCount, 1);
        expect(dock.state.activeTab?.kind, RightPanelTabKind.terminal);
        expect(find.byKey(const Key('shell.terminal.toolbar')), findsOneWidget);
        // Both files tabs share the same context: their titles must differ.
        final filesTabs = dock.state.tabs
            .where((t) => t.kind == RightPanelTabKind.files)
            .toList();
        final labels = resolveRightPanelTabLabels(dock.state.tabs);
        expect(
          labels[filesTabs[0].id]!.title,
          isNot(labels[filesTabs[1].id]!.title),
        );

        // Switching back to Active Context hides the terminal placeholder.
        dock.openContextTab();
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.tab.context')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.terminal.toolbar')), findsNothing);
        expect(
          find.byKey(const Key('shell.rightDock.activeContext')),
          findsOneWidget,
        );

        // Collapse the right panel and reopen: tabs are preserved.
        await tester.tap(
          find.byKey(const Key('shell.closeRightInspectorButton')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.rightInspectorOpen, isFalse);
        expect(find.byKey(const Key('shell.rightInspector')), findsNothing);
        await tester.tap(
          find.byKey(const Key('shell.toggleRightInspectorButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.rightInspector')), findsOneWidget);
        expect(dock.state.tabs.length, 4);
        expect(find.byKey(const Key('shell.rightDock.tabBar')), findsOneWidget);

        // Wide toggle widens the panel so every tab chip is laid out.
        await tester.tap(
          find.byKey(const Key('shell.rightDock.wideToggleButton')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.rightInspectorWide, isTrue);

        // Close a files tab through its x button.
        final filesTabId = filesTabs[1].id;
        await tester.tap(find.byKey(Key('shell.rightDock.close.$filesTabId')));
        await tester.pumpAndSettle();
        expect(dock.state.tabById(filesTabId), isNull);
        expect(dock.state.tabs.length, 3);
      },
    );

    testWidgets(
      'needsPerson pill navigates to Work stage without disturbing dock',
      (tester) async {
        final (_, layout, dock) = await pumpShell(tester);
        dock.openFilesTab(rootPath: '/tmp/x');
        await tester.pumpAndSettle();
        expect(dock.state.activeTab?.kind, RightPanelTabKind.files);

        // Tapping the needs-person pill navigates to the unified Work stage
        // without disturbing the Right Dock tabs.
        expect(
          find.byKey(const Key('shell.header.needsPersonPill')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const Key('shell.header.needsPersonPill')));
        await tester.pumpAndSettle();
        expect(layout.state.section, NavSection.work);
      },
    );

    testWidgets('non-admin user cannot create terminal tabs', (tester) async {
      final fake = FakeTransport(
        user: const HubUser(login: 'bob', admin: false),
      );
      await pumpShell(tester, fake: fake);
      await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
      await tester.pumpAndSettle();
      final terminalFinder = find.byKey(
        const Key('shell.rightDock.add.terminal'),
      );
      final terminalItem = tester.widget<GestureDetector>(terminalFinder);
      expect(terminalItem.onTap, isNull);
      final terminalSem = tester.widget<Semantics>(
        find
            .ancestor(
              of: terminalFinder,
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.button == true,
              ),
            )
            .first,
      );
      expect(terminalSem.properties.enabled, isFalse);
      expect(
        find.descendant(of: terminalFinder, matching: find.text('仅管理员可用')),
        findsOneWidget,
      );
      // Files tab still available for non-admin.
      final filesFinder = find.byKey(const Key('shell.rightDock.add.files'));
      final filesSem = tester.widget<Semantics>(
        find
            .ancestor(
              of: filesFinder,
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.button == true,
              ),
            )
            .first,
      );
      expect(filesSem.properties.enabled, isTrue);
    });

    testWidgets(
      'settings page renders and updates monospace font family/size with live preview',
      (tester) async {
        final (_, layout, _) = await pumpShell(tester);
        layout.openSettings(NavSection.appearance);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.settings.monoFontSelect')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.settings.monoFontPreview')),
          findsOneWidget,
        );
        expect(find.text('const ok = "中文对齐 0O1lI -> =>";'), findsOneWidget);

        // Selecting a real/preset family from the dropdown updates the cubit.
        await tester.tap(
          find.byKey(const Key('shell.settings.monoFontSelect')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('JetBrains Mono').last);
        await tester.pumpAndSettle();
        expect(layout.state.monoFontFamily, 'JetBrains Mono');

        // Size stepper.
        expect(layout.state.monoFontSize, defaultMonoFontSize);
        await tester.tap(
          find.byKey(const Key('shell.settings.monoFontSizeIncrease')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.monoFontSize, defaultMonoFontSize + 1);
        await tester.tap(
          find.byKey(const Key('shell.settings.monoFontSizeDecrease')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.monoFontSize, defaultMonoFontSize);

        // Reset restores defaults.
        await tester.tap(
          find.byKey(const Key('shell.settings.monoFontResetButton')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.monoFontFamily, isNull);
        expect(layout.state.monoFontSize, defaultMonoFontSize);
      },
    );

    testWidgets('disconnect resets dynamic tabs in the dock UI', (
      tester,
    ) async {
      final (bloc, _, dock) = await pumpShell(tester);
      dock.openFilesTab(rootPath: '/tmp/x');
      dock.openTerminalTab(cwd: '/tmp/x');
      await tester.pumpAndSettle();
      expect(dock.state.tabs.length, 2);

      bloc.add(const ConnectionDisconnected());
      await tester.pumpAndSettle();
      expect(dock.state.tabs, isEmpty);
      expect(dock.state.activeTabId, isEmpty);
    });

    testWidgets(
      'file browser tab lists entries, previews text/markdown/binary, inserts mentions, opens terminal and syncs dock title',
      (tester) async {
        const projPath = '/Users/alice/Documents/projects/superagent';
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(name: 'superagent', kind: 'local', path: projPath),
          ],
        );
        fake.onReadFile = (path) {
          if (path == '$projPath/README.md') {
            return const FsFilePreviewView(
              path: '$projPath/README.md',
              name: 'README.md',
              sizeBytes: 128,
              kind: 'text',
              encoding: 'utf8',
              content: '# Hello\n\nsome **markdown** body\n',
            );
          }
          if (path == '$projPath/src/hub.ts') {
            return const FsFilePreviewView(
              path: '$projPath/src/hub.ts',
              name: 'hub.ts',
              sizeBytes: 2048,
              kind: 'text',
              encoding: 'utf8',
              content: 'export const answer = 42;\n',
            );
          }
          if (path.endsWith('.bin')) {
            return FsFilePreviewView(
              path: path,
              name: 'blob.bin',
              sizeBytes: 99,
              kind: 'binary',
            );
          }
          throw const SuperAgentApiException(400, 'file not found');
        };
        final (_, layout, dock) = await pumpShell(tester, fake: fake);

        // Open a files tab through the + menu.
        await tester.tap(find.byKey(const Key('shell.rightDock.addTabButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.add.files')));
        await tester.pumpAndSettle();
        expect(dock.state.activeTab?.kind, RightPanelTabKind.files);

        // Narrow drill-down list shows the project root entries.
        expect(find.byKey(const Key('shell.fileBrowser.list')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.fileBrowser.dir.src')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.file.README.md')),
          findsOneWidget,
        );
        expect(find.text('1.0 KB'), findsOneWidget); // human readable size

        // Select README.md: preview shows markdown rendered mode by default.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.file.README.md')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.fileBrowser.previewPane')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.markdownRendered')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.backToList')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.markdownModeToggle')),
          findsOneWidget,
        );

        // Toggle to raw source: code view with line-number gutter appears.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.markdownModeToggle')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.fileBrowser.codeView')),
          findsOneWidget,
        );
        expect(find.text('1'), findsWidgets); // gutter line number

        // Dock tab title now includes the previewed file name.
        final labels = resolveRightPanelTabLabels(dock.state.tabs);
        final filesTab = dock.state.tabs.firstWhere(
          (t) => t.kind == RightPanelTabKind.files,
        );
        expect(labels[filesTab.id]!.title, contains('README.md'));

        // Insert mention into composer.
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.insertMention')),
        );
        await tester.pumpAndSettle();
        expect(
          find.textContaining('@superagent @file:README.md'),
          findsOneWidget,
        );

        // Open terminal at current directory (admin user).
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.openTerminal')),
        );
        await tester.pumpAndSettle();
        expect(dock.state.terminalTabCount, 1);
        final termTab = dock.state.tabs.firstWhere(
          (t) => t.kind == RightPanelTabKind.terminal,
        );
        expect(termTab.rootPath, projPath);
        expect(termTab.projectName, 'superagent');

        // Back to the files tab; binary files render the notice card.
        final filesTabFinder = find.byKey(
          Key('shell.rightDock.tab.${filesTab.id}'),
        );
        await tester.ensureVisible(filesTabFinder);
        await tester.pumpAndSettle();
        await tester.tap(filesTabFinder);
        await tester.pumpAndSettle();
        fake.onReadFile = (path) => FsFilePreviewView(
          path: path,
          name: 'hub.ts',
          sizeBytes: 2048,
          kind: 'binary',
        );
        // Navigate: back to list, into src, open hub.ts.
        await tester.tap(find.byKey(const Key('shell.fileBrowser.backToList')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.fileBrowser.dir.src')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.file.hub.ts')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.fileBrowser.binaryNotice')),
          findsOneWidget,
        );
        expect(find.text('二进制文件不支持文本预览'), findsOneWidget);

        // Searching narrows via fs/search with the current directory path.
        await tester.tap(find.byKey(const Key('shell.fileBrowser.backToList')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.fileBrowser.searchField')),
          'hub',
        );
        await tester.pumpAndSettle();
        expect(fake.calls.any((c) => c.startsWith('searchFiles:')), isTrue);
        expect(find.text('hub.ts'), findsWidgets);

        // Wide mode keeps search results in the left pane so clicking a hit
        // opens the preview pane on the right; clearing search returns to the
        // directory tree (needs a wide window so the dock crosses the 540px
        // file-browser breakpoint).
        tester.view.physicalSize = const Size(2000, 800);
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.rightDock.wideToggleButton')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.rightInspectorWide, isTrue);
        expect(
          find.byKey(const Key('shell.fileBrowser.searchResults')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.searchHit.src/hub.ts')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.fileBrowser.previewPane')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.binaryNotice')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.fileBrowser.clearSearch')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.fileBrowser.tree')), findsOneWidget);
      },
    );

    testWidgets(
      'terminal tab collapse does not throw setState-during-unmount',
      (tester) async {
        final (bloc, layout, dock) = await pumpShell(tester);
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'test-token',
          ),
        );
        await tester.pumpAndSettle();

        dock.openTerminalTab(cwd: '/tmp');
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.terminal.toolbar')), findsOneWidget);

        // Focus the terminal body, then collapse the panel while focused.
        await tester.tap(
          find.byKey(const Key('shell.terminal.view.terminal-1')),
        );
        await tester.pumpAndSettle();

        // Collapsing unmounts the TerminalTab; the dispose path must defer the
        // focus-loss callback instead of setState-ing the locked shell tree.
        await tester.tap(
          find.byKey(const Key('shell.closeRightInspectorButton')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(layout.state.rightInspectorOpen, isFalse);

        // Reopening works cleanly afterwards.
        await tester.tap(
          find.byKey(const Key('shell.toggleRightInspectorButton')),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('shell.terminal.toolbar')), findsOneWidget);
      },
    );

    testWidgets(
      'F6 moves focus out of focused terminal to toolbar and shows exit hint',
      (tester) async {
        final (_, _, dock) = await pumpShell(tester);
        dock.openTerminalTab(cwd: '/tmp');
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.terminal.focusExitHint')),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel('按 F6 退出终端焦点'), findsOneWidget);

        final terminalView = find.byKey(
          const Key('shell.terminal.view.terminal-1'),
        );
        await tester.tap(terminalView);
        await tester.pumpAndSettle();

        final terminalFocus = tester
            .widget<Focus>(
              find
                  .ancestor(of: terminalView, matching: find.byType(Focus))
                  .first,
            )
            .focusNode!;
        expect(terminalFocus.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.f6);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(terminalFocus.hasFocus, isFalse);

        final clearButton = tester.widget<AppIconButton>(
          find.byKey(const Key('shell.terminal.clearButton')),
        );
        expect(clearButton.focusNode?.hasFocus, isTrue);
        // Let AppTooltip's 500ms focus hover delay settle before test teardown.
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'Ctrl+Shift+K opens quick-search overlay and Ctrl+Shift+Backslash toggles sidebar while terminalActive is true',
      (tester) async {
        final (_, layout, dock) = await pumpShell(tester);
        dock.openTerminalTab(cwd: '/tmp');
        await tester.pumpAndSettle();

        final terminalView = find.byKey(
          const Key('shell.terminal.view.terminal-1'),
        );
        await tester.tap(terminalView);
        await tester.pumpAndSettle();
        expect(dock.state.activeTab?.kind, RightPanelTabKind.terminal);
        final initialSection = layout.state.section;

        // Single-modifier Ctrl+K stays dropped while terminalActive is true.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(dock.state.activeTab?.kind, RightPanelTabKind.terminal);
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );

        // Ctrl+Shift+Backslash toggles the left sidebar even when terminalActive is true.
        final wasSidebarOpen = layout.state.leftSidebarOpen;
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(layout.state.leftSidebarOpen, isNot(wasSidebarOpen));

        // Ctrl+Shift+K opens quick-search overlay with immediate focus without changing section.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(layout.state.section, initialSection);
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );
        final searchEditable = tester.widget<EditableText>(
          find.descendant(
            of: find.byKey(const Key('shell.quickSearch.input')),
            matching: find.byType(EditableText),
          ),
        );
        expect(searchEditable.focusNode.hasFocus, isTrue);

        // Escape closes the overlay without changing section or terminal tab.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );
        expect(layout.state.section, initialSection);
        expect(dock.state.activeTab?.kind, RightPanelTabKind.terminal);
      },
    );

    testWidgets(
      'Cmd+K from Main Session and Settings opens quick-search non-destructively and Escape restores focus and draft',
      (tester) async {
        final (_, layout, _) = await pumpShell(tester);

        // Draft a message in Main Session composer.
        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.tap(composerField);
        await tester.enterText(composerField, 'Draft message in progress');
        await tester.pumpAndSettle();
        final composerEditable = tester.widget<EditableText>(
          find.descendant(
            of: composerField,
            matching: find.byType(EditableText),
          ),
        );
        expect(composerEditable.focusNode.hasFocus, isTrue);

        // Cmd+K opens quick-search without leaving workbench or losing draft.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );
        expect(layout.state.section, NavSection.workbench);

        // Escape closes overlay and restores composer focus and draft intact.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );
        expect(layout.state.section, NavSection.workbench);
        expect(composerEditable.controller.text, 'Draft message in progress');
        expect(composerEditable.focusNode.hasFocus, isTrue);

        // Switch to Settings; Ctrl+K opens quick-search without leaving Settings.
        layout.selectSection(NavSection.general);
        await tester.pumpAndSettle();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsOneWidget,
        );
        expect(layout.state.section, NavSection.general);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.quickSearch.overlay')),
          findsNothing,
        );
        expect(layout.state.section, NavSection.general);
      },
    );

    testWidgets(
      'empty @file: mention query handles ArrowDown, ArrowUp, Tab, Escape, and Enter without throwing',
      (tester) async {
        final fake = FakeTransport();
        await pumpShell(tester, fake: fake);

        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.tap(composerField);
        await tester.enterText(composerField, '@file:no_such_path_xyz');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsOneWidget,
        );

        // ArrowDown keeps caret at end and throws no IntegerDivisionByZeroException.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsOneWidget,
        );

        // ArrowUp throws no IntegerDivisionByZeroException (falls through to caret movement).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Re-open at end of query and verify Escape dismisses the empty mention popup.
        await tester.enterText(composerField, '@file:no_such_path_esc');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsNothing,
        );

        // Re-open the empty file mention popup and press Tab: safe no-op (no RangeError).
        await tester.enterText(composerField, '@file:still_missing_xyz');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Re-open the empty file mention popup and press Enter: runs normal submit path.
        await tester.tap(composerField);
        await tester.enterText(composerField, '@file:another_missing_xyz');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        expect(fake.calls.any((call) => call.startsWith('instruct:')), isTrue);
      },
    );

    test(
      'terminal session end-to-end: IO, title, persistence, disposal',
      () async {
        final fake = FakeTransport();
        final adapters = <FakeTerminalEmulatorAdapter>[];
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final reg = TerminalSessionRegistry(
          connection: bloc,
          adapterFactory: () {
            final a = FakeTerminalEmulatorAdapter();
            adapters.add(a);
            return a;
          },
        );
        final dock = RightDockCubit(
          connection: bloc,
          onTabClosed: (tab) => reg.disposeTabById(tab.id),
          onReset: (tabs) => reg.disposeAllByIds(tabs.map((t) => t.id)),
        );
        addTearDown(() async {
          reg.dispose();
          await dock.close();
          await bloc.close();
        });
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'test-token',
          ),
        );
        await pumpEventQueue(times: 20);
        expect(bloc.state.phase, HubConnectionPhase.connected);

        // Opening a terminal tab creates one hub session lazily.
        dock.openTerminalTab(cwd: '/tmp');
        final tab = dock.state.tabs.firstWhere(
          (t) => t.kind == RightPanelTabKind.terminal,
        );
        final session = reg.sessionFor(
          tabId: tab.id,
          cwd: tab.rootPath,
          projectName: tab.projectName,
          onTitleChanged: (title) => dock.updateTab(tab.id, oscTitle: title),
        );
        await session.ensureStarted();
        await pumpEventQueue(times: 20);
        expect(fake.terminalCreated, 1);
        final adapter = adapters.single;
        final controller = fake.terminalChannelControllers['term-1']!;

        // Server pushes binary stdout -> adapter receives it.
        controller.local.sink.add(Uint8List.fromList('hello pty'.codeUnits));
        await pumpEventQueue(times: 20);
        expect(adapter.writtenText, contains('hello pty'));

        // Adapter keyboard output -> binary frame sent over the channel.
        final sentFuture = controller.local.stream.first;
        adapter.onOutput?.call(Uint8List.fromList('ls\r'.codeUnits));
        final sent = await sentFuture.timeout(const Duration(seconds: 2));
        expect(String.fromCharCodes((sent as Uint8List).toList()), 'ls\r');

        // OSC title updates dock tab metadata.
        adapter.onTitleChanged?.call('vim — hub.ts');
        await pumpEventQueue(times: 20);
        expect(dock.state.tabById(tab.id)!.oscTitle, 'vim — hub.ts');

        // Closing the tab deletes the hub session.
        dock.closeTab(tab.id);
        await pumpEventQueue(times: 30);
        expect(fake.deletedTerminalSessions, contains('term-1'));

        // A live session is deleted on disconnect reset.
        dock.openTerminalTab(cwd: '/tmp');
        final tab2 = dock.state.tabs.firstWhere(
          (t) => t.kind == RightPanelTabKind.terminal,
        );
        final session2 = reg.sessionFor(
          tabId: tab2.id,
          cwd: tab2.rootPath,
          projectName: tab2.projectName,
          onTitleChanged: (title) => dock.updateTab(tab2.id, oscTitle: title),
        );
        await session2.ensureStarted();
        await pumpEventQueue(times: 20);
        expect(fake.terminalCreated, 2);
        bloc.add(const ConnectionDisconnected());
        await pumpEventQueue(times: 40);
        expect(fake.deletedTerminalSessions, contains('term-2'));
      },
    );

    test(
      'terminal resize emitted while HTTP create is in flight is replayed',
      () async {
        final fake = FakeTransport();
        final adapters = <FakeTerminalEmulatorAdapter>[];
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final reg = TerminalSessionRegistry(
          connection: bloc,
          adapterFactory: () {
            final a = FakeTerminalEmulatorAdapter();
            adapters.add(a);
            return a;
          },
        );
        final dock = RightDockCubit(
          connection: bloc,
          onTabClosed: (tab) => reg.disposeTabById(tab.id),
          onReset: (tabs) => reg.disposeAllByIds(tabs.map((t) => t.id)),
        );
        addTearDown(() async {
          reg.dispose();
          await dock.close();
          await bloc.close();
        });
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'test-token',
          ),
        );
        await pumpEventQueue(times: 20);

        dock.openTerminalTab(cwd: '/tmp');
        final tab = dock.state.tabs.firstWhere(
          (t) => t.kind == RightPanelTabKind.terminal,
        );
        final session = reg.sessionFor(
          tabId: tab.id,
          cwd: tab.rootPath,
          projectName: tab.projectName,
          onTitleChanged: (title) => dock.updateTab(tab.id, oscTitle: title),
        );
        final adapter = adapters.single;

        // `_connect()` reaches the create await synchronously. This resize is
        // therefore exactly the historical race: the emulator knows 96x30, but
        // the WebSocket does not exist yet and the resize callback is dropped.
        final starting = session.ensureStarted();
        adapter.resizeTo(96, 30);
        await starting;
        await pumpEventQueue(times: 20);

        // Creation used the pre-layout default, proving why the fix cannot rely
        // on the initial create dimensions alone.
        expect(fake.lastTerminalCreateCols, 80);
        expect(fake.lastTerminalCreateRows, 24);
        final raw = fake.terminalSentFrames.firstWhere(
          (event) => event is String && event.contains('"resize"'),
        );
        final frame = jsonDecode(raw as String) as Map<String, dynamic>;
        expect(frame['type'], 'resize');
        expect(frame['cols'], 96);
        expect(frame['rows'], 30);
      },
    );

    testWidgets(
      'C2 ui.action open_file opens Right Dock with highlighted line and conversation uiLinks chip re-opens file',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'superagent',
              kind: 'local',
              path: '/tmp/sa',
              ownerRole: 'coder',
            ),
          ],
          initialConversation: const [
            ConversationItemView(
              id: 99,
              speaker: 'router',
              author: 'router',
              text: '已在右侧打开 `src/hub.ts` 第 2 行。',
              at: 1000,
              uiLinks: [
                UiActionLink(
                  kind: 'open_file',
                  label: 'src/hub.ts:2',
                  payload: {
                    'path': '/tmp/sa/src/hub.ts',
                    'project': 'superagent',
                    'startLine': 2,
                    'endLine': 2,
                  },
                ),
              ],
            ),
          ],
        );
        fake.filePreviews['/tmp/sa/src/hub.ts'] = const FsFilePreviewView(
          path: '/tmp/sa/src/hub.ts',
          name: 'hub.ts',
          sizeBytes: 64,
          mtimeMs: 1000,
          kind: 'text',
          encoding: 'utf8',
          content: 'line one\nconst targetLine = 2\nline three',
          truncated: false,
        );

        final (bloc, layout, _) = await pumpShell(tester, fake: fake);
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'test-token',
          ),
        );
        await tester.pumpAndSettle();

        // Collapse Right Dock first to verify open_file auto-expands it.
        if (layout.state.rightInspectorOpen) {
          await tester.tap(
            find.byKey(const Key('shell.closeRightInspectorButton')),
          );
          await tester.pumpAndSettle();
        }
        expect(layout.state.rightInspectorOpen, isFalse);

        // Emit live ui.action open_file targeting line 2.
        fake.emitUiAction(
          const UiActionEvent(
            actionId: 'act-c2-1',
            kind: 'open_file',
            label: 'src/hub.ts:2',
            payload: {
              'path': '/tmp/sa/src/hub.ts',
              'project': 'superagent',
              'startLine': 2,
              'endLine': 2,
            },
            at: 1000,
          ),
        );
        await tester.pumpAndSettle();

        expect(layout.state.rightInspectorOpen, isTrue);
        expect(
          find.byKey(const Key('shell.fileBrowser.codeView')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.fileBrowser.line.2')),
          findsOneWidget,
        );

        // Close Right Dock and tap the persisted uiLinks chip in conversation.
        await tester.tap(
          find.byKey(const Key('shell.closeRightInspectorButton')),
        );
        await tester.pumpAndSettle();
        expect(layout.state.rightInspectorOpen, isFalse);

        final chip = find.byKey(const Key('shell.conversation.uiLink.99.0'));
        expect(chip, findsOneWidget);
        await tester.tap(chip);
        await tester.pumpAndSettle();

        expect(layout.state.rightInspectorOpen, isTrue);
        expect(
          find.byKey(const Key('shell.fileBrowser.line.2')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'C3 ControlProposalCard confirm/cancel, ControlActionReceiptStrip, terminal runCommand guard, and settings confirmModeSelect',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              id: 'prj_sa',
              name: 'superagent',
              kind: 'local',
              path: '/tmp/sa',
            ),
          ],
          initialConversation: const [
            ConversationItemView(
              id: 201,
              speaker: 'router',
              author: 'router',
              text: '请确认以下高风险变更：',
              at: 1000,
              proposalCard: ControlProposalCardMeta(
                proposalId: 'prop_confirm_1',
                domain: 'roles',
                action: 'upsert',
                riskLevel: 'L2',
                status: 'pending',
                summary: '更新角色 @coder',
                sourceTicketId: 'T-wf-123',
                diff: ControlProposalDiff(
                  items: [
                    ControlProposalDiffItem(
                      field: 'model',
                      before: 'anthropic/claude-sonnet-4-5',
                      after: 'anthropic/claude-opus-4-6',
                    ),
                  ],
                  warnings: ['后续派发给该角色的新工单生效'],
                ),
                createdAt: 1000,
                expiresAt: 601000,
              ),
              actionReceipts: [
                ControlActionReceipt(
                  domain: 'projects',
                  action: 'upsert',
                  target: 'superagent',
                  summary: '已更新项目 superagent',
                  navSection: 'projects',
                ),
              ],
            ),
            ConversationItemView(
              id: 202,
              speaker: 'router',
              author: 'router',
              text: '是否删除旧项目？',
              at: 2000,
              proposalCard: ControlProposalCardMeta(
                proposalId: 'prop_cancel_2',
                domain: 'projects',
                action: 'delete',
                riskLevel: 'L2',
                status: 'pending',
                summary: '删除项目 old-demo',
                createdAt: 2000,
                expiresAt: 602000,
              ),
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layout = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layout.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layout),
        );
        await tester.pumpAndSettle();
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        // Receipt strip & both proposal cards render.
        expect(
          find.byKey(const Key('shell.controlReceipt.201.0')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.controlProposal.prop_confirm_1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.controlProposal.prop_cancel_2')),
          findsOneWidget,
        );
        // Non-destructive proposal does not duplicate status with a '需确认' badge;
        // destructive proposal still shows its '破坏性操作' warning while pending.
        expect(find.text('需确认'), findsNothing);
        expect(find.text('破坏性操作'), findsOneWidget);
        // EditorialMetaHeader surfaces the status label directly alongside StatusIcon.
        void expectProposalStatus(
          String proposalId, {
          required String label,
          required StatusTone tone,
          required IconData icon,
        }) {
          final cardFinder = find.byKey(
            Key('shell.controlProposal.$proposalId'),
          );
          final statusText = tester.widget<Text>(
            find.byKey(Key('shell.controlProposal.status.$proposalId')),
          );
          expect(statusText.data, label);
          final statusIconFinder = find.descendant(
            of: cardFinder,
            matching: find.byType(StatusIcon),
          );
          expect(tester.widget<StatusIcon>(statusIconFinder).tone, tone);
          final renderedIcon = tester.widget<Icon>(
            find.descendant(of: statusIconFinder, matching: find.byType(Icon)),
          );
          expect(renderedIcon.icon, icon);
        }

        expectProposalStatus(
          'prop_confirm_1',
          label: '待确认',
          tone: StatusTone.attention,
          icon: LucideIcons.circleAlert,
        );
        expectProposalStatus(
          'prop_cancel_2',
          label: '待确认',
          tone: StatusTone.attention,
          icon: LucideIcons.triangleAlert,
        );
        // Proposal with sourceTicketId shows provenance chip; proposal without omits it.
        expect(
          find.byKey(
            const Key('shell.controlProposal.sourceTicket.prop_confirm_1'),
          ),
          findsOneWidget,
        );
        expect(find.text('来自工单 T-wf-123'), findsOneWidget);
        expect(
          find.byKey(
            const Key('shell.controlProposal.sourceTicket.prop_cancel_2'),
          ),
          findsNothing,
        );

        // Tap confirm on prop_confirm_1 -> calls confirmProposal & updates status label + icon.
        await tester.tap(
          find.byKey(const Key('shell.controlProposal.confirm.prop_confirm_1')),
        );
        await tester.pumpAndSettle();
        expect(fake.confirmedProposalIds, contains('prop_confirm_1'));
        expect(
          find.byKey(const Key('shell.controlProposal.confirm.prop_confirm_1')),
          findsNothing,
        );
        expect(find.text('需确认'), findsNothing);
        expectProposalStatus(
          'prop_confirm_1',
          label: '已应用',
          tone: StatusTone.success,
          icon: LucideIcons.circleCheck,
        );

        // Tap cancel on prop_cancel_2 -> calls cancelProposal & hides buttons, risk badge & updates icon.
        await tester.tap(
          find.byKey(const Key('shell.controlProposal.cancel.prop_cancel_2')),
        );
        await tester.pumpAndSettle();
        expect(fake.cancelledProposalIds, contains('prop_cancel_2'));
        expect(
          find.byKey(const Key('shell.controlProposal.cancel.prop_cancel_2')),
          findsNothing,
        );
        expect(find.text('破坏性操作'), findsNothing);
        expectProposalStatus(
          'prop_cancel_2',
          label: '已取消',
          tone: StatusTone.muted,
          icon: LucideIcons.circleX,
        );

        // Unauthorized open_terminal with runCommand (no proposalId) must NOT enqueue pendingCommand.
        fake.emitUiAction(
          const UiActionEvent(
            actionId: 'term-unauth',
            kind: 'open_terminal',
            payload: {'cwd': '/tmp/sa', 'runCommand': 'rm -rf /'},
            at: 3000,
          ),
        );
        await tester.pumpAndSettle();
        final dock = tester
            .element(find.byKey(const Key('shell.rightInspector')))
            .read<RightDockCubit>();
        expect(dock.state.activeTab?.kind, RightPanelTabKind.terminal);
        expect(dock.state.activeTab?.pendingCommand, isNull);

        // Authorized open_terminal with proposalId DOES set pendingCommand.
        fake.emitUiAction(
          const UiActionEvent(
            actionId: 'term-auth',
            kind: 'open_terminal',
            payload: {
              'cwd': '/tmp/sa',
              'project': 'superagent',
              'runCommand': 'npm test',
              'proposalId': 'prop_term_1',
            },
            at: 3001,
          ),
        );
        await tester.pumpAndSettle();
        expect(dock.state.activeTab?.pendingCommand, 'npm test');

        // Navigate to Settings -> Hub Service and verify confirmModeSelect renders.
        await tester.tap(find.byKey(const Key('shell.openSettingsButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.nav.hubService')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.settings.confirmModeSelect')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'FileBrowserTab scrolls wrapped long file to exact highlighted line',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              id: 'prj_sa',
              name: 'superagent',
              kind: 'local',
              path: '/tmp/sa',
            ),
          ],
        );
        final longContent = List<String>.generate(
          2000,
          (i) => i < 40
              ? 'const shortLine${i + 1} = ${i + 1};'
              : 'const line${i + 1} = "${'wrapped_segment_${i + 1}_' * 6}end";',
        ).join('\n');
        fake.filePreviews['/tmp/sa/src/long.ts'] = FsFilePreviewView(
          path: '/tmp/sa/src/long.ts',
          name: 'long.ts',
          sizeBytes: longContent.length,
          mtimeMs: 1000,
          kind: 'text',
          encoding: 'utf8',
          content: longContent,
          truncated: false,
        );

        final (bloc, layout, _) = await pumpShell(tester, fake: fake);
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'test-token',
          ),
        );
        await tester.pumpAndSettle();

        fake.emitUiAction(
          const UiActionEvent(
            actionId: 'act-wrap-scroll-1685',
            kind: 'open_file',
            label: 'src/long.ts:1685',
            payload: {
              'path': '/tmp/sa/src/long.ts',
              'project': 'superagent',
              'startLine': 1685,
              'endLine': 1685,
            },
            at: 1000,
          ),
        );
        await tester.pumpAndSettle();

        expect(layout.state.rightInspectorOpen, isTrue);
        final codeView = find.byKey(const Key('shell.fileBrowser.codeView'));
        final targetLine = find.byKey(const Key('shell.fileBrowser.line.1685'));
        expect(codeView, findsOneWidget);
        expect(targetLine, findsOneWidget);

        final viewRect = tester.getRect(codeView);
        final lineRect = tester.getRect(targetLine);
        expect(lineRect.top, greaterThanOrEqualTo(viewRect.top - 1));
        expect(lineRect.bottom, lessThanOrEqualTo(viewRect.bottom + 1));

        // Verify ListView.builder virtualization: line 1 must not be mounted.
        expect(
          find.descendant(of: codeView, matching: find.text('1')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'handled_direct settles without leaving a stuck routing spinner card',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = _HandledDirectFakeTransport();

        final (bloc, _, _) = await pumpShell(tester, fake: fake);
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'test-token',
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          '打开 @superagent 里的 src/hub/hub.ts 第 685 行',
        );
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        // Advance past the router poll tick so updates() settles with handled_direct
        // and the Hub conversation item is fetched.
        final session = tester
            .element(find.byType(MaterialApp))
            .read<MainSessionBloc>();
        session.add(const MainSessionPolled());
        await tester.pumpAndSettle();

        expect(
          find.textContaining('已在编辑器中打开', findRichText: true),
          findsOneWidget,
        );
        expect(find.text('正在由主会话分单…'), findsNothing);
        expect(session.state.routerHistory, isEmpty);
      },
    );

    testWidgets(
      'concurrent poll while instruct is in flight never polls pending ref or clobbers real trigger',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = _InFlightInstructRaceTransport();

        final (bloc, _, _) = await pumpShell(tester, fake: fake);
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'test-token',
          ),
        );
        await tester.pumpAndSettle();

        final session = tester
            .element(find.byType(MaterialApp))
            .read<MainSessionBloc>();

        // Start an ask whose instruct() HTTP call is still in flight.
        session.add(
          const MainSessionAskSubmitted(
            text: '看看 @Coder 现在的配置',
            requestId: 'req-race-1',
          ),
        );
        await tester.pump();

        // Fire a concurrent poll while instruct() is still pending.
        session.add(const MainSessionPolled());
        await tester.pump();

        // Resolve instruct() BEFORE the concurrent poll finishes!
        fake.instructCompleter.complete(
          const AskResult(
            disposition: 'queued',
            triggerId: 'gui:instruct:req-race-1',
          ),
        );
        await tester.pump();

        // Now let the concurrent poll finish (card is still queued/shimmering,
        // so pump frames instead of pumpAndSettle).
        fake.pollConvCompleter.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Pending optimistic triggerId must NEVER have been sent to /updates.
        expect(
          fake.updatedRefs.where((r) => r.startsWith('pending:')),
          isEmpty,
        );
        // No bogus "请求未被接纳: unknown" / "分单失败" error card.
        expect(find.textContaining('请求未被接纳'), findsNothing);
        expect(find.text('分单失败'), findsNothing);
        // The real triggerId was NOT clobbered back to pending:req-race-1.
        expect(
          session.state.routerHistory
              .where((e) => e.requestId == 'req-race-1')
              .every((e) => e.triggerId == 'gui:instruct:req-race-1'),
          isTrue,
        );

        // Next poll receives handled_direct + Hub reply and settles cleanly.
        fake.replyReady = true;
        fake.currentConversation.add(
          ConversationItemView(
            id: 902,
            speaker: 'router',
            author: 'router',
            triggerId: 'gui:instruct:req-race-1',
            text: 'Coder 角色当前配置：协作模式 solo。',
            at: DateTime.now().millisecondsSinceEpoch,
          ),
        );
        session.add(const MainSessionPolled());
        await tester.pumpAndSettle();

        expect(
          find.textContaining('Coder 角色当前配置', findRichText: true),
          findsOneWidget,
        );
        expect(find.text('分单失败'), findsNothing);
        expect(session.state.routerHistory, isEmpty);
      },
    );

    testWidgets(
      'Pinned 首页 sidebar entry opens RouterWelcomeHeader even with existing conversation, prefills starter pill, and transitions to 主会话 on send',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              id: 'prj_sa',
              name: 'superagent',
              kind: 'local',
              path: '/tmp/sa',
            ),
          ],
          initialConversation: const [
            ConversationItemView(
              id: 301,
              speaker: 'person',
              author: 'alice',
              text: '历史主会话消息',
              at: 1000,
            ),
            ConversationItemView(
              id: 302,
              speaker: 'router',
              author: 'router',
              text: '收到，历史回复。',
              at: 2000,
            ),
          ],
        );
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layout = ShellLayoutCubit();

        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          bloc.close();
          layout.close();
        });

        await tester.pumpWidget(
          SuperAgentGuiApp(connectionBloc: bloc, layoutCubit: layout),
        );
        await tester.pumpAndSettle();
        bloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        // Sidebar omits redundant 首页 tab and pins 主会话 at the top.
        expect(find.byKey(const Key('shell.nav.welcome')), findsNothing);
        expect(find.byKey(const Key('shell.welcomeStage')), findsNothing);
        final routerTile = find.byKey(const Key('shell.routerEntryTile'));
        expect(routerTile, findsOneWidget);
        expect(layout.state.section, NavSection.workbench);
        expect(find.byKey(const Key('shell.leftSidebar')), findsOneWidget);
        expect(find.byKey(const Key('shell.routerStage')), findsOneWidget);
        expect(find.byKey(const Key('shell.routerWelcome')), findsNothing);
      },
    );

    testWidgets(
      'macOS ticket re-entry preserves mid-list position without overscroll bounce and follows new messages when left at bottom',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        try {
          SharedPreferences.setMockInitialValues({});
          final fake = FakeTransport(
            initialTickets: const [
              TicketSummary(
                id: 'T-601',
                shortName: 't-601',
                title: 'Long ticket A',
                scope: 'acme/gui',
                phase: TicketPhase.personReview,
              ),
              TicketSummary(
                id: 'T-602',
                shortName: 't-602',
                title: 'Long ticket B',
                scope: 'acme/gui',
                phase: TicketPhase.personReview,
              ),
            ],
            initialInputs: {
              'T-601': [
                for (var i = 1; i <= 16; i++)
                  TicketInput(
                    id: 'in-a-$i',
                    author: 'alice',
                    source: 'gui',
                    text: 'Ticket A prompt #$i\nExtra line for height.',
                    at: i * 100,
                  ),
              ],
              'T-602': [
                for (var i = 1; i <= 16; i++)
                  TicketInput(
                    id: 'in-b-$i',
                    author: 'alice',
                    source: 'gui',
                    text: 'Ticket B prompt #$i\nExtra line for height.',
                    at: i * 100,
                  ),
              ],
            },
            initialMessages: {
              'T-601': [
                for (var i = 1; i <= 16; i++)
                  TicketMessage(
                    id: i,
                    body: 'Ticket A reply #$i\nLine 2\nLine 3.',
                    at: i * 100 + 50,
                  ),
              ],
              'T-602': [
                for (var i = 1; i <= 16; i++)
                  TicketMessage(
                    id: 100 + i,
                    body: 'Ticket B reply #$i\nLine 2\nLine 3.',
                    at: i * 100 + 50,
                  ),
              ],
            },
          );
          final bloc = ConnectionBloc(
            clientFactory: ({required baseUrl, required token}) => fake,
          );
          final layoutCubit = ShellLayoutCubit();

          tester.view.physicalSize = const Size(1280, 760);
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

          final shellCtx = tester.element(
            find.byKey(const Key('shell.expandedLayout')),
          );
          layoutCubit.openWork(mode: 'kanban');
          await tester.pumpAndSettle();
          shellCtx.read<TicketDetailBloc>().add(
            const TicketPanelOpened('T-601'),
          );
          shellCtx.read<ShellLayoutCubit>().openInspector();
          await tester.pumpAndSettle();

          ScrollPosition panelPos() => tester
              .state<ScrollableState>(
                find
                    .descendant(
                      of: find.byKey(
                        const Key('shell.rightPanel.conclusiveChat'),
                      ),
                      matching: find.byType(Scrollable),
                    )
                    .first,
              )
              .position;

          expect(panelPos().outOfRange, isFalse);
          expect(panelPos().pixels, closeTo(panelPos().minScrollExtent, 1.0));
          panelPos().jumpTo(panelPos().maxScrollExtent);
          await tester.pumpAndSettle();
          final panel601Top = panelPos().pixels;
          expect(panel601Top, greaterThan(100));

          // Switching RightPanelTaskDetail to T-602 must NOT absorb T-601's top offset.
          shellCtx.read<TicketDetailBloc>().add(
            const TicketPanelOpened('T-602'),
          );
          await tester.pumpAndSettle();
          expect(panelPos().outOfRange, isFalse);
          expect(panelPos().pixels, closeTo(panelPos().minScrollExtent, 1.0));

          // Append a new message while away on T-602, return -> lands cleanly at bottom.
          fake.ticketMessages['T-602'] = [
            ...?fake.ticketMessages['T-602'],
            const TicketMessage(
              id: 200,
              body: 'Brand new reply while away on T-602',
              at: 99999,
            ),
          ];
          shellCtx.read<TicketDetailBloc>().add(
            const TicketPanelOpened('T-601'),
          );
          shellCtx.read<ShellLayoutCubit>().openInspector();
          await tester.pumpAndSettle();
          expect(panelPos().outOfRange, isFalse);
          expect(panelPos().pixels, closeTo(panel601Top, 2.0));

          shellCtx.read<TicketDetailBloc>().add(
            const TicketPanelOpened('T-602'),
          );
          await tester.pumpAndSettle();
          expect(panelPos().outOfRange, isFalse);
          expect(panelPos().pixels, closeTo(panelPos().minScrollExtent, 1.0));
          expect(
            find.text('Brand new reply while away on T-602'),
            findsOneWidget,
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'ticket snooze moves item to 已暂缓, compact idle tier toggles, and unsnooze restores item',
      (tester) async {
        final fake = FakeTransport(
          initialTickets: const [
            TicketSummary(
              id: 'T-101',
              shortName: 't-101',
              title: 'Needs decision ticket',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.personReview,
            ),
            TicketSummary(
              id: 'T-idle-1',
              shortName: 't-idle',
              title: 'Idle watching ticket',
              project: 'app',
              role: 'coder',
              phase: TicketPhase.idle,
            ),
          ],
        );
        final (_, layout, _) = await pumpShell(tester, fake: fake);

        // Header attention pill shows 1 pending decision ticket (T-101).
        final pill = find.byKey(const Key('shell.header.needsPersonPill'));
        expect(pill, findsOneWidget);
        expect(
          find.descendant(of: pill, matching: find.text('待你决定 (1)')),
          findsOneWidget,
        );

        // Clicking attention pill opens Work Kanban showing T-101 and T-idle-1.
        await tester.tap(pill);
        await tester.pump(const Duration(milliseconds: 250));
        expect(layout.state.section, NavSection.work);
        expect(layout.state.boardViewMode, 'kanban');
        expect(find.byKey(const Key('shell.board.card.T-101')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.board.card.T-idle-1')),
          findsOneWidget,
        );

        // Snooze T-101 for 4h via UI menu -> hides attention pill and moves T-101 to snoozed section.
        await tester.tap(
          find.byKey(const Key('shell.ticketTile.snoozeTrigger.T-101')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.ticketTile.snooze.4h.T-101')),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          fake.calls.any((c) => c.startsWith('snooze:ticket:T-101:')),
          isTrue,
        );
        expect(
          find.byKey(const Key('shell.snoozedTicketsToggle')),
          findsOneWidget,
        );
        // Header attention pill is hidden on workbench when T-101 is snoozed.
        layout.selectSection(NavSection.workbench);
        await tester.pump(const Duration(milliseconds: 200));
        expect(pill, findsNothing);

        // Return to Work, expand snoozed section, and unsnooze T-101 via UI -> restores attention pill.
        layout.openWork(mode: 'kanban');
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.byKey(const Key('shell.snoozedTicketsToggle')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const ValueKey('shell.tier.snoozed')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.ticketTile.unsnooze.T-101')),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(fake.calls, contains('snooze:ticket:T-101:clear'));
        expect(
          find.byKey(const Key('shell.snoozedTicketsToggle')),
          findsNothing,
        );
        layout.selectSection(NavSection.workbench);
        await tester.pump(const Duration(milliseconds: 200));
        expect(pill, findsOneWidget);
        expect(
          find.descendant(of: pill, matching: find.text('待你决定 (1)')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '3-level ! bubbling across collapsed sidebar, project scope filter, and right panel search',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
            ProjectView(
              name: 'web',
              kind: 'local',
              path: '/tmp/web',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-app-1',
              shortName: 'app-1',
              title: 'App review one',
              project: 'app',
              phase: TicketPhase.personReview,
            ),
            TicketSummary(
              id: 'T-app-2',
              shortName: 'app-2',
              title: 'App review two',
              project: 'app',
              phase: TicketPhase.personBlocked,
            ),
            TicketSummary(
              id: 'T-web-1',
              shortName: 'web-1',
              title: 'Web question',
              project: 'web',
              phase: TicketPhase.personAnswer,
            ),
          ],
        );
        final (_, layout, _) = await pumpShell(tester, fake: fake);

        // Level 3: collapsing left sidebar keeps the single fold button inside the rail and bubbles badge onto it.
        final sidebarToggle = find.descendant(
          of: find.byKey(const Key('shell.leftSidebar')),
          matching: find.byKey(const Key('shell.toggleLeftSidebarButton')),
        );

        await tester.tap(sidebarToggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 650));
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.centerStageHeader')),
            matching: find.byKey(const Key('shell.toggleLeftSidebarButton')),
          ),
          findsNothing,
        );
        final sidebarBadge = find.byKey(
          const Key('shell.header.sidebarHiddenAttentionBadge'),
        );
        expect(sidebarBadge, findsOneWidget);
        expect(
          find.descendant(of: sidebarBadge, matching: find.text('3')),
          findsOneWidget,
        );

        // Re-expand left sidebar using the exact same persistent button & select project 'app' via Top Switcher -> Level 2 pill shows 1 hidden in 'web'.
        await tester.tap(sidebarToggle);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 650));
        await tester.tap(
          find.byKey(const Key('shell.header.projectScopeSelector')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.app')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const Key('shell.header.projectScope.hiddenAttentionDot')),
          findsOneWidget,
        );
        final hiddenProjBadge = find.byKey(
          const Key('shell.header.hiddenProjectAttentionBadge'),
        );
        expect(hiddenProjBadge, findsOneWidget);
        expect(
          find.descendant(of: hiddenProjBadge, matching: find.text('其他项目 !1')),
          findsOneWidget,
        );

        // Level 1: in Work stage, searching for T-app-1 hides T-app-2 in same project.
        layout.openWork(mode: 'kanban');
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          find.byKey(const Key('shell.board.card.T-app-1')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.card.T-app-2')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.board.card.T-web-1')), findsNothing);

        await tester.enterText(
          find.byKey(const Key('shell.board.searchField')),
          'T-app-1',
        );
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const Key('shell.board.card.T-app-1')),
          findsOneWidget,
        );
        expect(find.byKey(const Key('shell.board.card.T-app-2')), findsNothing);
        final hiddenSearchBanner = find.byKey(
          const Key('shell.work.hiddenSearchAttentionBanner'),
        );
        expect(hiddenSearchBanner, findsOneWidget);

        // Tapping Level 1 search-hidden banner clears search and reveals T-app-2 again.
        await tester.tap(hiddenSearchBanner);
        await tester.pump(const Duration(milliseconds: 200));
        expect(hiddenSearchBanner, findsNothing);
        expect(
          find.byKey(const Key('shell.board.card.T-app-2')),
          findsOneWidget,
        );

        // Tapping Level 2 pill (on workbench header) clears project scope and reveals T-web-1.
        layout.selectSection(NavSection.workbench);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(hiddenProjBadge);
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const Key('shell.header.hiddenProjectAttentionBadge')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.header.projectScope.hiddenAttentionDot')),
          findsNothing,
        );
        layout.openWork(mode: 'kanban');
        await tester.pump(const Duration(milliseconds: 250));
        expect(
          find.byKey(const Key('shell.board.card.T-web-1')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'header attention pill matches Right Tasks pending Plans + deduplicated Tickets, supports plan snooze/unsnooze, scope banner, and navigation',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
            ProjectView(
              name: 'web',
              kind: 'local',
              path: '/tmp/web',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-legacy',
              shortName: 'cleanup',
              title: 'Legacy planning ticket',
              project: 'app',
              phase: TicketPhase.personAnswer,
            ),
            TicketSummary(
              id: 'T-normal',
              shortName: 'normal',
              title: 'Normal review ticket',
              project: 'app',
              phase: TicketPhase.personReview,
            ),
          ],
        );
        fake.currentPlans = const [
          PlanDetailView(
            id: 7,
            slug: 'web-oncall',
            title: 'Web oncall plan',
            status: PlanStatus.pendingAcceptance,
            project: 'web',
            completedTaskCount: 2,
            totalTaskCount: 2,
            updatedAt: 1700000007000,
          ),
          PlanDetailView(
            id: 10,
            slug: 'app-sdk',
            title: 'App SDK plan',
            status: PlanStatus.pendingAcceptance,
            project: 'app',
            completedTaskCount: 3,
            totalTaskCount: 3,
            updatedAt: 1700000010000,
          ),
          PlanDetailView(
            id: 12,
            slug: 'app-release',
            title: 'App release slot plan',
            status: PlanStatus.pendingAcceptance,
            project: 'app',
            planningTicketId: 'T-legacy',
            completedTaskCount: 1,
            totalTaskCount: 1,
            updatedAt: 1700000012000,
          ),
        ];

        final (_, layout, _) = await pumpShell(tester, fake: fake);

        // 3 pending_acceptance plans + 1 normal ticket = 4 (T-legacy is deduplicated).
        final pill = find.byKey(const Key('shell.header.needsPersonPill'));
        expect(pill, findsOneWidget);
        expect(
          find.descendant(of: pill, matching: find.text('待你决定 (4)')),
          findsOneWidget,
        );

        // Clicking the pill opens Work Kanban showing all 4 counted items without duplicating T-legacy.
        await tester.tap(pill);
        await tester.pump(const Duration(milliseconds: 250));
        expect(layout.state.section, NavSection.work);
        expect(layout.state.boardViewMode, 'kanban');
        expect(
          find.byKey(const Key('shell.planAttentionTile.7')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.planAttentionTile.10')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.planAttentionTile.12')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.card.T-normal')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.board.card.T-legacy')),
          findsNothing,
        );

        // Filtering by project scope 'app' surfaces Plan #7 as hidden in other projects
        // in the Work inline overflow banner (and in the Workbench header badge).
        await tester.tap(
          find.byKey(const Key('shell.header.projectScopeSelector')),
        );
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.app')),
        );
        await tester.pump(const Duration(milliseconds: 200));
        final hiddenProjBanner = find.byKey(
          const Key('shell.work.hiddenOtherProjectAttentionBanner'),
        );
        expect(hiddenProjBanner, findsOneWidget);
        expect(
          find.byKey(const Key('shell.planAttentionTile.7')),
          findsNothing,
        );

        // Tapping the inline hidden-project banner clears project scope and brings Plan #7 back.
        await tester.tap(hiddenProjBanner);
        await tester.pump(const Duration(milliseconds: 250));
        expect(hiddenProjBanner, findsNothing);
        expect(
          find.byKey(const Key('shell.planAttentionTile.7')),
          findsOneWidget,
        );

        // Snooze Plan #10 via UI menu -> moves Plan #10 to snoozed section and drops workbench pill to 3.
        await tester.tap(
          find.byKey(const Key('shell.planAttentionTile.snoozeTrigger.10')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.planAttentionTile.snooze.4h.10')),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(fake.calls.any((c) => c.startsWith('snooze:plan:10:')), isTrue);
        layout.selectSection(NavSection.workbench);
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.descendant(of: pill, matching: find.text('待你决定 (3)')),
          findsOneWidget,
        );

        // Return to Work, expand snoozed section, and unsnooze Plan #10 via UI -> restores count to 4.
        await tester.tap(pill);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(find.byKey(const Key('shell.snoozedTicketsToggle')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(
          find.byKey(const Key('shell.planAttentionTile.unsnooze.10')),
        );
        await tester.pump(const Duration(milliseconds: 250));
        expect(fake.calls, contains('snooze:plan:10:clear'));
        layout.selectSection(NavSection.workbench);
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.descendant(of: pill, matching: find.text('待你决定 (4)')),
          findsOneWidget,
        );

        // Return to Work via pill and tap Plan #10 attention tile -> opens Work Plans mode.
        await tester.tap(pill);
        await tester.pump(const Duration(milliseconds: 250));
        await tester.tap(find.byKey(const Key('shell.planAttentionTile.10')));
        await tester.pump(const Duration(milliseconds: 250));
        expect(layout.state.section, NavSection.work);
        expect(layout.state.boardViewMode, 'plans');
      },
    );

    testWidgets(
      'Quiet mode folds consecutive background bubbles, toggle expands them, and InlineQuestionCard supports snooze/unsnooze',
      (tester) async {
        final fake =
            FakeTransport(
                initialTickets: const [],
                initialConversation: const [
                  ConversationItemView(
                    id: 1,
                    speaker: 'person',
                    author: 'alice',
                    origin: ConversationOrigin.direct,
                    text: 'Ship the update',
                    at: 1700000001000,
                  ),
                  ConversationItemView(
                    id: 2,
                    speaker: 'role',
                    author: 'coder',
                    origin: ConversationOrigin.childReport,
                    text: 'Quiet worker sub-step #2',
                    at: 1700000002000,
                  ),
                  ConversationItemView(
                    id: 3,
                    speaker: 'router',
                    author: 'router',
                    origin: ConversationOrigin.system,
                    status: 'ready',
                    text: 'Quiet system status #3',
                    at: 1700000003000,
                  ),
                  ConversationItemView(
                    id: 4,
                    speaker: 'router',
                    author: 'router',
                    origin: ConversationOrigin.direct,
                    text: 'Quick question first:',
                    at: 1700000004000,
                    questionCard: QuestionCardMeta(
                      questionId: 'Q-10',
                      callerKind: 'router',
                      questions: [
                        QuestionItemMeta(
                          id: 'q1',
                          prompt: 'Confirm deployment target?',
                          options: [
                            QuestionOptionMeta(
                              key: 'prod',
                              label: 'Production',
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              )
              ..currentQuestions = const [
                QuestionCardMeta(
                  questionId: 'Q-10',
                  callerKind: 'router',
                  questions: [
                    QuestionItemMeta(
                      id: 'q1',
                      prompt: 'Confirm deployment target?',
                      options: [
                        QuestionOptionMeta(key: 'prod', label: 'Production'),
                      ],
                    ),
                  ],
                ),
              ];
        await pumpShell(tester, fake: fake);

        // Consecutive quiet items 2 & 3 are folded by default.
        expect(
          find.byKey(const Key('shell.quietFold.fold:2:3')),
          findsOneWidget,
        );
        expect(find.text('Quiet worker sub-step #2'), findsNothing);
        expect(find.text('Quiet system status #3'), findsNothing);
        expect(
          find.byKey(const Key('shell.conversation.questionCard.Q-10')),
          findsOneWidget,
        );

        // InlineQuestionCard 4h snooze via dropdown trigger + unsnooze.
        await tester.tap(
          find.byKey(const Key('shell.questionCard.snoozeTrigger.Q-10')),
        );
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tap(
          find.byKey(const Key('shell.questionCard.snooze.4h.Q-10')),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(
          fake.calls.any((c) => c.startsWith('snooze:question:Q-10:')),
          isTrue,
        );
        expect(
          find.byKey(const Key('shell.questionCard.snoozedBadge.Q-10')),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.questionCard.unsnooze.Q-10')),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(fake.calls, contains('snooze:question:Q-10:clear'));
        expect(
          find.byKey(const Key('shell.questionCard.snoozeTrigger.Q-10')),
          findsOneWidget,
        );

        // Toggle Quiet mode off -> folded background bubbles appear inline.
        await tester.tap(find.byKey(const Key('shell.header.quietModeToggle')));
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byKey(const Key('shell.quietFold.fold:2:3')), findsNothing);
        expect(
          find.byKey(const Key('shell.quietFold.footer.fold:2:3')),
          findsNothing,
        );
        expect(find.textContaining('Quiet worker sub-step #2'), findsOneWidget);
        expect(find.textContaining('Quiet system status #3'), findsOneWidget);
      },
    );

    testWidgets(
      'Quiet mode fold bar toggles expand and collapse symmetrically from header and footer',
      (tester) async {
        final fake = FakeTransport(
          initialTickets: const [],
          initialConversation: const [
            ConversationItemView(
              id: 1,
              speaker: 'person',
              author: 'alice',
              origin: ConversationOrigin.direct,
              text: 'Run background jobs',
              at: 1700000001000,
            ),
            ConversationItemView(
              id: 2,
              speaker: 'role',
              author: 'coder',
              origin: ConversationOrigin.childReport,
              text: 'Background step alpha #2',
              at: 1700000002000,
            ),
            ConversationItemView(
              id: 3,
              speaker: 'router',
              author: 'router',
              origin: ConversationOrigin.system,
              status: 'ready',
              text: 'Background system notice #3',
              at: 1700000003000,
            ),
            ConversationItemView(
              id: 4,
              speaker: 'router',
              author: 'router',
              origin: ConversationOrigin.direct,
              text: 'All done.',
              at: 1700000004000,
            ),
          ],
        );
        await pumpShell(tester, fake: fake);

        final headerFinder = find.byKey(const Key('shell.quietFold.fold:2:3'));
        final footerFinder = find.byKey(
          const Key('shell.quietFold.footer.fold:2:3'),
        );

        // Initially collapsed: header shows 展开; folded items and footer hidden.
        expect(headerFinder, findsOneWidget);
        expect(footerFinder, findsNothing);
        expect(find.text('已折叠 2 条后台动态 / 历史过程'), findsOneWidget);
        expect(find.text('展开'), findsOneWidget);
        expect(find.textContaining('Background step alpha #2'), findsNothing);
        expect(
          find.textContaining('Background system notice #3'),
          findsNothing,
        );

        // Tap header -> expands items inline while keeping header (收起) + footer.
        await tester.tap(headerFinder);
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.textContaining('Background step alpha #2'), findsOneWidget);
        expect(
          find.textContaining('Background system notice #3'),
          findsOneWidget,
        );
        expect(headerFinder, findsOneWidget);
        expect(find.text('已展开 2 条后台动态 / 历史过程'), findsOneWidget);
        expect(find.text('收起'), findsOneWidget);
        expect(footerFinder, findsOneWidget);
        expect(find.text('收起 2 条后台动态'), findsOneWidget);

        // Tap header again -> collapses back cleanly.
        await tester.tap(headerFinder);
        await tester.pump(const Duration(milliseconds: 100));
        expect(headerFinder, findsOneWidget);
        expect(footerFinder, findsNothing);
        expect(find.text('已折叠 2 条后台动态 / 历史过程'), findsOneWidget);
        expect(find.text('展开'), findsOneWidget);
        expect(find.textContaining('Background step alpha #2'), findsNothing);
        expect(
          find.textContaining('Background system notice #3'),
          findsNothing,
        );

        // Expand again, then collapse from the bottom footer divider.
        await tester.tap(headerFinder);
        await tester.pump(const Duration(milliseconds: 100));
        expect(footerFinder, findsOneWidget);
        await tester.tap(footerFinder);
        await tester.pump(const Duration(milliseconds: 100));
        expect(headerFinder, findsOneWidget);
        expect(footerFinder, findsNothing);
        expect(find.text('已折叠 2 条后台动态 / 历史过程'), findsOneWidget);
        expect(find.text('展开'), findsOneWidget);
        expect(find.textContaining('Background step alpha #2'), findsNothing);
        expect(
          find.textContaining('Background system notice #3'),
          findsNothing,
        );

        // Expand once more, then turn Quiet mode off globally -> both bars hide.
        await tester.tap(headerFinder);
        await tester.pump(const Duration(milliseconds: 100));
        expect(headerFinder, findsOneWidget);
        expect(footerFinder, findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.header.quietModeToggle')));
        await tester.pump(const Duration(milliseconds: 100));
        expect(headerFinder, findsNothing);
        expect(footerFinder, findsNothing);
        expect(find.textContaining('Background step alpha #2'), findsOneWidget);
        expect(
          find.textContaining('Background system notice #3'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Quiet mode keeps direct role replies to user messages visible instead of folding them',
      (tester) async {
        const ticket = TicketSummary(
          id: 'T-qa-1',
          shortName: 'qa-1',
          title: 'Cache pricing',
          source: 'gui',
          role: 'Developer',
          phase: TicketPhase.ended,
        );
        final fake = FakeTransport(
          initialTickets: const [ticket],
          initialConversation: const [
            ConversationItemView(
              id: 1,
              speaker: 'person',
              author: 'alice',
              ticketId: 'T-qa-1',
              origin: ConversationOrigin.direct,
              text: 'Does cache-read < 0.1 incur extra fee?',
              at: 1700000001000,
            ),
            ConversationItemView(
              id: 2,
              speaker: 'role',
              author: 'Developer',
              role: 'Developer',
              ticketId: 'T-qa-1',
              origin: ConversationOrigin.forwarded,
              originMeta: ConversationOriginMeta(
                sourceKind: 'role',
                ticketId: 'T-qa-1',
                role: 'Developer',
                answersTo: ConversationReplyRef(
                  id: 1,
                  author: 'alice',
                  preview: 'Does cache-read < 0.1 incur extra fee?',
                ),
              ),
              status: 'ready',
              taskCard: TaskCardMeta(
                ticketId: 'T-qa-1',
                title: 'Cache pricing',
                role: 'Developer',
                phase: TicketPhase.ended,
                event: 'ready',
                summary: r'No extra fee below $0.10/M.',
              ),
              text: r'No extra fee below $0.10/M.',
              at: 1700000002000,
            ),
            ConversationItemView(
              id: 3,
              speaker: 'role',
              author: 'Developer',
              role: 'Developer',
              ticketId: 'T-qa-1',
              origin: ConversationOrigin.forwarded,
              originMeta: ConversationOriginMeta(
                sourceKind: 'role',
                ticketId: 'T-qa-1',
                role: 'Developer',
                answersTo: ConversationReplyRef(
                  id: 99,
                  author: 'alice',
                  preview: 'What about exactly 0.10?',
                ),
              ),
              status: 'ready',
              taskCard: TaskCardMeta(
                ticketId: 'T-qa-1',
                title: 'Cache pricing',
                role: 'Developer',
                phase: TicketPhase.ended,
                event: 'ready',
                summary: r'At exactly $0.10/M the fee still applies.',
              ),
              text: r'At exactly $0.10/M the fee still applies.',
              at: 1700000003000,
            ),
          ],
        );
        await pumpShell(tester, fake: fake);

        expect(find.textContaining('已折叠'), findsNothing);
        expect(find.byKey(const Key('shell.quietFold.fold:2:3')), findsNothing);
        expect(
          find.textContaining(r'No extra fee below $0.10/M.'),
          findsOneWidget,
        );
        expect(
          find.textContaining(r'At exactly $0.10/M the fee still applies.'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'Right Dock active card Quote + InlineQuestionCard Recommended/Quote work inside FScaffold',
      (tester) async {
        final fake =
            FakeTransport(
                initialProjects: const [
                  ProjectView(
                    name: 'acme-api',
                    kind: 'local',
                    path: '/tmp/acme-api',
                    ownerRole: 'coder',
                  ),
                ],
                initialTickets: const [
                  TicketSummary(
                    id: 'T-live-1',
                    shortName: 't-live-1',
                    title: 'Cursor pagination',
                    project: 'acme-api',
                    role: 'coder',
                    phase: TicketPhase.working,
                  ),
                  TicketSummary(
                    id: 'T-ask-2',
                    shortName: 't-ask-2',
                    title: 'Rate-limit storage',
                    project: 'acme-api',
                    role: 'coder',
                    phase: TicketPhase.personAnswer,
                  ),
                ],
                initialConversation: const [
                  ConversationItemView(
                    id: 21,
                    speaker: 'router',
                    author: 'router',
                    origin: ConversationOrigin.direct,
                    text: 'Please choose storage backend.',
                    at: 1700000004000,
                    questionCard: QuestionCardMeta(
                      questionId: 'Q-rec-1',
                      callerKind: 'role',
                      role: 'coder',
                      ticketId: 'T-ask-2',
                      title: 'Rate-limit storage',
                      questions: [
                        QuestionItemMeta(
                          id: 'q1',
                          prompt: 'Where should the counters live?',
                          options: [
                            QuestionOptionMeta(
                              key: 'redis',
                              label: 'Redis, shared by all instances（推荐）',
                            ),
                            QuestionOptionMeta(
                              key: 'mem',
                              label: 'In memory, per instance',
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              )
              ..currentQuestions = const [
                QuestionCardMeta(
                  questionId: 'Q-rec-1',
                  callerKind: 'role',
                  role: 'coder',
                  ticketId: 'T-ask-2',
                  title: 'Rate-limit storage',
                  questions: [
                    QuestionItemMeta(
                      id: 'q1',
                      prompt: 'Where should the counters live?',
                      options: [
                        QuestionOptionMeta(
                          key: 'redis',
                          label: 'Redis, shared by all instances（推荐）',
                        ),
                        QuestionOptionMeta(
                          key: 'mem',
                          label: 'In memory, per instance',
                        ),
                      ],
                    ),
                  ],
                ),
              ];

        await pumpShell(tester, fake: fake);

        final shellCtx = tester.element(
          find.byKey(const Key('shell.expandedLayout')),
        );
        shellCtx.read<TicketBoardCubit>().mergeActivities('T-live-1', const [
          TicketActivity(
            id: 1,
            assignmentId: 'a-live',
            kind: 'text',
            text: 'Cursor encoding is in.',
            at: 1700000002000,
          ),
        ]);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));

        String composerText() => tester
            .widget<EditableText>(
              find.descendant(
                of: find.byKey(const Key('shell.composerField')),
                matching: find.byType(EditableText),
              ),
            )
            .controller
            .text;

        // InlineQuestionCard displays quiet '推荐' text, #acme-api tag, and
        // inline Quote button that appends to the main composer inside FScaffold.
        expect(find.text('推荐'), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(
              const Key('shell.conversation.questionCard.Q-rec-1'),
            ),
            matching: find.textContaining('#acme-api'),
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.byKey(const Key('shell.questionCard.quote.Q-rec-1')),
        );
        await tester.pump(const Duration(milliseconds: 100));
        expect(composerText(), contains('Rate-limit storage'));
      },
    );

    testWidgets(
      'Top Project Scope Switcher governs Plans and Board counts and opens Settings Projects',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'app',
              kind: 'local',
              path: '/tmp/app',
              ownerRole: 'coder',
            ),
            ProjectView(
              name: 'web',
              kind: 'local',
              path: '/tmp/web',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-app-1',
              shortName: 'app-1',
              title: 'App working task',
              project: 'app',
              phase: TicketPhase.working,
            ),
            TicketSummary(
              id: 'T-app-2',
              shortName: 'app-2',
              title: 'App review task',
              project: 'app',
              phase: TicketPhase.personReview,
            ),
            TicketSummary(
              id: 'T-web-1',
              shortName: 'web-1',
              title: 'Web question task',
              project: 'web',
              phase: TicketPhase.personAnswer,
            ),
          ],
        );
        fake.currentPlans = [
          const PlanDetailView(
            id: 1,
            slug: 'plan-app',
            title: 'App rollout plan',
            project: 'app',
            status: PlanStatus.executing,
            createdAt: 1000,
            updatedAt: 2000,
          ),
          const PlanDetailView(
            id: 2,
            slug: 'plan-web',
            title: 'Web redesign plan',
            project: 'web',
            status: PlanStatus.pendingReview,
            createdAt: 1000,
            updatedAt: 2000,
          ),
        ];

        await pumpShell(tester, fake: fake);

        // Shared project scope selector lives in the top shell header; no duplicate in sidebar.
        expect(
          find.byKey(const Key('shell.sidebar.projectSwitcher')),
          findsNothing,
        );
        final switcher = find.byKey(
          const Key('shell.header.projectScopeSelector'),
        );
        expect(switcher, findsOneWidget);
        expect(find.byKey(const Key('shell.nav.welcome')), findsNothing);
        expect(
          tester.getRect(find.byKey(const Key('shell.routerEntryTile'))).bottom,
          lessThanOrEqualTo(
            tester.getRect(find.byKey(const Key('shell.nav.work'))).top,
          ),
        );
        // 定时任务 sits BELOW 工作 in the 自动化 group.
        expect(
          tester.getRect(find.byKey(const Key('shell.nav.work'))).bottom,
          lessThanOrEqualTo(
            tester.getRect(find.byKey(const Key('shell.nav.cron'))).top,
          ),
        );

        // Initial global counts: 3 non-archived work tickets and 2 active plans.
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.nav.work')),
            matching: find.text('3'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.sidebar.plan.plan-app')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.sidebar.plan.plan-web')),
          findsOneWidget,
        );

        // Select project 'app' -> filters Work count (2) and active plans (1) + surfaces hidden dot.
        await tester.tap(switcher);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.app')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(
          find.descendant(of: switcher, matching: find.textContaining('app')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.header.projectScope.hiddenAttentionDot')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.nav.work')),
            matching: find.text('2'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.sidebar.plan.plan-app')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.sidebar.plan.plan-web')),
          findsNothing,
        );

        // One-click clear restores '全部', Work (3), and both plans.
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.clear')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const Key('shell.header.projectScope.clear')),
          findsNothing,
        );
        expect(
          find.descendant(of: switcher, matching: find.textContaining('全部')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: find.byKey(const Key('shell.nav.work')),
            matching: find.text('3'),
          ),
          findsOneWidget,
        );

        // Opening switcher and choosing '管理 / 新建项目' navigates to Settings -> Projects.
        await tester.tap(switcher);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        await tester.tap(
          find.byKey(const Key('shell.header.projectScope.manageProjects')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(find.byKey(const Key('shell.settingsStage')), findsOneWidget);
        expect(find.byKey(const Key('shell.projectsStage')), findsOneWidget);
      },
    );

    testWidgets(
      'InlineQuestionCard remember toggle lets user persist answer to project/role/global memory',
      (tester) async {
        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(
              name: 'acme-api',
              kind: 'local',
              path: '/tmp/acme-api',
              ownerRole: 'coder',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-ask-mem',
              shortName: 't-ask-mem',
              title: 'Verify choice',
              project: 'acme-api',
              role: 'coder',
              phase: TicketPhase.personAnswer,
            ),
          ],
          initialConversation: const [
            ConversationItemView(
              id: 31,
              speaker: 'router',
              author: 'router',
              origin: ConversationOrigin.direct,
              text: 'Please choose verification device.',
              at: 1700000005000,
              questionCard: QuestionCardMeta(
                questionId: 'Q-mem-1',
                callerKind: 'role',
                role: 'coder',
                ticketId: 'T-ask-mem',
                title: '验证设备选择',
                questions: [
                  QuestionItemMeta(
                    id: 'dev',
                    prompt: '使用什么设备复验？',
                    options: [
                      QuestionOptionMeta(key: 'real', label: '真机 iPhone 16'),
                      QuestionOptionMeta(key: 'sim', label: '模拟器'),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );

        await tester.binding.setSurfaceSize(const Size(1280, 820));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        addTearDown(conn.close);
        await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: conn));
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'alice-token',
          ),
        );
        await tester.pumpAndSettle();

        final toggle = find.byKey(
          const Key('shell.questionCard.rememberToggle.Q-mem-1'),
        );
        await tester.ensureVisible(toggle);
        await tester.tap(toggle);
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(
            const Key('shell.questionCard.rememberScope.Q-mem-1.project'),
          ),
        );
        await tester.enterText(
          find.byKey(const Key('shell.questionCard.rememberKey.Q-mem-1')),
          'verify.device',
        );
        await tester.tap(
          find.byKey(const Key('shell.questionCard.option.Q-mem-1.dev.real')),
        );
        await tester.pumpAndSettle();

        expect(fake.answeredQuestions.length, 1);
        expect(
          fake.answeredQuestions.last.remember,
          const QuestionRememberOption(
            scopeKind: 'project',
            scopeId: 'acme-api',
            key: 'verify.device',
          ),
        );
        expect(
          fake.currentMemories.any(
            (m) =>
                m.scopeKind == 'project' &&
                m.scopeId == 'acme-api' &&
                m.key == 'verify.device',
          ),
          isTrue,
        );
      },
    );
    testWidgets(
      'RightPanelTaskDetail composer hides Main-Session routing and scope pills while Main Session keeps them',
      (tester) async {
        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport(
          initialProjects: const [
            ProjectView(name: 'demo', kind: 'local', path: '/tmp/demo'),
          ],
          initialRoles: const [
            RoleView(
              name: 'coder',
              prompt: 'Write code',
              providerName: 'anthropic',
              providerKind: 'approved_saas',
              modelId: 'claude-opus-5-5',
              workers: ['w-coder'],
              collaboration: 'solo',
            ),
          ],
          initialTickets: const [
            TicketSummary(
              id: 'T-ROUTING-1',
              shortName: 't-routing-1',
              title: 'Inspect routing bar visibility',
              project: 'demo',
              role: 'coder',
              phase: TicketPhase.personAnswer,
            ),
          ],
          initialInputs: const {
            'T-ROUTING-1': [
              TicketInput(
                id: 'trigger:t-routing-1',
                author: 'alice',
                source: 'gui',
                text: 'Check composer pills',
                at: 1000,
              ),
            ],
          },
          initialMessages: const {
            'T-ROUTING-1': [
              TicketMessage(id: 1, body: 'Looking into it', at: 2000),
            ],
          },
        );

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() {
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

        final shellCtx = tester.element(
          find.byKey(const Key('shell.expandedLayout')),
        );
        shellCtx.read<TicketBoardCubit>().projectScopeChanged('demo');
        layoutCubit.openWork(mode: 'kanban');
        shellCtx.read<TicketDetailBloc>().add(
          const TicketPanelOpened('T-ROUTING-1'),
        );
        shellCtx.read<ShellLayoutCubit>().openInspector();
        await tester.pumpAndSettle();

        final detailFinder = find.byType(RightPanelTaskDetail);
        expect(detailFinder, findsOneWidget);
        expect(
          find.descendant(
            of: detailFinder,
            matching: find.byKey(const Key('shell.composer.attachMenuButton')),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(of: detailFinder, matching: find.text('回复将发送到此任务')),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: detailFinder,
            matching: find.byKey(const Key('shell.composer.routingBar')),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: detailFinder,
            matching: find.byKey(const Key('shell.composer.responderHint')),
          ),
          findsNothing,
        );
        expect(
          find.descendant(
            of: detailFinder,
            matching: find.byKey(const Key('shell.composer.projectScopePill')),
          ),
          findsNothing,
        );
        expect(
          find.descendant(of: detailFinder, matching: find.text('将由主会话自动分派')),
          findsNothing,
        );

        // Main Session composer keeps routing trigger and project scope pill.
        layoutCubit.selectSection(NavSection.workbench);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.routingBar')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.routeTrigger')),
          findsOneWidget,
        );
        expect(find.text('自动分配'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.composer.projectScopePill')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'NavSection.mcps renders Paseo-style rows, search, compact switches, overflow menu, and drill-down detail view',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport();
        fake.currentIntegrations = [
          const IntegrationView(
            id: 'gitlab-mock',
            kind: 'mcp',
            name: 'GitLab Mock',
            enabled: true,
            settings: {
              'transport': 'stdio',
              'command': 'node',
              'args': ['server.mjs'],
              'accessMode': 'read_only',
            },
            secretStatus: {
              'env.GITLAB_TOKEN': IntegrationSecretStatusView(
                configured: true,
                hint: 'glpat-…908',
              ),
            },
            status: IntegrationRuntimeStatusView(
              state: 'connected',
              toolCount: 1,
              tools: [
                McpToolSummaryView(
                  name: 'get_merge_request',
                  description: '读取 MR 详情',
                  readOnlyHint: true,
                ),
              ],
            ),
          ),
          const IntegrationView(
            id: 'docs-http',
            kind: 'mcp',
            name: 'Docs HTTP',
            enabled: false,
            settings: {
              'transport': 'http',
              'url': 'https://docs.example.com/mcp',
              'accessMode': 'read_write',
            },
            status: IntegrationRuntimeStatusView(state: 'idle', toolCount: 0),
          ),
          const IntegrationView(
            id: 'plug-hidden',
            kind: 'plugin',
            name: 'Plugin Hidden In McpStage',
            enabled: true,
            settings: {'command': 'node'},
            status: IntegrationRuntimeStatusView(state: 'connected'),
          ),
        ];
        fake.currentWatches = [
          const ExternalWatchView(
            id: 'wch_908',
            ownerKind: 'plan',
            ownerId: '15',
            integrationId: 'gitlab-mock',
            mode: 'mcp_poll',
            label: 'MR908 merged',
          ),
        ];

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() {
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

        layoutCubit.selectSection(NavSection.mcps);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.mcpsStage')), findsOneWidget);
        expect(find.text('已配置 · 2'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.mcps.row.gitlab-mock')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mcps.row.docs-http')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.mcps.row.plug-hidden')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.integrations.watchesSummary')),
          findsOneWidget,
        );
        expect(find.textContaining('MR908 merged'), findsOneWidget);
        expect(find.textContaining('mcps.yaml'), findsNothing);

        // Search filters MCP rows.
        await tester.enterText(
          find.byKey(const Key('shell.mcps.search')),
          'docs',
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mcps.row.gitlab-mock')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.mcps.row.docs-http')),
          findsOneWidget,
        );
        await tester.enterText(find.byKey(const Key('shell.mcps.search')), '');
        await tester.pumpAndSettle();

        // Compact switch toggles enabled state directly.
        await tester.tap(
          find.byKey(const Key('shell.mcps.toggle.gitlab-mock')),
        );
        await tester.pumpAndSettle();
        expect(fake.calls.contains('integrations/save:gitlab-mock'), isTrue);

        // Overflow menu triggers sync all.
        await tester.tap(find.byKey(const Key('shell.mcps.moreMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.mcps.menu.sync')));
        await tester.pumpAndSettle();
        expect(fake.calls.contains('integrations/sync:all'), isTrue);

        // Drill down into detail view.
        await tester.tap(find.byKey(const Key('shell.mcps.row.gitlab-mock')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mcps.detail.gitlab-mock')),
          findsOneWidget,
        );
        expect(find.text('get_merge_request'), findsOneWidget);
        final testBtnFinder = find.byKey(
          const Key('shell.mcps.detail.testButton'),
        );
        await tester.ensureVisible(testBtnFinder);
        await tester.pumpAndSettle();
        await tester.tap(testBtnFinder);
        await tester.pumpAndSettle();
        expect(fake.calls.contains('integrations/test:gitlab-mock'), isTrue);
        final backFinder = find.byKey(const Key('shell.mcps.detail.back'));
        await tester.ensureVisible(backFinder);
        await tester.pumpAndSettle();
        await tester.tap(backFinder);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.mcpsStage')), findsOneWidget);
      },
    );

    testWidgets(
      'McpDetailView supports KV rows, collapsible advanced section, and IntegrationEditorDialog uses FSelect dropdowns',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport();
        fake.currentIntegrations = [
          const IntegrationView(
            id: 'gitlab-selfhosted',
            kind: 'mcp',
            name: 'GitLab (gitlab.example.com)',
            enabled: true,
            settings: {
              'transport': 'stdio',
              'command': '/opt/homebrew/bin/glab',
              'args': ['mcp', 'serve'],
              'env': {'GITLAB_HOST': ''},
              'envKeys': ['GITLAB_HOST'],
              'accessMode': 'read_only',
              'allowedTools': ['glab_auth_status', 'glab_mr_*'],
              'timeoutMs': 20000,
            },
            secretStatus: {
              'env.GITLAB_HOST': IntegrationSecretStatusView(
                configured: true,
                hint: 'gl…com',
              ),
            },
          ),
        ];

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() {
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

        layoutCubit.selectSection(NavSection.mcps);
        await tester.pumpAndSettle();

        // Open detail view and test inline editing.
        await tester.tap(
          find.byKey(const Key('shell.mcps.row.gitlab-selfhosted')),
        );
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.mcps.detail.args')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.mcps.detail.kvKey.0')),
          findsOneWidget,
        );
        expect(find.textContaining('允许 2 条规则'), findsOneWidget);
        final advancedToggleFinder = find.byKey(
          const Key('shell.mcps.detail.advancedToggle'),
        );
        await tester.ensureVisible(advancedToggleFinder);
        await tester.pumpAndSettle();
        await tester.tap(advancedToggleFinder);
        await tester.pumpAndSettle();
        expect(find.text('允许工具白名单'), findsOneWidget);

        final addKvFinder = find.byKey(const Key('shell.mcps.detail.addKv'));
        await tester.ensureVisible(addKvFinder);
        await tester.pumpAndSettle();
        await tester.tap(addKvFinder);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mcps.detail.kvKey.1')),
          findsOneWidget,
        );
        final kvRemoveFinder = find.byKey(
          const Key('shell.mcps.detail.kvRemove.1'),
        );
        await tester.ensureVisible(kvRemoveFinder);
        await tester.pumpAndSettle();
        await tester.tap(kvRemoveFinder);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.mcps.detail.kvKey.1')),
          findsNothing,
        );

        final saveFinder = find.byKey(
          const Key('shell.integrations.editor.save'),
        );
        await tester.ensureVisible(saveFinder);
        await tester.pumpAndSettle();
        await tester.tap(saveFinder);
        await tester.pumpAndSettle();
        expect(
          fake.calls.contains('integrations/save:gitlab-selfhosted'),
          isTrue,
        );

        // Return to list and open Add MCP dialog via header primary CTA.
        final backFinder = find.byKey(const Key('shell.mcps.detail.back'));
        await tester.ensureVisible(backFinder);
        await tester.pumpAndSettle();
        await tester.tap(backFinder);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.mcps.addButton')));
        await tester.pumpAndSettle();

        expect(find.text('添加 MCP 服务'), findsOneWidget);
        expect(find.textContaining('mcps.yaml'), findsNothing);
        expect(find.textContaining('L2 审批'), findsNothing);
        // Dropdown shows selected option and hides unselected option until tapped.
        expect(find.text('本地命令 (stdio)'), findsOneWidget);
        expect(find.text('远程服务 (HTTP)'), findsNothing);
        await tester.tap(
          find.byKey(const Key('shell.integrations.editor.transport')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('远程服务 (HTTP)').last);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.integrations.editor.url')),
          findsOneWidget,
        );

        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'NavSection.plugins renders unified Paseo-style rows, switch enable with required-field redirect, webhook URL in detail view, and hides internal jargon',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport();
        fake.currentIntegrations = [
          const IntegrationView(
            id: 'flood-bot',
            kind: 'plugin',
            name: 'Flood Bot',
            enabled: true,
            settings: {'command': '/opt/homebrew/bin/node'},
            status: IntegrationRuntimeStatusView(
              state: 'error',
              circuitOpen: true,
              lastError: 'circuit_open: sustained flood',
              webhookUrl: 'http://127.0.0.1:7788/webhooks/flood-bot',
              pluginMeta: PluginRuntimeMetaView(
                name: 'flood-bot',
                sourceName: 'floodbot',
                display: PluginDisplayMetaView(
                  label: '防洪测试',
                  avatar: 'lucide:zap',
                  accentColor: '#EF4444',
                ),
                capabilities: {
                  'channel': {'inbound': true, 'outbound': true},
                  'webhookTransform': true,
                },
              ),
            ),
          ),
          const IntegrationView(
            id: 'oauth-mail',
            kind: 'plugin',
            name: 'OAuth Mail',
            enabled: true,
            settings: {'command': '/opt/homebrew/bin/node'},
            status: IntegrationRuntimeStatusView(
              state: 'auth_required',
              lastError: 'refresh token expired',
            ),
          ),
        ];
        fake.currentInstalledPlugins = const [
          InstalledPluginView(
            id: 'mail-bridge',
            name: 'Mail Bridge',
            version: '1.0.0',
            sourceName: 'mailbridge',
            humanChannel: false,
            display: PluginDisplayMetaView(
              label: '邮件桥',
              avatar: 'lucide:mail',
              accentColor: '#FC6D26',
            ),
            command: '/opt/homebrew/bin/node',
            args: ['/tmp/mail-bridge/index.mjs'],
            capabilities: {'notices': true},
            configSchema: [
              PluginConfigFieldView(
                key: 'imapHost',
                label: 'IMAP Host',
                type: 'string',
                requiredField: true,
              ),
              PluginConfigFieldView(
                key: 'imapPassword',
                label: 'IMAP Password',
                type: 'secret',
                requiredField: true,
              ),
            ],
            dir: '/tmp/mail-bridge',
          ),
        ];

        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() {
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

        layoutCubit.selectSection(NavSection.plugins);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.pluginsStage')), findsOneWidget);
        expect(find.text('已安装 · 3'), findsOneWidget);
        expect(find.text('双向渠道'), findsNothing);
        expect(find.text('sa-ext/v1'), findsNothing);
        expect(find.text('已暂停'), findsOneWidget);
        expect(find.text('需登录'), findsOneWidget);

        // Open flood-bot detail view -> webhook callback URL & circuit-open banner
        await tester.tap(find.byKey(const Key('shell.plugins.row.flood-bot')));
        await tester.pumpAndSettle();
        expect(
          find.text('http://127.0.0.1:7788/webhooks/flood-bot'),
          findsOneWidget,
        );
        expect(find.textContaining('插件因高频异常已自动暂停'), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.plugins.detail.back')));
        await tester.pumpAndSettle();

        // Toggling a plugin with missing required fields opens its detail view inline
        await tester.tap(
          find.byKey(const Key('shell.plugins.toggle.mail-bridge')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.plugins.detail.mail-bridge')),
          findsOneWidget,
        );
        expect(find.text('保存并启用'), findsOneWidget);
        await tester.enterText(
          find.byKey(const Key('shell.integrations.editor.schema.imapHost')),
          'imap.example.test',
        );
        await tester.enterText(
          find.byKey(
            const Key('shell.integrations.editor.schema.imapPassword'),
          ),
          'secret-pw-123',
        );
        await tester.tap(find.byKey(const Key('shell.plugins.detail.save')));
        await tester.pumpAndSettle();

        expect(fake.calls.contains('integrations/save:mail-bridge'), isTrue);
        final saved = fake.currentIntegrations.firstWhere(
          (i) => i.id == 'mail-bridge',
        );
        expect(saved.kind, 'plugin');
        expect(saved.enabled, isTrue);
        expect(
          (saved.settings['config'] as Map<String, dynamic>)['imapHost'],
          'imap.example.test',
        );
        expect(
          (saved.settings['secrets'] as Map<String, dynamic>)['imapPassword'],
          'secret-pw-123',
        );
      },
    );

    testWidgets(
      'SourceDisplayScope renders plugin avatar label and PersonBubbleMeta micro-label',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: const Scaffold(
                body: SourceDisplayScope(
                  sources: {
                    'slack': SourceDisplayMeta(
                      source: 'slack',
                      label: 'Slack',
                      avatar: '💬',
                      accentColorHex: '#4A154B',
                      humanChannel: true,
                      integrationId: 'slack-team',
                    ),
                  },
                  child: Column(
                    children: [
                      PersonSourceAvatar(source: 'slack'),
                      PersonBubbleMeta(
                        speaker: 'alice',
                        showSpeaker: true,
                        sourceLabel: 'Slack',
                        sourceTooltip: 'slack-team',
                        timeText: '19:30',
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('💬'), findsOneWidget);
        expect(find.text('· Slack'), findsOneWidget);
        expect(find.text('alice'), findsOneWidget);
      },
    );

    testWidgets(
      'PluginSchemaFieldInput boolean checkbox lays out label horizontally',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: SizedBox(
                  width: 480,
                  child: PluginSchemaFieldInput(
                    field: const PluginConfigFieldView(
                      key: 'replyInThread',
                      label: '群聊按话题回复',
                      type: 'boolean',
                      description: '群聊中默认以话题（thread）形式回复消息。',
                    ),
                    boolValue: true,
                    onBoolChanged: (_) {},
                    onEnumChanged: (_) {},
                    onSecretClearChanged: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final labelSize = tester.getSize(find.text('群聊按话题回复'));
        expect(labelSize.width, greaterThan(labelSize.height));
        expect(labelSize.height, lessThan(40));

        // Enum fields render as FSelect dropdown with unified form field label.
        String? pickedEnum;
        await tester.pumpWidget(
          MaterialApp(
            home: AppTheme(
              data: systemCjkLightDesktopTheme,
              child: Scaffold(
                body: SizedBox(
                  width: 480,
                  child: PluginSchemaFieldInput(
                    field: const PluginConfigFieldView(
                      key: 'chatMode',
                      label: '触发范围',
                      type: 'enum',
                      options: [
                        PluginConfigFieldOptionView(
                          value: 'p2p_and_mention',
                          label: '私聊 + @机器人',
                        ),
                        PluginConfigFieldOptionView(
                          value: 'p2p_only',
                          label: '仅私聊',
                        ),
                      ],
                    ),
                    enumValue: 'p2p_and_mention',
                    onBoolChanged: (_) {},
                    onEnumChanged: (v) => pickedEnum = v,
                    onSecretClearChanged: (_) {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.integrations.editor.schema.chatMode')),
          findsOneWidget,
        );
        expect(find.text('触发范围'), findsOneWidget);
        expect(find.text('私聊 + @机器人'), findsOneWidget);
        expect(find.text('仅私聊'), findsNothing);
        await tester.tap(
          find.byKey(const Key('shell.integrations.editor.schema.chatMode')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('仅私聊').last);
        await tester.pumpAndSettle();
        expect(pickedEnum, 'p2p_only');
      },
    );

    testWidgets('InstalledPluginView parses v1 manifest fields', (
      tester,
    ) async {
      final manifest = InstalledPluginView.fromJson({
        'id': 'lark-cli',
        'name': '飞书机器人',
        'version': '1.0.0',
        'entry': {
          'command': 'node',
          'args': ['./index.mjs'],
        },
        'installMeta': {'mode': 'link', 'sourceDir': '/tmp/lark-cli'},
        'auth': {'mode': 'external_cli'},
        'compatibilityError': 'plugin requires Hub ">=9.0.0"',
        'prerequisiteStatus': [
          {
            'id': 'lark-cli',
            'label': '飞书 CLI',
            'kind': 'binary',
            'command': 'lark-cli',
            'status': 'missing',
            'installCommand': 'brew install larksuite/tap/lark-cli',
          },
        ],
      });
      expect(manifest.installMode, 'link');
      expect(manifest.authMode, 'external_cli');
      expect(manifest.compatibilityError, 'plugin requires Hub ">=9.0.0"');
      expect(manifest.prerequisiteStatus, hasLength(1));
      expect(manifest.prerequisiteStatus.first.status, 'missing');
    });
  });
}

class _InFlightInstructRaceTransport extends FakeTransport {
  final Completer<AskResult> instructCompleter = Completer<AskResult>();
  final Completer<void> pollConvCompleter = Completer<void>();
  final List<String> updatedRefs = [];
  bool _interceptedPoll = false;
  bool replyReady = false;

  @override
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
  }) {
    return instructCompleter.future;
  }

  @override
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    int? limit,
    String? to,
    int waitMs = 0,
  }) async {
    if (!instructCompleter.isCompleted && !_interceptedPoll) {
      _interceptedPoll = true;
      await pollConvCompleter.future;
    }
    return super.conversation(
      after: after,
      before: before,
      limit: limit,
      to: to,
      waitMs: waitMs,
    );
  }

  @override
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  }) async {
    updatedRefs.add(ref);
    if (ref.startsWith('pending:')) {
      return const TicketUpdatesSnapshot(outcome: 'unknown', settled: false);
    }
    if (ref == 'gui:instruct:req-race-1') {
      if (!replyReady) {
        return const TicketUpdatesSnapshot(outcome: 'queued', settled: false);
      }
      return const TicketUpdatesSnapshot(
        outcome: 'handled_direct',
        settled: true,
      );
    }
    return super.updates(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      waitMs: waitMs,
      includeInputs: includeInputs,
      includeMessages: includeMessages,
      inputsAfter: inputsAfter,
    );
  }
}

class _HandledDirectFakeTransport extends FakeTransport {
  bool _replied = false;

  @override
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
  }) async {
    return AskResult(
      disposition: 'queued',
      triggerId: 'gui:instruct:$requestId',
    );
  }

  @override
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  }) async {
    if (ref.startsWith('gui:instruct:')) {
      if (!_replied) {
        _replied = true;
        currentConversation.add(
          ConversationItemView(
            id: 901,
            speaker: 'router',
            author: 'router',
            text: '已在编辑器中打开 `src/hub/hub.ts` 并定位到第 685 行。',
            at: DateTime.now().millisecondsSinceEpoch,
          ),
        );
      }
      return const TicketUpdatesSnapshot(
        outcome: 'handled_direct',
        settled: true,
      );
    }
    return super.updates(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      waitMs: waitMs,
      includeInputs: includeInputs,
      includeMessages: includeMessages,
      inputsAfter: inputsAfter,
    );
  }
}

class _EvalFailedFakeTransport extends FakeTransport {
  @override
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
  }) async {
    return AskResult(
      disposition: 'queued',
      triggerId: 'gui:instruct:$requestId',
    );
  }

  @override
  Future<TicketUpdatesSnapshot> updates({
    required String ref,
    int after = 0,
    int? activityAfter,
    int waitMs = 0,
    bool includeInputs = false,
    bool includeMessages = true,
    int? inputsAfter,
  }) async {
    if (ref == 'gui:instruct:req-eval-fail-1') {
      return const TicketUpdatesSnapshot(
        outcome: 'eval_failed',
        reason: 'model_error',
        detail: '429 usage limit reached',
        settled: true,
      );
    }
    return super.updates(
      ref: ref,
      after: after,
      activityAfter: activityAfter,
      waitMs: waitMs,
      includeInputs: includeInputs,
      includeMessages: includeMessages,
      inputsAfter: inputsAfter,
    );
  }
}

class _FakeImagePickerPort implements ImagePickerPort {
  final Future<List<PickedImageFile>> Function() _handler;
  int? lastMaxImageBytes;

  _FakeImagePickerPort(this._handler);

  @override
  Future<List<PickedImageFile>> pickImages({int? maxImageBytes}) {
    lastMaxImageBytes = maxImageBytes;
    return _handler();
  }
}
