import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/async_state_widgets.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/artifact_detail_dialog.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/artifact_search_bar.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

void main() {
  group('DeliverableView source metadata', () {
    test('fromJson parses project, plan, and sourceSession fields', () {
      final ticketDeliv = DeliverableView.fromJson(const {
        'reportId': 12,
        'ticketId': 'T-12',
        'ticketTitle': 'Audit Auth',
        'assignmentId': 'A-12',
        'role': 'writer',
        'projectId': 'proj_alpha',
        'project': 'alpha',
        'planId': 5,
        'planSlug': 'auth-hardening',
        'planTitle': 'Auth Hardening',
        'sourceSession': {'kind': 'ticket', 'ticketId': 'T-12'},
        'status': 'ready',
        'kind': 'report',
        'title': 'Auth Audit',
        'at': 1000,
      });
      expect(ticketDeliv.projectId, 'proj_alpha');
      expect(ticketDeliv.project, 'alpha');
      expect(ticketDeliv.planId, 5);
      expect(ticketDeliv.planSlug, 'auth-hardening');
      expect(ticketDeliv.planTitle, 'Auth Hardening');
      expect(ticketDeliv.sourceSessionKind, 'ticket');
      expect(ticketDeliv.hasSourceTicket, isTrue);
      expect(ticketDeliv.hasSourcePlan, isTrue);
      expect(ticketDeliv.canJumpToSource, isTrue);

      final planDeliv = DeliverableView.fromJson(const {
        'reportId': -1000001,
        'ticketId': 'plan:v2-rollout',
        'assignmentId': 'plan:7:artifact:spec',
        'sourceSession': {
          'kind': 'plan',
          'planId': 7,
          'planSlug': 'v2-rollout',
        },
        'status': 'ready',
        'kind': 'document',
        'curated': true,
        'title': 'Rollout Spec',
        'at': 2000,
      });
      expect(planDeliv.planId, 7);
      expect(planDeliv.resolvedPlanSlug, 'v2-rollout');
      expect(planDeliv.hasSourceTicket, isFalse);
      expect(planDeliv.hasSourcePlan, isTrue);
      expect(planDeliv.canJumpToSource, isTrue);
    });
  });

  testWidgets(
    'Global Artifacts tab excludes handoffs, searches project/kind, and jumps back to ticket/plan',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport(
        initialProjects: const [
          ProjectView(
            name: 'acme/app',
            kind: 'git',
            gitUrl: 'https://github.com/acme/app.git',
          ),
          ProjectView(
            name: 'beta/api',
            kind: 'git',
            gitUrl: 'https://github.com/beta/api.git',
          ),
        ],
      );
      fake.currentDeliverables = const [
        DeliverableView(
          reportId: 101,
          ticketId: 'T-101',
          ticketTitle: 'Fix cumulative usage',
          assignmentId: 'A-1',
          role: 'coder',
          projectId: 'proj_acme',
          project: 'acme/app',
          sourceSessionKind: 'ticket',
          status: 'ready',
          kind: 'report',
          title: 'Auth Audit Report',
          body: 'Detailed findings.',
          at: 3000,
        ),
        DeliverableView(
          reportId: -1000001,
          ticketId: 'plan:v2-rollout',
          ticketTitle: 'V2 Rollout',
          assignmentId: 'plan:7:artifact:spec',
          role: 'writer',
          projectId: 'proj_beta',
          project: 'beta/api',
          planId: 7,
          planSlug: 'v2-rollout',
          planTitle: 'V2 Rollout',
          sourceSessionKind: 'plan',
          status: 'ready',
          kind: 'document',
          curated: true,
          title: 'Rollout Spec',
          body: 'Checklist for rollout.',
          at: 2500,
        ),
        DeliverableView(
          reportId: 102,
          ticketId: 'T-101',
          ticketTitle: 'Fix cumulative usage',
          assignmentId: 'A-2',
          role: 'coder',
          project: 'acme/app',
          status: 'ready',
          kind: 'handoff',
          title: 'Internal Handoff Note',
          body: 'Should never appear.',
          at: 4000,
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

      layoutCubit.openWork(mode: 'artifacts');
      await tester.pumpAndSettle();

      // Excludes handoff from rows; redundant subheader is gone.
      expect(
        find.byKey(const Key('shell.board.view.artifacts')),
        findsOneWidget,
      );
      expect(find.textContaining('全部产物'), findsNothing);
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsMatchCount')),
        findsNothing,
      );
      expect(find.text('Internal Handoff Note'), findsNothing);
      expect(find.text('Auth Audit Report'), findsOneWidget);
      expect(find.text('Rollout Spec'), findsOneWidget);

      // Search by project name.
      final searchField = find.byKey(
        const Key('shell.rightPanel.artifactsSearch'),
      );
      await tester.enterText(searchField, 'beta/api');
      await tester.pumpAndSettle();
      expect(find.text('Rollout Spec'), findsOneWidget);
      expect(find.text('Auth Audit Report'), findsNothing);

      // Search by kind key/label.
      await tester.enterText(searchField, 'report');
      await tester.pumpAndSettle();
      expect(find.text('Auth Audit Report'), findsOneWidget);
      expect(find.text('Rollout Spec'), findsNothing);

      // Clear search and jump back to originating ticket conversation from dialog.
      await tester.enterText(searchField, '');
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.inspector.deliverable.101')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.artifactDialog')), findsOneWidget);
      expect(find.text('查看原会话'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('shell.artifactDialog.jumpToSource')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.artifactDialog')), findsNothing);
      expect(
        find.byKey(const Key('shell.rightPanel.taskDetail')),
        findsOneWidget,
      );

      // Close task detail tab in Right Dock, then return to Work Artifacts library and jump to plan.
      await tester.tap(find.byKey(const Key('shell.rightDock.close.ticket')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('shell.board.view.artifacts')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(const Key('shell.inspector.deliverable.-1000001')),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.artifactDialog')), findsOneWidget);
      expect(find.text('查看所属计划'), findsOneWidget);
      await tester.tap(
        find.byKey(const Key('shell.artifactDialog.jumpToSource')),
      );
      await tester.pumpAndSettle();
      expect(layoutCubit.state.section, NavSection.work);
      expect(layoutCubit.state.boardViewMode, 'plans');
    },
  );

  testWidgets(
    'GitHub-style artifact search bar supports autocomplete, keyboard nav, negation, active pills, and clear',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport(
        initialProjects: const [
          ProjectView(
            name: 'acme/app',
            kind: 'git',
            gitUrl: 'https://github.com/acme/app.git',
          ),
          ProjectView(
            name: 'beta/api',
            kind: 'git',
            gitUrl: 'https://github.com/beta/api.git',
          ),
        ],
      );
      fake.currentDeliverables = const [
        DeliverableView(
          reportId: 101,
          ticketId: 'T-101',
          ticketTitle: 'Fix cumulative usage',
          assignmentId: 'A-1',
          role: 'coder',
          projectId: 'proj_acme',
          project: 'acme/app',
          sourceSessionKind: 'ticket',
          status: 'ready',
          kind: 'report',
          title: 'Auth Audit Report',
          body: 'Detailed findings.',
          at: 3000,
        ),
        DeliverableView(
          reportId: -1000001,
          ticketId: 'plan:v2-rollout',
          ticketTitle: 'V2 Rollout',
          assignmentId: 'plan:7:artifact:spec',
          role: 'writer',
          projectId: 'proj_beta',
          project: 'beta/api',
          planId: 7,
          planSlug: 'v2-rollout',
          planTitle: 'V2 Rollout',
          sourceSessionKind: 'plan',
          status: 'ready',
          kind: 'document',
          curated: true,
          title: 'Rollout Spec',
          body: 'Checklist for rollout.',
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

      layoutCubit.openWork(mode: 'artifacts');
      await tester.pumpAndSettle();

      final searchField = find.byKey(
        const Key('shell.rightPanel.artifactsSearch'),
      );

      // 1. Tap search field -> opens autocomplete popover with qualifiers & quick filters.
      await tester.tap(searchField);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.rightPanel.artifactSuggestions')),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const Key('shell.rightPanel.artifactSuggestion.qual.project'),
        ),
        findsOneWidget,
      );
      expect(
        find.byKey(
          const Key('shell.rightPanel.artifactSuggestion.quick.is.curated'),
        ),
        findsOneWidget,
      );

      // 2. Click project: -> transitions to project values; click beta/api -> filters & closes.
      await tester.tap(
        find.byKey(
          const Key('shell.rightPanel.artifactSuggestion.qual.project'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const Key('shell.rightPanel.artifactSuggestion.val.project.beta/api'),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(
          const Key('shell.rightPanel.artifactSuggestion.val.project.beta/api'),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.rightPanel.artifactSuggestions')),
        findsNothing,
      );
      expect(find.text('匹配 1 / 2'), findsOneWidget);
      expect(find.text('Rollout Spec'), findsOneWidget);
      expect(find.text('Auth Audit Report'), findsNothing);
      expect(
        find.byKey(const Key('shell.rightPanel.artifactChip.project:beta/api')),
        findsOneWidget,
      );

      // 3. Remove active pill -> restores all artifacts.
      await tester.tap(
        find.byKey(
          const Key('shell.rightPanel.artifactChip.project:beta/api.remove'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsMatchCount')),
        findsNothing,
      );
      expect(find.text('Auth Audit Report'), findsOneWidget);
      expect(find.text('Rollout Spec'), findsOneWidget);

      // 4. Keyboard completion: type `ro` -> Tab inserts `role:` -> ArrowDown + Enter picks first value.
      await tester.tap(searchField);
      await tester.pumpAndSettle();
      await tester.enterText(searchField, 'ro');
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      expect(
        find.byKey(
          const Key('shell.rightPanel.artifactSuggestion.val.role.coder'),
        ),
        findsOneWidget,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('匹配 1 / 2'), findsOneWidget);

      // 5. Clear button clears query and closes popover.
      await tester.tap(
        find.byKey(const Key('shell.rightPanel.artifactsSearch.clear')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsMatchCount')),
        findsNothing,
      );
      expect(
        find.byKey(const Key('shell.rightPanel.artifactSuggestions')),
        findsNothing,
      );

      // 6. Negation filters out matching role.
      await tester.enterText(searchField, '-role:coder');
      await tester.pumpAndSettle();
      expect(find.text('匹配 1 / 2'), findsOneWidget);
      expect(find.text('Rollout Spec'), findsOneWidget);
      expect(find.text('Auth Audit Report'), findsNothing);
      expect(
        find.byKey(const Key('shell.rightPanel.artifactChip.-role:coder')),
        findsOneWidget,
      );

      // 7. Filtered empty state exposes clear filters button.
      await tester.enterText(searchField, 'definitely-no-match');
      await tester.pumpAndSettle();
      expect(find.text('匹配 0 / 2 · 已包含产物正文搜索'), findsOneWidget);
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsClearFilters')),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const Key('shell.rightPanel.artifactsClearFilters')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsMatchCount')),
        findsNothing,
      );
    },
  );

  testWidgets(
    'ArtifactDetailDialog keeps long PR and link chips on one line, ellipsized inside the dialog',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = (call.arguments as Map?)?['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      const pr =
          'https://github.com/acme/app/pull/1234567890?w=1&x=2&y=3&z=4&long=1';
      const longLink =
          'https://client-ci.example.com/projects/18/pipelines/7458355684876592160/orders?currentPage=1&pageSize=10';
      const shortLink = 'https://ci.example.com/a';
      const deliverable = DeliverableView(
        reportId: 301,
        ticketId: 'T-301',
        ticketTitle: 'S5 Debug REPRO 开关 + 重出包回执',
        assignmentId: 'A-301',
        status: 'ready',
        kind: 'file',
        title: 'S5 Debug REPRO 开关 + 重出包回执',
        pr: pr,
        links: [longLink, shortLink],
        at: 3000,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light().copyWith(
            extensions: const [AppVisualTokens.light],
          ),
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: Builder(
              builder: (context) => Center(
                child: SaButton.custom(
                  key: const Key('test.openArtifactDialog'),
                  onPressed: () =>
                      showArtifactDetailDialog(context, deliverable),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('test.openArtifactDialog')));
      await tester.pumpAndSettle();

      // No RenderFlex overflow: every chip stays inside the dialog body.
      expect(tester.takeException(), isNull);
      final dialog = tester.getRect(
        find.byKey(const Key('shell.artifactDialog')),
      );
      for (final label in [pr, longLink, shortLink]) {
        final text = tester.widget<Text>(find.text(label));
        expect(text.maxLines, 1, reason: '$label must stay on one line');
        expect(text.overflow, TextOverflow.ellipsis);
        final rect = tester.getRect(find.text(label));
        expect(rect.right, lessThanOrEqualTo(dialog.right));
      }

      // Ellipsized chips still copy the full value, and short ones keep their width.
      await tester.tap(find.text(longLink));
      await tester.pumpAndSettle();
      expect(copied, longLink);
      expect(
        tester.getRect(find.text(shortLink)).width,
        lessThan(tester.getRect(find.text(longLink)).width),
      );
    },
  );

  testWidgets(
    'ArtifactQueryEditingController highlights qualifiers, negations, and IME composing underline',
    (tester) async {
      late TextSpan builtSpan;
      final controller = ArtifactQueryEditingController();
      addTearDown(controller.dispose);
      controller.value = const TextEditingValue(
        text: 'project:acme -role:coder inbox',
        selection: TextSelection.collapsed(offset: 30),
        composing: TextRange(start: 25, end: 28),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light().copyWith(
            extensions: const [AppVisualTokens.light],
          ),
          home: AppTheme(
            data: systemCjkLightDesktopTheme,
            child: Builder(
              builder: (context) {
                builtSpan = controller.buildTextSpan(
                  context: context,
                  style: const TextStyle(fontSize: 13),
                  withComposing: true,
                );
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      final spans = builtSpan.children!.whereType<TextSpan>().toList();
      final combined = spans.map((s) => s.text ?? '').join();
      expect(combined, 'project:acme -role:coder inbox');

      final posKey = spans.firstWhere((s) => s.text == 'project:');
      final posVal = spans.firstWhere((s) => s.text == 'acme');
      expect(posKey.style?.color, AppVisualTokens.light.link);
      expect(posKey.style?.fontWeight, FontWeight.w400);
      expect(posVal.style?.color, AppVisualTokens.light.link);
      expect(posVal.style?.fontWeight, FontWeight.w600);
      expect(
        posVal.style?.backgroundColor,
        AppVisualTokens.light.statusInfoSurface,
      );

      final negKey = spans.firstWhere((s) => s.text == '-role:');
      final negVal = spans.firstWhere((s) => s.text == 'coder');
      expect(negKey.style?.color, AppVisualTokens.light.dangerText);
      expect(negKey.style?.fontWeight, FontWeight.w400);
      expect(
        negKey.style?.backgroundColor,
        AppVisualTokens.light.dangerSurface,
      );
      expect(negVal.style?.color, AppVisualTokens.light.dangerText);
      expect(negVal.style?.fontWeight, FontWeight.w600);

      final composingSlice = spans.firstWhere((s) => s.text == 'inb');
      expect(composingSlice.style?.decoration, TextDecoration.underline);
    },
  );

  group('Deliverables library fetch errors and retry', () {
    test('TicketDetailBloc records globalDeliverablesError, preserves it on TicketPanelClosed, and clears on retry success', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport();
      fake.deliverablesError = const SuperAgentApiException(
        503,
        'network error: connection refused',
      );

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      addTearDown(() async {
        await detail.close();
        await board.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);

      detail.add(const GlobalDeliverablesRequested());
      await detail.stream.firstWhere(
        (s) =>
            !s.loadingGlobalDeliverables && s.globalDeliverablesError != null,
      );
      expect(detail.state.globalDeliverablesError, '无法连接到 Hub，请检查服务是否正在运行');

      // Closing the ticket panel must preserve globalDeliverablesError.
      detail.add(const TicketPanelClosed());
      await Future<void>.delayed(Duration.zero);
      expect(detail.state.globalDeliverablesError, '无法连接到 Hub，请检查服务是否正在运行');

      // Succeeding on retry clears the error and populates deliverables.
      fake.deliverablesError = null;
      fake.currentDeliverables = const [
        DeliverableView(
          reportId: 201,
          ticketId: 'T-201',
          ticketTitle: 'Recovered Artifact',
          assignmentId: 'A-201',
          role: 'coder',
          status: 'ready',
          kind: 'report',
          title: 'Recovered Report',
          body: 'Body',
          at: 1000,
        ),
      ];

      detail.add(const GlobalDeliverablesRequested());
      await detail.stream.firstWhere(
        (s) => !s.loadingGlobalDeliverables && s.globalDeliverables.isNotEmpty,
      );
      expect(detail.state.globalDeliverablesError, isNull);
      expect(detail.state.globalDeliverables, hasLength(1));
    });

    testWidgets(
      'DeliverablesLibraryView shows AsyncErrorCard on initial failure, recovers on retry, and keeps cached items visible on refresh failure',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        fake.deliverablesError = const SuperAgentApiException(
          408,
          'request timed out',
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

        layoutCubit.openWork(mode: 'artifacts');
        await tester.pumpAndSettle();

        // Initial fetch failure renders AsyncErrorCard instead of empty copy.
        expect(
          find.byKey(const Key('shell.rightPanel.artifactsError')),
          findsOneWidget,
        );
        expect(find.byType(AsyncErrorCard), findsOneWidget);
        expect(find.text('请求超时，Hub 暂未响应，请稍后重试'), findsOneWidget);
        expect(find.text('还没有产物'), findsNothing);

        // Retry recovers and renders loaded deliverables.
        fake.deliverablesError = null;
        fake.currentDeliverables = const [
          DeliverableView(
            reportId: 301,
            ticketId: 'T-301',
            ticketTitle: 'Deliverable Recovery',
            assignmentId: 'A-301',
            role: 'coder',
            status: 'ready',
            kind: 'report',
            title: 'Post-Retry Deliverable',
            body: 'Loaded after retry.',
            at: 2000,
          ),
        ];

        await tester.tap(
          find.byKey(const Key('shell.rightPanel.artifactsRetry')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.rightPanel.artifactsError')),
          findsNothing,
        );
        expect(find.text('Post-Retry Deliverable'), findsOneWidget);

        // Subsequent manual refresh failure keeps cached items visible with banner above.
        fake.deliverablesError = const SuperAgentApiException(
          503,
          'network error: hub unreachable',
        );
        await tester.tap(
          find.byKey(const Key('shell.rightPanel.artifactsRefresh')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.rightPanel.artifactsError')),
          findsOneWidget,
        );
        expect(find.text('无法连接到 Hub，请检查服务是否正在运行'), findsOneWidget);
        expect(find.text('Post-Retry Deliverable'), findsOneWidget);
      },
    );

    testWidgets(
      'DeliverablesLibraryView still shows empty-library copy when fetch succeeds with no items',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = FakeTransport();
        fake.currentDeliverables = const [];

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

        layoutCubit.openWork(mode: 'artifacts');
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.rightPanel.artifactsError')),
          findsNothing,
        );
        expect(find.text('还没有产物'), findsOneWidget);
      },
    );

    test('TicketDetailBloc ignores in-flight global deliverables result and error after disconnect reset', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      Completer<List<DeliverableView>>? pendingDeliverables;
      final fake = _ControlledDeliverablesTransport(
        onDeliverables: () {
          final c = pendingDeliverables;
          if (c != null) return c.future;
          return Future.value(const []);
        },
      );

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final board = TicketBoardCubit(connection: conn);
      final detail = TicketDetailBloc(connection: conn, board: board);
      addTearDown(() async {
        await detail.close();
        await board.close();
        await conn.close();
      });

      // 1. Stale success completing after disconnect must not populate reset state.
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);

      pendingDeliverables = Completer<List<DeliverableView>>();
      detail.add(const GlobalDeliverablesRequested());
      await detail.stream.firstWhere((s) => s.loadingGlobalDeliverables);

      conn.add(const ConnectionDisconnected());
      await conn.stream.firstWhere((s) => !s.isConnected);
      await Future<void>.delayed(Duration.zero);

      pendingDeliverables.complete(const [
        DeliverableView(
          reportId: 901,
          ticketId: 'T-901',
          ticketTitle: 'Stale',
          assignmentId: 'A-901',
          role: 'coder',
          status: 'ready',
          kind: 'report',
          title: 'Stale Deliverable',
          body: 'Should be dropped',
          at: 1000,
        ),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(detail.state.globalDeliverables, isEmpty);
      expect(detail.state.globalDeliverablesError, isNull);
      expect(detail.state.loadingGlobalDeliverables, isFalse);

      // 2. Stale error completing after disconnect must not write error into reset state.
      pendingDeliverables = null;
      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);

      pendingDeliverables = Completer<List<DeliverableView>>();
      detail.add(const GlobalDeliverablesRequested());
      await detail.stream.firstWhere((s) => s.loadingGlobalDeliverables);

      conn.add(const ConnectionDisconnected());
      await conn.stream.firstWhere((s) => !s.isConnected);
      await Future<void>.delayed(Duration.zero);

      pendingDeliverables.completeError(
        const SuperAgentApiException(503, 'network error: stale failure'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(detail.state.globalDeliverables, isEmpty);
      expect(detail.state.globalDeliverablesError, isNull);
      expect(detail.state.loadingGlobalDeliverables, isFalse);
    });
  });

  testWidgets(
    'DeliverablesLibraryView requests bounded summaries, renders via ListView.builder, and lazily loads & caches body in ArtifactDetailDialog',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final bodyCompleter = Completer<List<DeliverableView>>();
      final recordedCalls =
          <
            ({String? ticketId, int? limit, bool? includeBody, int? reportId})
          >[];
      final fake = _LazyBodyTestTransport(
        recordedCalls: recordedCalls,
        bodyCompleter: bodyCompleter,
      );
      fake.currentDeliverables = const [
        DeliverableView(
          reportId: 501,
          ticketId: 'T-501',
          ticketTitle: 'Lazy Body Ticket',
          assignmentId: 'A-501',
          role: 'coder',
          status: 'ready',
          kind: 'report',
          title: 'Lazy Markdown Report',
          body: 'Full lazy markdown content from Hub.',
          links: ['https://example.com/report-501'],
          at: 5000,
        ),
        DeliverableView(
          reportId: 502,
          ticketId: 'T-502',
          ticketTitle: 'PR Only Ticket',
          assignmentId: 'A-502',
          role: 'coder',
          status: 'ready',
          kind: 'pr',
          title: 'PR Only Deliverable',
          pr: 'https://github.com/acme/app/pull/42',
          at: 4000,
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
          hubUrl: 'http://127.0.0.1:4242',
          token: 'test-token',
        ),
      );
      await tester.pumpAndSettle();

      // Hub connect must not send global deliverables RPC while library is closed.
      expect(recordedCalls, isEmpty);

      // Open Deliverables Library.
      layoutCubit.openWork(mode: 'artifacts');
      await tester.pumpAndSettle();

      // Confirm bounded summary request: limit: 201 (200 + 1 for hasMore), includeBody: false.
      expect(recordedCalls.length, 1);
      expect(recordedCalls.single.ticketId, isNull);
      expect(
        recordedCalls.single.limit,
        TicketDetailBloc.globalDeliverablesLimit + 1,
      );
      expect(recordedCalls.single.includeBody, isFalse);
      expect(recordedCalls.single.reportId, isNull);

      // Confirm ListView uses SliverChildBuilderDelegate (ListView.builder) and ValueKey(reportId).
      final listViewFinder = find.descendant(
        of: find.byKey(const Key('shell.rightPanel.artifactsTab')),
        matching: find.byType(ListView),
      );
      expect(listViewFinder, findsOneWidget);
      final listView = tester.widget<ListView>(listViewFinder);
      expect(listView.childrenDelegate, isA<SliverChildBuilderDelegate>());
      expect(find.byKey(const ValueKey(501)), findsOneWidget);

      // Tap row to open ArtifactDetailDialog -> triggers lazy body fetch.
      await tester.tap(find.text('Lazy Markdown Report'));
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('shell.artifactDialog')), findsOneWidget);
      expect(
        find.byKey(const Key('shell.artifactDialog.loadingBody')),
        findsOneWidget,
      );
      final copyButtonLoading = tester.widget<SaButton>(
        find.byKey(const Key('shell.artifactDialog.copy')),
      );
      expect(copyButtonLoading.onPressed, isNull);
      expect(recordedCalls.length, 2);
      expect(recordedCalls.last.reportId, 501);
      expect(recordedCalls.last.includeBody, isTrue);
      expect(recordedCalls.last.limit, 1);

      // Complete lazy body fetch -> dialog renders full body and enables copy button.
      bodyCompleter.complete([fake.currentDeliverables.first]);
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.artifactDialog.loadingBody')),
        findsNothing,
      );
      final copyButtonLoaded = tester.widget<SaButton>(
        find.byKey(const Key('shell.artifactDialog.copy')),
      );
      expect(copyButtonLoaded.onPressed, isNotNull);
      expect(
        find.textContaining('Full lazy markdown content from Hub.'),
        findsOneWidget,
      );

      // Refreshing global deliverables while dialog is open must NOT hang the dialog.
      await tester.tap(find.byKey(const Key('shell.artifactDialog.close')));
      await tester.pumpAndSettle();

      // Reopen the same dialog -> cached in TicketDetailBloc, zero extra RPC calls.
      await tester.tap(find.text('Lazy Markdown Report'));
      await tester.pumpAndSettle();

      expect(
        find.textContaining('Full lazy markdown content from Hub.'),
        findsOneWidget,
      );
      expect(recordedCalls.length, 2);

      // Trigger a hub.changed plan.artifact_published while dialog is open and library is mounted:
      // library refreshes without hanging the open dialog.
      fake.hubChangesController.add(
        const HubChangeEvent(kind: 'plan.artifact_published', planId: 1),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('shell.artifactDialog.loadingBody')),
        findsNothing,
      );
      expect(
        find.textContaining('Full lazy markdown content from Hub.'),
        findsOneWidget,
      );
      expect(recordedCalls.length, 3);
    },
  );

  testWidgets(
    'DeliverablesLibraryView surfaces truncation with Load More and refreshes on hub.changed while ignoring ticket.activity',
    (tester) async {
      final fake = FakeTransport();
      final totalItems = TicketDetailBloc.globalDeliverablesLimit + 5;
      fake.currentDeliverables = [
        for (var i = 0; i < totalItems; i++)
          DeliverableView(
            reportId: 1000 + i,
            ticketId: 'T-$i',
            ticketTitle: 'Ticket $i',
            assignmentId: 'A-$i',
            status: 'ready',
            kind: 'document',
            title: 'Artifact #$i',
            body: 'Body $i',
            at: 2000000 - i,
          ),
      ];
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final layoutCubit = ShellLayoutCubit(storage: storage);

      tester.view.physicalSize = const Size(1440, 900);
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
          hubUrl: 'http://127.0.0.1:4242',
          token: 'test-token',
        ),
      );
      await tester.pumpAndSettle();

      layoutCubit.openWork(mode: 'artifacts');
      await tester.pumpAndSettle();
      expect(fake.deliverablesCalls.length, 1);

      // Non-deliverable hub.changed events must NOT invalidate/refetch globalDeliverables.
      for (final noisyEvent in const [
        HubChangeEvent(kind: 'ticket.activity', ticketId: 'T-0'),
        HubChangeEvent(kind: 'outbox.sent', ticketId: 'T-0'),
        HubChangeEvent(kind: 'assignment.accepted', ticketId: 'T-0'),
        HubChangeEvent(kind: 'assignment.ended', ticketId: 'T-0'),
        HubChangeEvent(kind: 'ticket.phase_changed', ticketId: 'T-0'),
        HubChangeEvent(kind: 'question', ticketId: 'T-0'),
        HubChangeEvent(kind: 'watches', ticketId: 'T-0'),
        HubChangeEvent(kind: 'effect.claims_reclaimed', ticketId: 'T-0'),
      ]) {
        fake.hubChangesController.add(noisyEvent);
      }
      await tester.pumpAndSettle();
      expect(fake.deliverablesCalls.length, 1);

      // Scroll to bottom to verify truncation indicator & Load More button.
      final listViewFinder = find.descendant(
        of: find.byKey(const Key('shell.rightPanel.artifactsTab')),
        matching: find.byType(ListView),
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('shell.rightPanel.artifactsTruncated')),
        600,
        scrollable: find.descendant(
          of: listViewFinder,
          matching: find.byType(Scrollable),
        ),
      );
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsTruncated')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsLoadMore')),
        findsOneWidget,
      );

      // Tap Load More -> requests limit 400 + 1 and clears truncation indicator.
      await tester.tap(
        find.byKey(const Key('shell.rightPanel.artifactsLoadMore')),
      );
      await tester.pumpAndSettle();
      expect(fake.deliverablesCalls.length, 2);
      expect(
        fake.deliverablesCalls.last.limit,
        TicketDetailBloc.globalDeliverablesLimit * 2 + 1,
      );
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsTruncated')),
        findsNothing,
      );

      // Subsequent hub.changed invalidation must keep the expanded Load More limit (400 + 1),
      // not reset back to 200 + 1.
      fake.hubChangesController.add(
        const HubChangeEvent(kind: 'report.received', ticketId: 'T-0'),
      );
      await tester.pumpAndSettle();
      expect(fake.deliverablesCalls.length, 3);
      expect(
        fake.deliverablesCalls.last.limit,
        TicketDetailBloc.globalDeliverablesLimit * 2 + 1,
      );
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsTruncated')),
        findsNothing,
      );

      // Manual refresh must also preserve the expanded Load More limit.
      await tester.tap(
        find.byKey(const Key('shell.rightPanel.artifactsRefresh')),
      );
      await tester.pumpAndSettle();
      expect(fake.deliverablesCalls.length, 4);
      expect(
        fake.deliverablesCalls.last.limit,
        TicketDetailBloc.globalDeliverablesLimit * 2 + 1,
      );
    },
  );

  testWidgets(
    'DeliverablesLibraryView keeps truncation notice and Load More in project-scoped and search-filtered empty states',
    (tester) async {
      final fake = FakeTransport();
      final limit = TicketDetailBloc.globalDeliverablesLimit;
      fake.currentDeliverables = [
        for (var i = 0; i < limit; i++)
          DeliverableView(
            reportId: 2000 + i,
            ticketId: 'T-alpha-$i',
            ticketTitle: 'Alpha Ticket $i',
            assignmentId: 'A-alpha-$i',
            project: 'alpha',
            status: 'ready',
            kind: 'document',
            title: 'Alpha Artifact #$i',
            body: 'Body $i',
            at: 3000000 - i,
          ),
        DeliverableView(
          reportId: 2999,
          ticketId: 'T-beta-old',
          ticketTitle: 'Beta Legacy Ticket',
          assignmentId: 'A-beta-old',
          project: 'beta',
          status: 'ready',
          kind: 'document',
          title: 'Legacy Beta Spec',
          body: 'Older deliverable beyond initial 200.',
          at: 1000,
        ),
      ];
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final bloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final layoutCubit = ShellLayoutCubit(storage: storage);

      tester.view.physicalSize = const Size(1440, 900);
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
          hubUrl: 'http://127.0.0.1:4242',
          token: 'test-token',
        ),
      );
      await tester.pumpAndSettle();

      layoutCubit.openWork(mode: 'artifacts');
      await tester.pumpAndSettle();

      final artifactsTab = find.byKey(
        const Key('shell.rightPanel.artifactsTab'),
      );
      final boardCubit = BlocProvider.of<TicketBoardCubit>(
        tester.element(artifactsTab),
      );

      // 1. Qualifier-only search-filtered empty state while truncated: offers both "清除筛选" and "加载更多".
      boardCubit.artifactsSearchChanged('project:beta');
      await tester.pumpAndSettle();
      expect(find.text('最近 $limit 条产物中暂无匹配项'), findsOneWidget);
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsClearFilters')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsTruncated')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsLoadMore')),
        findsOneWidget,
      );

      // 2. Project-scoped empty state while truncated: does NOT say "还没有产物", shows Load More.
      boardCubit.artifactsSearchChanged('');
      boardCubit.projectScopeChanged('beta');
      await tester.pumpAndSettle();
      expect(find.text('还没有产物'), findsNothing);
      expect(find.text('最近 $limit 条产物中暂无匹配项'), findsOneWidget);
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsTruncated')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsLoadMore')),
        findsOneWidget,
      );

      // Tapping Load More loads the older beta deliverable and displays it.
      await tester.tap(
        find.byKey(const Key('shell.rightPanel.artifactsLoadMore')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Legacy Beta Spec'), findsOneWidget);
      expect(
        find.byKey(const Key('shell.rightPanel.artifactsTruncated')),
        findsNothing,
      );
    },
  );

  test('TicketDetailBloc preserves body caches across _openTicket, enforces LRU cap without mutating globalDeliverables, and trims hasBody consistently', () async {
    // 1. DeliverableView hasBody whitespace trimming parity.
    const wsCtor = DeliverableView(
      reportId: 1,
      ticketId: 'T-1',
      assignmentId: 'A-1',
      status: 'ready',
      body: '   \n\t  ',
      at: 1000,
    );
    expect(wsCtor.hasBody, isFalse);
    final wsJson = DeliverableView.fromJson({
      'reportId': 1,
      'ticketId': 'T-1',
      'assignmentId': 'A-1',
      'status': 'ready',
      'body': '   ',
      'at': 1000,
    });
    expect(wsJson.hasBody, isFalse);
    expect(wsCtor.copyWithBody('  ').hasBody, isFalse);

    // 2. TicketDetailBloc body cache preservation, LRU cap (30), single storage, and epoch guard.
    final fake = FakeTransport();
    fake.currentDeliverables = [
      for (var i = 1; i <= 35; i++)
        DeliverableView(
          reportId: i,
          ticketId: 'T-101',
          assignmentId: 'A-$i',
          status: 'ready',
          kind: 'document',
          title: 'Doc $i',
          body: 'Body $i',
          at: 1000 + i,
        ),
    ];
    SharedPreferences.setMockInitialValues({});
    final storage = ConnectionStorage(await SharedPreferences.getInstance());
    final connection = ConnectionBloc(
      clientFactory: ({required baseUrl, required token}) => fake,
      storage: storage,
    );
    final board = TicketBoardCubit(connection: connection);
    final detail = TicketDetailBloc(connection: connection, board: board);
    addTearDown(() async {
      await detail.close();
      await board.close();
      await connection.close();
    });

    connection.add(
      const ConnectionRequested(
        hubUrl: 'http://127.0.0.1:4242',
        token: 'test-token',
      ),
    );
    await connection.stream.firstWhere((s) => s.isConnected);

    detail.add(const GlobalDeliverablesRequested());
    await detail.stream.firstWhere((s) => s.globalDeliverablesLoaded);
    expect(detail.state.globalDeliverables.length, 35);
    expect(
      detail.state.globalDeliverables.every((d) => d.body == null),
      isTrue,
    );

    // Fetch 32 bodies -> LRU cap keeps at most 30, globalDeliverables remains body == null.
    for (var i = 1; i <= 32; i++) {
      detail.add(DeliverableBodyRequested(i));
      await detail.stream.firstWhere((s) => s.deliverableBodies.containsKey(i));
    }
    expect(detail.state.deliverableBodies.length, 30);
    expect(detail.state.deliverableBodies.containsKey(1), isFalse);
    expect(detail.state.deliverableBodies.containsKey(2), isFalse);
    expect(detail.state.deliverableBodies.containsKey(32), isTrue);
    expect(
      detail.state.globalDeliverables.every((d) => d.body == null),
      isTrue,
    );

    // Opening a ticket must preserve deliverableBodies!
    detail.add(const TicketPanelOpened('T-101'));
    await detail.stream.firstWhere(
      (s) => s.openTicketId == 'T-101' && !s.isLoading,
    );
    expect(detail.state.deliverableBodies.length, 30);
    expect(detail.state.deliverableBodies[32], 'Body 32');
  });
}

