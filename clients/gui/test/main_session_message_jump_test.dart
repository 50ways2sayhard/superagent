import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/widgets/chat_scroll_constants.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_bubble.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';

import 'support/fake_transport.dart';

class _DelayedConversationFakeTransport extends FakeTransport {
  _DelayedConversationFakeTransport({
    required this.initialLoadGate,
    super.initialConversation,
  });

  final Completer<void> initialLoadGate;

  @override
  Future<ConversationSnapshot> conversation({
    int after = 0,
    int? before,
    int? limit,
    String? to,
    int waitMs = 0,
  }) async {
    if (!initialLoadGate.isCompleted) {
      await initialLoadGate.future;
    }
    return super.conversation(
      after: after,
      before: before,
      limit: limit,
      to: to,
      waitMs: waitMs,
    );
  }
}

Future<
  ({ConnectionBloc bloc, ShellLayoutCubit layoutCubit, FakeTransport fake})
>
_pumpShell(
  WidgetTester tester, {
  required FakeTransport fake,
  Size size = const Size(1440, 900),
}) async {
  SharedPreferences.setMockInitialValues(const {});
  final prefs = await SharedPreferences.getInstance();
  final storage = ConnectionStorage(prefs);
  final bloc = ConnectionBloc(
    clientFactory: ({required baseUrl, required token}) => fake,
    storage: storage,
  );
  final layoutCubit = ShellLayoutCubit(storage: storage);

  tester.view.physicalSize = size;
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

  return (bloc: bloc, layoutCubit: layoutCubit, fake: fake);
}

Future<void> _pumpFrames(
  WidgetTester tester, {
  int count = 6,
  Duration step = const Duration(milliseconds: 50),
}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(step);
  }
}

ConversationBubble? _findBubbleById(WidgetTester tester, int id) {
  final bubbles = tester.widgetList<ConversationBubble>(
    find.byType(ConversationBubble),
  );
  for (final bubble in bubbles) {
    if (bubble.item.id == id) return bubble;
  }
  return null;
}

