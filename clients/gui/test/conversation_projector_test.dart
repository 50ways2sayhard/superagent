import 'dart:convert';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/state/conversation_timeline_projector.dart';
import 'package:superagent_gui/features/conversation/state/service_notice.dart';
import 'package:superagent_gui/features/conversation/ui/chat_scroll_coordinator.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/right_panel_task_detail.dart';

import 'support/fake_transport.dart';

void main() {
  group('isHubServiceNotice & isAckOrServiceNotice', () {
    test(
      'distinguishes Hub service notices from short Router ack prefixes',
      () {
        expect(isHubServiceNotice('On it — tracking as T-1.', 'T-1'), isTrue);
        expect(isHubServiceNotice('已接单，工单号 T-1。', 'T-1'), isTrue);
        expect(isHubServiceNotice('已接单，工单号 T-42。'), isTrue);
        expect(isHubServiceNotice('Carrying that on as part of T-12.'), isTrue);
        expect(isHubServiceNotice('T-42 was closed by alice.', 'T-42'), isTrue);
        expect(isHubServiceNotice('T-99 was closed by bob.'), isTrue);
        expect(isHubServiceNotice('On it (T-101)'), isFalse);
        expect(isHubServiceNotice('On it: investigating now.'), isFalse);
        expect(isHubServiceNotice('Status check passed for T-1.'), isFalse);
        expect(isHubServiceNotice('已收到，正在排查工单 T-1。'), isFalse);

        expect(isAckOrServiceNotice('On it — tracking as T-1.', 'T-1'), isTrue);
        expect(isAckOrServiceNotice('已接单，工单号 T-1。', 'T-1'), isTrue);
        expect(isAckOrServiceNotice('已接单，工单号 T-42。'), isTrue);
        expect(isAckOrServiceNotice('On it: investigating now.'), isTrue);
        expect(isAckOrServiceNotice('On it (queued for worker).'), isTrue);
        expect(
          isAckOrServiceNotice('Carrying that on as part of T-12.'),
          isTrue,
        );
        expect(
          isAckOrServiceNotice('T-42 was closed by alice.', 'T-42'),
          isTrue,
        );
        expect(isAckOrServiceNotice('T-99 was closed by bob.'), isTrue);

        expect(isAckOrServiceNotice(''), isFalse);
        expect(
          isAckOrServiceNotice('Implemented the migration and ran tests.'),
          isFalse,
        );
        expect(isAckOrServiceNotice('Status check passed for T-1.'), isFalse);
      },
    );
  });

  group('projectTaskDetailItems', () {
    const ticket = TicketSummary(
      id: 'T-10',
      shortName: 'T-10',
      title: 'Inspect timeline',
      role: 'reviewer',
      phase: TicketPhase.ended,
    );

    test('keeps image-only inputs, drops blank inputs, and filters service notices', () {
      final pngBytes = utf8.encode('fake-image');
      final items = projectTaskDetailItems(
        ticket: ticket,
        inputs: [
          TicketInput(
            id: 'img-only',
            author: 'alice',
            source: 'gui',
            text: '   ',
            at: 100,
            images: [ImageAttachmentView.fromBytes(pngBytes, 'image/png')],
          ),
          const TicketInput(
            id: 'empty',
            author: 'alice',
            source: 'gui',
            text: '   ',
            at: 150,
          ),
        ],
        messages: const [
          TicketMessage(id: 1, body: 'On it — tracking as T-10.', at: 200),
          TicketMessage(id: 2, body: 'T-10 was closed by alice.', at: 250),
          TicketMessage(id: 3, body: 'All checks passed cleanly.', at: 300),
        ],
        conversationItems: const [],
      );

      expect(items, hasLength(2));
      expect(items[0].isPerson, isTrue);
      expect(items[0].images, hasLength(1));
      expect(items[1].isRole, isTrue);
      expect(items[1].text, 'All checks passed cleanly.');
    });

    test('suppresses duplicate summary/taskCards when full message exists', () {
      const fullMessage =
          'Review completed with 3 concrete issues:\n\n'
          '1. Guard null config.\n2. Dispose stream timer.';
      final items = projectTaskDetailItems(
        ticket: ticket,
        inputs: const [],
        messages: const [TicketMessage(id: 10, body: fullMessage, at: 500)],
        conversationItems: const [
          ConversationItemView(
            id: 1,
            speaker: 'role',
            author: 'reviewer',
            role: 'reviewer',
            ticketId: 'T-10',
            text: 'Review completed with 3 concrete issues:...',
            at: 500,
            taskCard: TaskCardMeta(
              ticketId: 'T-10',
              title: 'Inspect timeline',
              phase: TicketPhase.ended,
              event: 'ready',
              summary: 'Review completed with 3 concrete issues:...',
              hasFullReport: true,
            ),
          ),
          ConversationItemView(
            id: 2,
            speaker: 'role',
            author: 'reviewer',
            role: 'reviewer',
            ticketId: 'T-10',
            text: '1. Guard null config. 2. Dispose stream timer.',
            at: 501,
          ),
        ],
      );

      expect(items, hasLength(1));
      expect(items.single.text, fullMessage);
    });

    test(
      'preserves cards, images, receipts, and originMeta on copyWith strip',
      () {
        final img = ImageAttachmentView.fromBytes(
          utf8.encode('diagram'),
          'image/png',
        );
        const question = QuestionCardMeta(
          questionId: 'q-1',
          callerKind: 'role',
          ticketId: 'T-10',
          questions: [QuestionItemMeta(id: 'item-1', prompt: 'Proceed?')],
        );
        const proposal = ControlProposalCardMeta(
          proposalId: 'prop-1',
          domain: 'roles',
          action: 'update',
          riskLevel: 'medium',
          status: 'pending',
          summary: 'Adjust role model',
        );
        const extraProposal = ControlProposalCardMeta(
          proposalId: 'prop-2',
          domain: 'cron',
          action: 'create',
          riskLevel: 'low',
          status: 'pending',
          summary: 'Add nightly check',
        );
        const receipt = ControlActionReceipt(
          domain: 'ticket',
          action: 'snooze',
          summary: 'Snoozed 1h',
        );
        const planChange = PlanChangeReceiptMeta(
          planId: 7,
          slug: 'phase-3',
          version: 2,
          changeSummary: 'Updated verification step',
        );
        const originMeta = ConversationOriginMeta(
          sourceKind: 'ticket_report',
          ticketId: 'T-10',
          reportId: 88,
        );
        const planCard = PlanCardMeta(
          planId: 7,
          slug: 'phase-3',
          title: 'Phase 3 Plan',
          status: PlanStatus.pendingReview,
        );

        final items = projectTaskDetailItems(
          ticket: ticket,
          inputs: const [],
          messages: const [],
          conversationItems: [
            ConversationItemView(
              id: 41,
              speaker: 'role',
              author: 'reviewer',
              origin: ConversationOrigin.forwarded,
              originMeta: originMeta,
              role: 'reviewer',
              ticketId: 'T-10',
              text: '',
              at: 400,
              images: [img],
              taskCard: const TaskCardMeta(
                ticketId: 'T-10',
                title: 'Self card',
                phase: TicketPhase.working,
                event: 'progress',
                summary: 'Running step',
              ),
              questionCard: question,
              proposalCard: proposal,
              proposalCards: const [proposal, extraProposal],
              actionReceipts: const [receipt],
              planChangeReceipt: planChange,
            ),
            const ConversationItemView(
              id: 42,
              speaker: 'role',
              author: 'planner',
              origin: ConversationOrigin.forwarded,
              role: 'planner',
              ticketId: 'T-10',
              text: 'Plan proposal',
              at: 410,
              planCard: planCard,
            ),
          ],
        );

        expect(items, hasLength(2));
        final stripped = items[0];
        expect(stripped.id, 41);
        expect(stripped.effectiveOrigin, ConversationOrigin.direct);
        expect(stripped.taskCard, isNull);
        expect(stripped.taskCards, isEmpty);
        expect(stripped.images, [img]);
        expect(stripped.questionCard, question);
        expect(stripped.proposalCard, proposal);
        expect(stripped.proposalCards, const [proposal, extraProposal]);
        expect(stripped.actionReceipts, const [receipt]);
        expect(stripped.planChangeReceipt, planChange);
        expect(stripped.originMeta, originMeta);

        final planItem = items[1];
        expect(planItem.effectiveOrigin, ConversationOrigin.forwarded);
        expect(planItem.planCard, planCard);
      },
    );

    test('deduplicates exact, prefix, and 24+ char substring matches while keeping short non-prefix notes and empty-message notes', () {
      const body =
          '## Summary\n\n'
          'Alpha prefix text followed by a unique middle segment '
          '0123456789abcdefghijklmno and trailing tail.';
      // Normalized body:
      // 'SummaryAlphaprefixtextfollowedbyauniquemiddlesegment0123456789abcdefghijklmnoandtrailingtail.'
      final items = projectTaskDetailItems(
        ticket: ticket,
        inputs: const [],
        messages: const [TicketMessage(id: 20, body: body, at: 500)],
        conversationItems: const [
          // Exact match (with markdown, extra spaces, and trailing ellipsis)
          ConversationItemView(
            id: 101,
            speaker: 'role',
            author: 'reviewer',
            role: 'reviewer',
            ticketId: 'T-10',
            text:
                '**Summary** Alpha prefix text followed by a unique middle '
                'segment 0123456789abcdefghijklmno and trailing tail.…',
            at: 501,
          ),
          // Short prefix match (< 24 chars) via startsWith
          ConversationItemView(
            id: 102,
            speaker: 'role',
            author: 'reviewer',
            role: 'reviewer',
            ticketId: 'T-10',
            text: '## Summary Alpha...',
            at: 502,
          ),
          // 24-character substring match in the middle of body (contains)
          ConversationItemView(
            id: 103,
            speaker: 'role',
            author: 'reviewer',
            role: 'reviewer',
            ticketId: 'T-10',
            text: '0123456789abcdefghijklmn',
            at: 503,
          ),
          // 23-character interior substring (< 24 chars, not a prefix) -> MUST BE KEPT
          ConversationItemView(
            id: 104,
            speaker: 'role',
            author: 'reviewer',
            role: 'reviewer',
            ticketId: 'T-10',
            text: '0123456789abcdefghijklm',
            at: 504,
          ),
          // Unmatched long note (>= 24 chars) -> MUST BE KEPT
          ConversationItemView(
            id: 105,
            speaker: 'role',
            author: 'reviewer',
            role: 'reviewer',
            ticketId: 'T-10',
            text: 'Completely distinct follow-up observation for this task.',
            at: 505,
          ),
          // Markdown/whitespace-only note normalizes to empty -> bypasses dedup
          ConversationItemView(
            id: 106,
            speaker: 'role',
            author: 'reviewer',
            role: 'reviewer',
            ticketId: 'T-10',
            text: '*** ...',
            at: 506,
          ),
        ],
      );

      expect(items.map((e) => e.id).toList(), [-2000020, 104, 105, 106]);
    });

    test(
      'matches 24-char substrings at every strided block offset (0..15)',
      () {
        const rawBody =
            'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
        final notes = <ConversationItemView>[
          for (var offset = 0; offset < 16; offset++)
            ConversationItemView(
              id: 200 + offset,
              speaker: 'role',
              author: 'reviewer',
              role: 'reviewer',
              ticketId: 'T-10',
              text: rawBody.substring(offset, offset + 24),
              at: 600 + offset,
            ),
          // Substring at the very end of body
          ConversationItemView(
            id: 250,
            speaker: 'role',
            author: 'reviewer',
            role: 'reviewer',
            ticketId: 'T-10',
            text: rawBody.substring(rawBody.length - 24),
            at: 650,
          ),
        ];

        final items = projectTaskDetailItems(
          ticket: ticket,
          inputs: const [],
          messages: const [TicketMessage(id: 30, body: rawBody, at: 500)],
          conversationItems: notes,
        );

        expect(items, hasLength(1));
        expect(items.single.text, rawBody);
      },
    );

    test('skips deduplication when visibleMessages is empty', () {
      final items = projectTaskDetailItems(
        ticket: ticket,
        inputs: const [],
        messages: const [
          TicketMessage(id: 1, body: 'On it — tracking as T-10.', at: 100),
        ],
        conversationItems: const [
          ConversationItemView(
            id: 301,
            speaker: 'role',
            author: 'reviewer',
            role: 'reviewer',
            ticketId: 'T-10',
            text: 'Preliminary note before any non-service ticket message.',
            at: 200,
          ),
        ],
      );

      expect(items, hasLength(1));
      expect(items.single.id, 301);
    });
  });

  group('RightPanelTaskDetail memoization & ConnectionBloc isolation', () {
    testWidgets(
      'skips recomputation on unchanged parent rebuilds, turn toggles, and ConnectionBloc health checks',
      (tester) async {
        final fake = FakeTransport();
        const ticket = TicketSummary(
          id: 'T-memo',
          shortName: 't-memo',
          title: 'Memoized detail',
          role: 'reviewer',
          phase: TicketPhase.ended,
        );
        fake.currentTickets = [ticket];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final plansBloc = PlansBloc(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detailBloc,
        );
        final layoutCubit = ShellLayoutCubit();

        addTearDown(() async {
          debugOnRebuildDirtyWidget = null;
          await layoutCubit.close();
          await mainSession.close();
          await detailBloc.close();
          await plansBloc.close();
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
        await board.refresh();

        final initialMessages = const <TicketMessage>[
          TicketMessage(id: 1, body: 'Initial review complete.', at: 2000),
        ];
        final initialActivities = const <TicketActivity>[
          TicketActivity(
            id: 1,
            assignmentId: 'A-1',
            kind: 'tool',
            text: 'Bash',
            meta: ActivityMeta(
              callId: 'c-1',
              tool: 'Bash',
              target: 'flutter test',
              status: 'done',
            ),
            at: 1500,
          ),
        ];
        final initialDetail = TicketDetailState(
          ticket: ticket,
          messages: initialMessages,
          activity: initialActivities,
        );
        const initialSession = MainSessionState();
        const initialGov = GovernanceState();

        var projectCalls = 0;
        var splitCalls = 0;
        var rightPanelRebuilds = 0;

        late StateSetter triggerParentRebuild;
        var detail = initialDetail;
        var parentTick = 0;

        tester.view.physicalSize = const Size(1000, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<TicketBoardCubit>.value(value: board),
              BlocProvider<PlansBloc>.value(value: plansBloc),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<MainSessionBloc>.value(value: mainSession),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
            ],
            child: MaterialApp(
              theme: ThemeData.light().copyWith(
                extensions: [AppVisualTokens.light],
              ),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: Scaffold(
                  body: StatefulBuilder(
                    builder: (context, setState) {
                      triggerParentRebuild = setState;
                      return Column(
                        children: [
                          Text('parent-tick-$parentTick'),
                          Expanded(
                            child: RightPanelTaskDetail(
                              ticket: ticket,
                              detail: detail,
                              session: initialSession,
                              gov: initialGov,
                              onProjectItemsComputed: () => projectCalls++,
                              onTurnsSplitComputed: () => splitCalls++,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Initial mount computes projection once (reused from initState in build)
        // and splits turns once.
        expect(projectCalls, 1);
        expect(splitCalls, 1);

        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          if (e.widget is RightPanelTaskDetail) rightPanelRebuilds++;
        };

        // 1. Unchanged parent rebuilds skip both projection and turn splitting.
        triggerParentRebuild(() => parentTick++);
        await tester.pump();
        triggerParentRebuild(() => parentTick++);
        await tester.pump();
        expect(projectCalls, 1);
        expect(splitCalls, 1);

        // 2. Toggling a turn summary skips both projection and turn splitting.
        final turnSummaryFinder = find.byKey(
          const Key('shell.rightPanel.turnSummary.-2000001'),
        );
        expect(turnSummaryFinder, findsOneWidget);
        await tester.tap(turnSummaryFinder);
        await tester.pump();
        await tester.tap(turnSummaryFinder);
        await tester.pump();
        expect(projectCalls, 1);
        expect(splitCalls, 1);

        // 3. ConnectionBloc health-check ticks updating hubStatus do NOT
        // rebuild RightPanelTaskDetail or recompute projection/turns.
        rightPanelRebuilds = 0;
        fake.currentStatus = const HubStatus(
          code: 0,
          items: [
            HubStatusItem(
              kind: 'hub_paused',
              by: 'alice',
              reason: 'maintenance',
            ),
          ],
        );
        conn.add(const ConnectionHealthCheckTicked());
        await conn.stream.firstWhere((s) => s.hubStatus?.isPaused == true);
        await tester.pump();
        expect(
          rightPanelRebuilds,
          0,
          reason: 'Health-check hubStatus updates must not rebuild RightPanelTaskDetail',
        );
        expect(projectCalls, 1);
        expect(splitCalls, 1);

        // 4. Activity-only update recomputes turn splitting once without
        // recomputing projectTaskDetailItems.
        triggerParentRebuild(() {
          detail = detail.copyWith(
            activity: [
              ...initialActivities,
              const TicketActivity(
                id: 2,
                assignmentId: 'A-1',
                kind: 'tool',
                text: 'Read',
                meta: ActivityMeta(
                  callId: 'c-2',
                  tool: 'Read',
                  target: 'lib/main.dart',
                  status: 'done',
                ),
                at: 1600,
              ),
            ],
          );
        });
        await tester.pump();
        expect(projectCalls, 1);
        expect(splitCalls, 2);

        // 5. Message update recomputes projection once (not twice across
        // didUpdateWidget + build) and recomputes turn splitting once.
        triggerParentRebuild(() {
          detail = detail.copyWith(
            messages: [
              ...initialMessages,
              const TicketMessage(id: 2, body: 'Second reply.', at: 3000),
            ],
          );
        });
        await tester.pump();
        expect(projectCalls, 2);
        expect(splitCalls, 3);
      },
    );
  });

  group('ChatScrollCoordinator.syncSlot', () {
    testWidgets(
      'handles slot switching, resetSlotId, send finish, and background push',
      (tester) async {
        final coordinator = ChatScrollCoordinator();
        addTearDown(coordinator.dispose);
        late BuildContext hostContext;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) {
                  hostContext = ctx;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        );

        coordinator.setPaginationAnchor(
          hostContext,
          'shell.scroll.ticket.T-1',
          const ChatPaginationAnchor(anchorSortKey: 12, ticketVisibleStart: 3),
        );
        expect(
          coordinator.paginationAnchorFor(
            hostContext,
            'shell.scroll.ticket.T-1',
          ),
          isNotNull,
        );

        final switched = coordinator.syncSlot(
          hostContext,
          prev: const ChatSlotState(slotId: 'shell.scroll.router'),
          next: const ChatSlotState(
            slotId: 'shell.scroll.ticket.T-1',
            resetSlotId: 'shell.scroll.ticket.T-1',
          ),
          isMounted: () => true,
        );
        expect(switched, isTrue);
        expect(
          coordinator.paginationAnchorFor(
            hostContext,
            'shell.scroll.ticket.T-1',
          ),
          isNull,
        );

        coordinator.onMessageSent(hostContext, isMounted: () => true);
        final afterSend = coordinator.syncSlot(
          hostContext,
          prev: const ChatSlotState(
            slotId: 'shell.scroll.router',
            isSending: true,
          ),
          next: const ChatSlotState(
            slotId: 'shell.scroll.router',
            isSending: false,
            contentChanged: true,
          ),
          isMounted: () => true,
        );
        expect(afterSend, isFalse);

        final backgroundPush = coordinator.syncSlot(
          hostContext,
          prev: const ChatSlotState(slotId: 'shell.scroll.router'),
          next: const ChatSlotState(
            slotId: 'shell.scroll.router',
            contentChanged: true,
            backgroundNonPersonAdded: 2,
          ),
          isMounted: () => true,
        );
        expect(backgroundPush, isFalse);

        await tester.pump();
      },
    );
  });
}