class _LazyBodyTestTransport extends FakeTransport {
  final List<({String? ticketId, int? limit, bool? includeBody, int? reportId})>
  recordedCalls;
  final Completer<List<DeliverableView>> bodyCompleter;

  _LazyBodyTestTransport({
    required this.recordedCalls,
    required this.bodyCompleter,
  });

  @override
  Future<List<DeliverableView>> deliverables({
    String? ticketId,
    int? planId,
    String? project,
    String? query,
    int? limit,
    bool? includeBody,
    int? reportId,
  }) async {
    recordedCalls.add((
      ticketId: ticketId,
      limit: limit,
      includeBody: includeBody,
      reportId: reportId,
    ));
    if (reportId != null && includeBody == true) {
      return bodyCompleter.future;
    }
    return super.deliverables(
      ticketId: ticketId,
      planId: planId,
      project: project,
      query: query,
      limit: limit,
      includeBody: includeBody,
      reportId: reportId,
    );
  }
}

class _ControlledDeliverablesTransport extends FakeTransport {
  final Future<List<DeliverableView>> Function() onDeliverables;

  _ControlledDeliverablesTransport({required this.onDeliverables});

  @override
  Future<List<DeliverableView>> deliverables({
    String? ticketId,
    int? planId,
    String? project,
    String? query,
    int? limit,
    bool? includeBody,
    int? reportId,
  }) => onDeliverables();
}