void main() {
  group('ShellLayoutCubit message jump intent lifecycle', () {
    test('openMainSessionMessage switches to workbench, assigns monotonic tokens, and is transient', () async {
      SharedPreferences.setMockInitialValues(const {});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      final cubit = ShellLayoutCubit(storage: storage);
      addTearDown(cubit.close);

      cubit.openWork(mode: 'kanban');
      expect(cubit.state.section, NavSection.work);
      expect(cubit.state.pendingMainSessionJump, isNull);

      // Blank targets are ignored.
      cubit.openMainSessionMessage('   ');
      expect(cubit.state.section, NavSection.work);
      expect(cubit.state.pendingMainSessionJump, isNull);

      // First jump sets workbench + token 1.
      cubit.openMainSessionMessage('conv:501');
      expect(cubit.state.section, NavSection.workbench);
      expect(cubit.state.pendingMainSessionJump?.targetId, 'conv:501');
      final firstToken = cubit.state.pendingMainSessionJump!.token;

      // Repeated jump to the same target increments the monotonic token.
      final emitted = <ShellLayoutState>[];
      final sub = cubit.stream.listen(emitted.add);
      addTearDown(sub.cancel);
      cubit.openMainSessionMessage('conv:501');
      await Future<void>.delayed(Duration.zero);
      expect(emitted, hasLength(1));
      expect(cubit.state.pendingMainSessionJump?.targetId, 'conv:501');
      expect(
        cubit.state.pendingMainSessionJump!.token,
        greaterThan(firstToken),
      );

      // Mismatched token does not clear the newer jump intent.
      cubit.clearPendingMainSessionJump(token: firstToken);
      expect(cubit.state.pendingMainSessionJump, isNotNull);

      // Matching token clears it.
      cubit.clearPendingMainSessionJump(
        token: cubit.state.pendingMainSessionJump!.token,
      );
      expect(cubit.state.pendingMainSessionJump, isNull);

      // Transient: a new cubit from the same storage starts with no pending jump.
      cubit.openMainSessionMessage('conv:999');
      final restored = ShellLayoutCubit(storage: storage);
      addTearDown(restored.close);
      expect(restored.state.pendingMainSessionJump, isNull);
    });

    test('selectSection away from workbench and openWork clear unconsumed jump intents', () {
      final cubit = ShellLayoutCubit();
      addTearDown(cubit.close);

      cubit.openMainSessionMessage('conv:42');
      expect(cubit.state.pendingMainSessionJump?.targetId, 'conv:42');

      // Re-selecting workbench preserves the pending jump.
      cubit.selectSection(NavSection.workbench);
      expect(cubit.state.pendingMainSessionJump?.targetId, 'conv:42');

      // Switching to another section clears it.
      cubit.selectSection(NavSection.cron);
      expect(cubit.state.section, NavSection.cron);
      expect(cubit.state.pendingMainSessionJump, isNull);

      // Switching to Work via openWork clears it.
      cubit.openMainSessionMessage('conv:43');
      expect(cubit.state.pendingMainSessionJump?.targetId, 'conv:43');
      cubit.openWork(mode: 'kanban');
      expect(cubit.state.section, NavSection.work);
      expect(cubit.state.pendingMainSessionJump, isNull);

      // Switching to Settings via openSettings clears it.
      cubit.openMainSessionMessage('conv:44');
      cubit.openSettings(NavSection.general);
      expect(cubit.state.section, NavSection.general);
      expect(cubit.state.pendingMainSessionJump, isNull);
    });
  });

  group('Work BoardStage -> Main Session message deep links', () {
    testWidgets(
      'tapping standalone question without planId and standalone proposal scrolls to and highlights conv:<id>, while question with planId opens plan detail',
      (tester) async {
        final fake = FakeTransport(
          initialConversation: [
            const ConversationItemView(
              id: 101,
              speaker: 'router',
              author: 'SuperAgent',
              text: 'Please answer this standalone question',
              at: 1700000001000,
              questionCard: QuestionCardMeta(
                questionId: 'q-standalone-101',
                callerKind: 'router',
                status: 'pending',
                title: 'Standalone deployment question',
                questions: [
                  QuestionItemMeta(id: 'q1', prompt: 'Deploy to staging?'),
                ],
              ),
            ),
            const ConversationItemView(
              id: 102,
              speaker: 'router',
              author: 'SuperAgent',
              text: 'Please review this control proposal',
              at: 1700000002000,
              proposalCard: ControlProposalCardMeta(
                proposalId: 'prop-standalone-102',
                domain: 'config',
                action: 'update',
                riskLevel: 'medium',
                summary: 'Update routing threshold',
                status: 'pending',
                expiresAt: 0,
              ),
            ),
            const ConversationItemView(
              id: 103,
              speaker: 'router',
              author: 'SuperAgent',
              text: 'Plan-linked question',
              at: 1700000003000,
              questionCard: QuestionCardMeta(
                questionId: 'q-plan-77',
                callerKind: 'plan',
                planId: 77,
                status: 'pending',
                title: 'Plan 77 clarification',
                questions: [
                  QuestionItemMeta(id: 'q1', prompt: 'Confirm rollout step?'),
                ],
              ),
            ),
            for (var i = 0; i < 16; i++)
              ConversationItemView(
                id: 200 + i,
                speaker: 'person',
                author: 'Alice',
                text: 'Follow-up message #$i to push older cards upward',
                at: 1700000010000 + i * 1000,
              ),
          ],
        );

        final env = await _pumpShell(tester, fake: fake);

        // 1. Open Work Kanban and tap the standalone question card (no planId).
        env.layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        final questionTile = find.byKey(
          const Key('shell.questionAttentionTile.q-standalone-101'),
        );
        expect(questionTile, findsOneWidget);
        await tester.tap(questionTile);
        await _pumpFrames(
          tester,
          count: 15,
          step: const Duration(milliseconds: 30),
        );

        expect(env.layoutCubit.state.section, NavSection.workbench);
        expect(env.layoutCubit.state.pendingMainSessionJump, isNull);
        final questionBubble = _findBubbleById(tester, 101);
        expect(questionBubble, isNotNull);
        expect(questionBubble!.highlighted, isTrue);

        // Let highlight timer finish cleanly.
        await tester.pump(ChatScrollConstants.highlightDuration);
        await tester.pumpAndSettle();

        // 2. Return to Work and tap the standalone control proposal card.
        env.layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        final proposalTile = find.byKey(
          const Key('shell.proposalAttentionTile.prop-standalone-102'),
        );
        expect(proposalTile, findsOneWidget);
        await tester.tap(proposalTile);
        await _pumpFrames(tester, count: 8);

        expect(env.layoutCubit.state.section, NavSection.workbench);
        expect(env.layoutCubit.state.pendingMainSessionJump, isNull);
        final proposalBubble = _findBubbleById(tester, 102);
        expect(proposalBubble, isNotNull);
        expect(proposalBubble!.highlighted, isTrue);

        await tester.pump(ChatScrollConstants.highlightDuration);
        await tester.pumpAndSettle();

        // 3. Return to Work and tap the question card carrying a positive planId.
        env.layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        final planQuestionTile = find.byKey(
          const Key('shell.questionAttentionTile.q-plan-77'),
        );
        expect(planQuestionTile, findsOneWidget);
        await tester.tap(planQuestionTile);
        await tester.pumpAndSettle();

        expect(env.layoutCubit.state.section, NavSection.work);
        expect(env.layoutCubit.state.boardViewMode, 'plans');
        expect(env.layoutCubit.state.pendingMainSessionJump, isNull);
      },
    );

    testWidgets(
      'jumping to a message inside a collapsed quiet-mode fold expands the fold and highlights the bubble',
      (tester) async {
        final fake = FakeTransport(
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
              text: 'Summary reply',
              at: 1700000004000,
            ),
          ],
        );

        final env = await _pumpShell(tester, fake: fake);

        // Verify items 2 & 3 are folded by default in quiet mode.
        expect(
          find.byKey(const Key('shell.quietFold.fold:2:3')),
          findsOneWidget,
        );
        expect(find.textContaining('Quiet worker sub-step #2'), findsNothing);

        // Navigate to Work (unmounting RouterConversationView), then jump to conv:2.
        env.layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        env.layoutCubit.openMainSessionMessage('conv:2');
        await _pumpFrames(tester, count: 8);

        expect(env.layoutCubit.state.section, NavSection.workbench);
        expect(env.layoutCubit.state.pendingMainSessionJump, isNull);
        expect(find.textContaining('Quiet worker sub-step #2'), findsOneWidget);
        final foldedBubble = _findBubbleById(tester, 2);
        expect(foldedBubble, isNotNull);
        expect(foldedBubble!.highlighted, isTrue);

        await tester.pump(ChatScrollConstants.highlightDuration);
        await tester.pumpAndSettle();

        // Repeated jump to the same target while already on workbench still triggers.
        expect(_findBubbleById(tester, 2)!.highlighted, isFalse);
        env.layoutCubit.openMainSessionMessage('conv:2');
        await _pumpFrames(tester, count: 4);
        expect(env.layoutCubit.state.pendingMainSessionJump, isNull);
        expect(_findBubbleById(tester, 2)!.highlighted, isTrue);

        await tester.pump(ChatScrollConstants.highlightDuration);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'switching sections before a pending jump runs clears the intent so returning later does not fire a stale jump',
      (tester) async {
        final fake = FakeTransport(
          initialConversation: const [
            ConversationItemView(
              id: 301,
              speaker: 'router',
              author: 'SuperAgent',
              text: 'Target message 301',
              at: 1700000001000,
            ),
          ],
        );

        final env = await _pumpShell(tester, fake: fake);

        // Start in Work, trigger a jump, then immediately navigate to Cron
        // before the next frame renders RouterConversationView.
        env.layoutCubit.openWork(mode: 'kanban');
        await tester.pumpAndSettle();

        env.layoutCubit.openMainSessionMessage('conv:301');
        expect(
          env.layoutCubit.state.pendingMainSessionJump?.targetId,
          'conv:301',
        );
        env.layoutCubit.selectSection(NavSection.cron);
        await tester.pumpAndSettle();

        expect(env.layoutCubit.state.section, NavSection.cron);
        expect(env.layoutCubit.state.pendingMainSessionJump, isNull);

        // Returning to Main Session later must not highlight conv:301.
        env.layoutCubit.selectSection(NavSection.workbench);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        final bubble = _findBubbleById(tester, 301);
        expect(bubble, isNotNull);
        expect(bubble!.highlighted, isFalse);
      },
    );

    testWidgets(
      'jumping to a missing message shows the standard info toast fallback',
      (tester) async {
        final fake = FakeTransport(
          initialConversation: const [
            ConversationItemView(
              id: 401,
              speaker: 'router',
              author: 'SuperAgent',
              text: 'Only loaded message',
              at: 1700000001000,
            ),
          ],
        );

        final env = await _pumpShell(tester, fake: fake);

        env.layoutCubit.openMainSessionMessage('conv:99999');
        await _pumpFrames(tester, count: 6);

        expect(env.layoutCubit.state.pendingMainSessionJump, isNull);
        expect(find.text('未在当前记录中找到被引用的消息'), findsOneWidget);

        await tester.pumpAndSettle(const Duration(seconds: 5));
      },
    );

    testWidgets(
      'waits for initialLoaded before consuming a pending jump instead of emitting a false-negative missing-message toast',
      (tester) async {
        final loadGate = Completer<void>();
        final fake = _DelayedConversationFakeTransport(
          initialLoadGate: loadGate,
          initialConversation: const [
            ConversationItemView(
              id: 501,
              speaker: 'router',
              author: 'SuperAgent',
              text: 'Cold-loaded target message 501',
              at: 1700000001000,
            ),
          ],
        );

        SharedPreferences.setMockInitialValues(const {});
        final prefs = await SharedPreferences.getInstance();
        final storage = ConnectionStorage(prefs);
        final bloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final layoutCubit = ShellLayoutCubit(storage: storage);

        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          if (!loadGate.isCompleted) loadGate.complete();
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
        await _pumpFrames(tester, count: 4);

        // Trigger a deep-link jump while MainSessionState.initialLoaded is still false.
        layoutCubit.openMainSessionMessage('conv:501');
        await _pumpFrames(tester, count: 8);

        // Intent must remain pending and no false-negative toast may be shown.
        expect(layoutCubit.state.pendingMainSessionJump?.targetId, 'conv:501');
        expect(find.text('未在当前记录中找到被引用的消息'), findsNothing);

        // Now complete initial conversation load.
        loadGate.complete();
        await _pumpFrames(tester, count: 10);

        expect(layoutCubit.state.pendingMainSessionJump, isNull);
        expect(find.text('未在当前记录中找到被引用的消息'), findsNothing);
        final bubble = _findBubbleById(tester, 501);
        expect(bubble, isNotNull);
        expect(bubble!.highlighted, isTrue);

        await tester.pump(ChatScrollConstants.highlightDuration);
        await tester.pumpAndSettle();
      },
    );
  });
}
