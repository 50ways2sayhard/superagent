import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/editorial_card_primitives.dart';
import 'package:superagent_gui/core/widgets/markdown_message_body.dart';
import 'package:superagent_gui/core/widgets/status_indicators.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/cards/control_proposal_card.dart';
import 'package:superagent_gui/features/conversation/ui/cards/inline_task_card.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_bubble.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_minimap.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_scroll_frame.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/router_history_card.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';

Widget _host(
  Widget child, {
  double width = 800,
  double height = 600,
  double? viewportWidth,
}) {
  return MaterialApp(
    theme: ThemeData(extensions: const [AppVisualTokens.light]),
    home: MediaQuery(
      data: MediaQueryData(size: Size(viewportWidth ?? width, height)),
      child: AppTheme(
        data: systemCjkLightDesktopTheme,
        child: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, height: height, child: child),
          ),
        ),
      ),
    ),
  );
}

void main() {
  group('RouterHistoryCard unified ConversationBubble rendering', () {
    testWidgets(
      'renders user ask and reply via ConversationBubble with Markdown, full width, and 32px turn spacing',
      (tester) async {
        const entry = RouterChatEntry(
          requestId: 'req-unified-1',
          text: 'Please check `lib/main.dart` and **summarize**.',
          disposition: 'created',
          ticketId: 'T-42',
          replyPreview: 'All checks passed in `lib/main.dart`.',
          at: 1700000000000,
        );
        const board = TicketBoardState(
          tickets: [
            TicketSummary(
              id: 'T-42',
              shortName: 't-42',
              title: 'Check main.dart',
              phase: TicketPhase.ended,
            ),
          ],
        );

        await tester.pumpWidget(
          _host(
            const SingleChildScrollView(
              child: RouterHistoryCard(
                item: entry,
                conn: HubConnectionState(),
                gov: GovernanceState(),
                board: board,
                session: MainSessionState(),
                userAuthor: 'alice',
              ),
            ),
            width: 768,
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ConversationBubble), findsNWidgets(2));
        expect(find.byType(MarkdownMessageBody), findsNWidgets(2));

        final cardContainer = tester.widget<Container>(
          find.byKey(const Key('shell.routerHistory.req-unified-1')),
        );
        expect(cardContainer.margin, const EdgeInsets.only(bottom: 32));

        // Assistant reply uses full 768px reading column rather than legacy 84%/720px clamp.
        final replyBubbleRect = tester.getRect(
          find.byType(ConversationBubble).last,
        );
        expect(replyBubbleRect.width, 768.0);
      },
    );
  });

  group('Editorial inline cards', () {
    testWidgets(
      'ControlProposalCard uses EditorialCardSurface 18/16/18/14, StatusTone.attention, EditorialCardFooter, and mono diff',
      (tester) async {
        const card = ControlProposalCardMeta(
          proposalId: 'prop-1',
          domain: 'terminal',
          action: 'run_command',
          riskLevel: 'destructive',
          status: 'pending',
          summary: 'Apply pending schema updates',
          diff: ControlProposalDiff(
            items: [
              ControlProposalDiffItem(
                field: 'command',
                after: 'npm run migrate:up',
              ),
              ControlProposalDiffItem(field: 'cwd', after: '/app/backend'),
            ],
          ),
          sourceTicketId: 'T-very-long-source-ticket-identifier-9999',
          createdAt: 1700000000000,
        );

        await tester.pumpWidget(
          _host(
            const SingleChildScrollView(child: ControlProposalCard(card: card)),
            width: 300,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);

        final surface = tester.widget<EditorialCardSurface>(
          find.byType(EditorialCardSurface),
        );
        expect(surface.padding, const EdgeInsets.fromLTRB(18, 16, 18, 14));
        expect(find.byType(EditorialMetaHeader), findsOneWidget);
        expect(find.byType(EditorialCardFooter), findsOneWidget);

        final statusIcon = tester.widget<StatusIcon>(find.byType(StatusIcon));
        expect(statusIcon.tone, StatusTone.attention);

        final statusText = tester.widget<Text>(
          find.byKey(const Key('shell.controlProposal.status.prop-1')),
        );
        expect(statusText.data, '待确认');

        // Command diff uses buildMonoTextStyle font family.
        final cmdText = tester.widget<Text>(
          find.byWidgetPredicate(
            (w) =>
                w is Text &&
                (w.textSpan?.toPlainText().contains('npm run migrate:up') ??
                    false),
          ),
        );
        final rootSpan = cmdText.textSpan! as TextSpan;
        final valueSpan = rootSpan.children![1] as TextSpan;
        final expectedMono = buildMonoTextStyle(fontSize: 12.5);
        expect(valueSpan.style?.fontFamily, expectedMono.fontFamily);
      },
    );

    testWidgets(
      'EditorialCardFooter hugs clickable pill chip on wide panes instead of stretching it',
      (tester) async {
        const card = ControlProposalCardMeta(
          proposalId: 'prop-wide-1',
          domain: 'terminal',
          action: 'run_command',
          riskLevel: 'safe',
          status: 'pending',
          summary: 'Run unit tests',
          diff: ControlProposalDiff(items: []),
          sourceTicketId: 'T-42',
          createdAt: 1700000000000,
        );

        await tester.pumpWidget(
          _host(
            const SingleChildScrollView(child: ControlProposalCard(card: card)),
            width: 680,
          ),
        );
        await tester.pumpAndSettle();

        final chipRect = tester.getRect(
          find.byKey(
            const Key('shell.controlProposal.sourceTicket.prop-wide-1'),
          ),
        );
        final footerRect = tester.getRect(find.byType(EditorialCardFooter));
        // Chip must hug its short label ("来自工单 T-42") rather than stretching
        // across the remaining left width of the 680px card.
        expect(chipRect.width, lessThan(200.0));
        expect(chipRect.width, lessThan(footerRect.width * 0.5));
      },
    );

    testWidgets(
      'InlineTaskCard uses EditorialCardSurface and EditorialCardFooter without overflow on narrow widths',
      (tester) async {
        const card = TaskCardMeta(
          ticketId: 'T-long-identifier-1234567890',
          title: 'Refactor streaming layout',
          phase: TicketPhase.working,
          event: 'created',
          role: 'Engineer',
          summary: 'Unifying routed turns onto ConversationBubble',
          hasFullReport: true,
        );

        await tester.pumpWidget(
          _host(
            const SingleChildScrollView(child: InlineTaskCard(card: card)),
            width: 300,
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byType(EditorialCardSurface), findsOneWidget);
        expect(find.byType(EditorialMetaHeader), findsOneWidget);
        expect(find.byType(EditorialCardFooter), findsOneWidget);
        expect(
          find.byKey(
            const Key('shell.taskCard.open.T-long-identifier-1234567890'),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('ConversationScrollFrame and ConversationMinimap', () {
    test('horizontalMarginFor maps WindowSizeClass to 14 / 20 / 24', () {
      expect(
        ConversationScrollFrame.horizontalMarginFor(WindowSizeClass.compact),
        14.0,
      );
      expect(
        ConversationScrollFrame.horizontalMarginFor(WindowSizeClass.medium),
        20.0,
      );
      expect(
        ConversationScrollFrame.horizontalMarginFor(WindowSizeClass.expanded),
        24.0,
      );
    });

    test('previewCardWidthFor clamps hover preview width to pane width', () {
      expect(ConversationMinimap.previewCardWidthFor(-20), 0.0);
      expect(ConversationMinimap.previewCardWidthFor(0), 0.0);
      expect(ConversationMinimap.previewCardWidthFor(double.nan), 0.0);
      expect(ConversationMinimap.previewCardWidthFor(double.infinity), 300.0);
      expect(ConversationMinimap.previewCardWidthFor(80), 80.0);
      expect(ConversationMinimap.previewCardWidthFor(119), 119.0);
      expect(ConversationMinimap.previewCardWidthFor(120), 120.0);
      expect(ConversationMinimap.previewCardWidthFor(150), 120.0);
      expect(ConversationMinimap.previewCardWidthFor(220), 156.0);
      expect(ConversationMinimap.previewCardWidthFor(500), 300.0);
    });

    testWidgets(
      'ConversationScrollFrame gates ConversationMinimap to non-compact viewports >= 600px',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);

        final turns = [
          MinimapTurn(
            id: 't1',
            targetId: 't1',
            entryIndex: 0,
            totalEntries: 2,
            turnNumber: 1,
            totalTurns: 2,
            promptPreview: 'First turn',
            onTap: () {},
          ),
          MinimapTurn(
            id: 't2',
            targetId: 't2',
            entryIndex: 1,
            totalEntries: 2,
            turnNumber: 2,
            totalTurns: 2,
            promptPreview: 'Second turn',
            onTap: () {},
          ),
        ];

        Widget buildFrame({
          required double paneWidth,
          required double viewportWidth,
        }) {
          return _host(
            ConversationScrollFrame(
              minimapTurns: turns,
              minimapScrollController: controller,
              contentBuilder: (context, contentPadding) => ListView(
                controller: controller,
                padding: contentPadding,
                children: const [Text('Hello')],
              ),
            ),
            width: paneWidth,
            viewportWidth: viewportWidth,
          );
        }

        // Compact viewport (< 600px) hides minimap.
        await tester.pumpWidget(buildFrame(paneWidth: 500, viewportWidth: 500));
        await tester.pumpAndSettle();
        expect(find.byType(ConversationMinimap), findsNothing);

        // Non-compact viewport with narrow pane (< 600px) hides minimap.
        await tester.pumpWidget(buildFrame(paneWidth: 560, viewportWidth: 960));
        await tester.pumpAndSettle();
        expect(find.byType(ConversationMinimap), findsNothing);

        // Non-compact viewport with pane >= 600px shows minimap.
        await tester.pumpWidget(buildFrame(paneWidth: 680, viewportWidth: 960));
        await tester.pumpAndSettle();
        expect(find.byType(ConversationMinimap), findsOneWidget);
      },
    );
  });
}
