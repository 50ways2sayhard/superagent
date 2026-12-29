import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/features/conversation/state/conversation_timeline_projector.dart';
import 'package:superagent_gui/features/conversation/state/service_notice.dart';
import 'package:superagent_gui/features/conversation/ui/chat_scroll_coordinator.dart';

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
