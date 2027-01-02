import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/app_tooltip.dart';
import 'package:superagent_gui/core/widgets/chat_scroll_constants.dart';
import 'package:superagent_gui/core/widgets/conversation_scroll_to_bottom_button.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/ui/chat_scroll_coordinator.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_bubble.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_pane.dart';
import 'package:superagent_gui/features/conversation/ui/conversation_scroll_frame.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/main_session/ui/router_conversation_view.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_conversation_tab.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/right_panel_task_detail.dart';

import 'support/fake_transport.dart';

Widget _wrapTestApp(Widget child) {
  return MaterialApp(
    theme: ThemeData(
      brightness: Brightness.light,
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(body: child),
    ),
  );
}

Future<void> _flushPostFrameCallbacks(WidgetTester tester) async {
  WidgetsBinding.instance.scheduleFrame();
  await tester.pump();
  await tester.pump();
}

void main() {
  group('Scroll coordinator rebuild isolation', () {
    testWidgets(
      'ConversationScrollFrame and ConversationPane do not rebuild children on scroll threshold crossings or unread increments while updating the scroll pill',
      (tester) async {
        tester.view.physicalSize = const Size(900, 600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final frameCoordinator = ChatScrollCoordinator();
        addTearDown(frameCoordinator.dispose);
        const frameSlot = 'test.scroll.frame';
        final frameController = frameCoordinator.controllerFor(frameSlot);

        final paneCoordinator = ChatScrollCoordinator();
        addTearDown(paneCoordinator.dispose);
        const paneSlot = 'test.scroll.pane';

        var frameChildBuilds = 0;
        var paneItemBuilds = 0;
        late BuildContext hostContext;

        final paneItems = List<int>.generate(40, (i) => i + 1);

        await tester.pumpWidget(
          _wrapTestApp(
            Builder(
              builder: (ctx) {
                hostContext = ctx;
                return Row(
                  children: [
                    Expanded(
                      child: ConversationScrollFrame(
                        coordinator: frameCoordinator,
                        contentBuilder: (context, padding) {
                          frameChildBuilds++;
                          return ListView.builder(
                            key: const Key('test.frame.list'),
                            controller: frameController,
                            padding: padding,
                            reverse: true,
                            itemCount: 40,
                            itemBuilder: (_, index) => SizedBox(
                              height: 60,
                              child: Text('Frame item $index'),
                            ),
                          );
                        },
                      ),
                    ),
                    Expanded(
                      child: ConversationPane<int>(
                        coordinator: paneCoordinator,
                        slotId: paneSlot,
                        listKey: const Key('test.pane.list'),
                        items: paneItems,
                        sortKeyOf: (item) => item,
                        onQuote: (_, {target}) {},
                        emptyPlaceholder: const SizedBox.shrink(),
                        itemBuilder: (itemCtx, item, _) {
                          paneItemBuilds++;
                          return paneCoordinator.wrapTarget(
                            'pane:$item',
                            SizedBox(
                              height: 60,
                              child: Text('Pane item $item'),
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        frameCoordinator.bindStandaloneSlot(
          hostContext,
          slotId: frameSlot,
          isMounted: () => true,
        );
        paneCoordinator.bindStandaloneSlot(
          hostContext,
          slotId: paneSlot,
          isMounted: () => true,
        );

        expect(find.byType(ConversationScrollToBottomButton), findsNothing);

        // 1. Cross scroll threshold on ConversationScrollFrame.
        final frameBuildsBeforeScroll = frameChildBuilds;
        frameController.jumpTo(
          ChatScrollConstants.showScrollToBottomThreshold + 120,
        );
        await _flushPostFrameCallbacks(tester);

        expect(find.byType(ConversationScrollToBottomButton), findsOneWidget);
        expect(
          tester.widget<AppTooltip>(find.byType(AppTooltip)).message,
          '回到底部',
        );
        expect(
          frameChildBuilds - frameBuildsBeforeScroll,
          0,
          reason: 'Crossing scroll threshold must not rebuild ConversationScrollFrame child',
        );

        // 2. Trigger unread increment on ConversationScrollFrame.
        final frameBuildsBeforeUnread = frameChildBuilds;
        frameCoordinator.syncSlot(
          hostContext,
          prev: const ChatSlotState(slotId: frameSlot),
          next: const ChatSlotState(
            slotId: frameSlot,
            contentChanged: true,
            backgroundNonPersonAdded: 2,
          ),
          isMounted: () => true,
        );
        await _flushPostFrameCallbacks(tester);

        final pillAfterUnread = tester.widget<ConversationScrollToBottomButton>(
          find.byType(ConversationScrollToBottomButton),
        );
        expect(pillAfterUnread.unreadCount, 2);
        expect(pillAfterUnread.unread, isTrue);
        expect(
          tester.widget<AppTooltip>(find.byType(AppTooltip)).message,
          '查看 2 条新通知',
        );
        expect(
          frameChildBuilds - frameBuildsBeforeUnread,
          0,
          reason: 'Unread count increment must not rebuild ConversationScrollFrame child',
        );

        // 3. Return to bottom and confirm pill hides without rebuilding child.
        final frameBuildsBeforeReturn = frameChildBuilds;
        frameController.jumpTo(0);
        await _flushPostFrameCallbacks(tester);

        expect(find.byType(ConversationScrollToBottomButton), findsNothing);
        expect(
          frameChildBuilds - frameBuildsBeforeReturn,
          0,
          reason: 'Returning to bottom must not rebuild ConversationScrollFrame child',
        );

        // 4. Scroll ConversationPane away from bottom and verify unread increments
        // update the pill with zero itemBuilder rebuilds.
        final paneController = paneCoordinator.controllerFor(paneSlot);
        paneController.jumpTo(
          ChatScrollConstants.showScrollToBottomThreshold + 160,
        );
        await _flushPostFrameCallbacks(tester);

        expect(find.byType(ConversationScrollToBottomButton), findsOneWidget);

        final paneItemsBeforeUnread = paneItemBuilds;
        paneCoordinator.syncSlot(
          hostContext,
          prev: const ChatSlotState(slotId: paneSlot),
          next: const ChatSlotState(
            slotId: paneSlot,
            contentChanged: true,
            backgroundNonPersonAdded: 3,
          ),
          isMounted: () => true,
        );
        await _flushPostFrameCallbacks(tester);

        final panePill = tester.widget<ConversationScrollToBottomButton>(
          find.byType(ConversationScrollToBottomButton),
        );
        expect(panePill.unreadCount, 3);
        expect(panePill.unread, isTrue);
        expect(
          paneItemBuilds - paneItemsBeforeUnread,
          0,
          reason:
              'Unread count increment must not rebuild ConversationPane items',
        );

        // 5. Highlighting a message via highlightedMessageKeyListenable must
        // rebuild ConversationPane items without firing coordinator scroll-pill listeners.
        // Jump to an item near the current scrolled-up viewport so ensureVisible
        // does not scroll back across the bottom threshold.
        var coordinatorNotifications = 0;
        paneCoordinator.addListener(() => coordinatorNotifications++);

        final paneItemsBeforeHighlight = paneItemBuilds;
        paneCoordinator.jumpToMessage(hostContext, 'pane:28');
        await tester.pump();
        await tester.pump();

        expect(paneCoordinator.highlightedMessageKey, 'pane:28');
        expect(paneItemBuilds, greaterThan(paneItemsBeforeHighlight));
        expect(
          coordinatorNotifications,
          0,
          reason: 'Highlight activation must not notify scroll-pill ChangeNotifier listeners',
        );

        await tester.pump(ChatScrollConstants.highlightDuration);
        await tester.pump();
        expect(paneCoordinator.highlightedMessageKey, isNull);
        expect(
          coordinatorNotifications,
          0,
          reason: 'Highlight timer clear must not notify scroll-pill ChangeNotifier listeners',
        );
      },
    );

    testWidgets(
      'Main workbench harness keeps RouterConversationView idle on scroll/unread ticks and updates highlight on highlightedMessageKeyListenable changes',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final coordinator = ChatScrollCoordinator();
        addTearDown(coordinator.dispose);
        final layout = ShellLayoutCubit();
        addTearDown(layout.close);
        addTearDown(() => debugOnRebuildDirtyWidget = null);

        const slotId = 'shell.scroll.router';
        final items = List<ConversationItemView>.generate(
          30,
          (i) => ConversationItemView(
            id: i + 1,
            at: 1000 + i * 1000,
            speaker: i.isEven ? 'person' : 'role',
            role: i.isEven ? null : 'router',
            author: i.isEven ? 'Alice' : 'Router',
            text: 'Workbench message ${i + 1}\nLine 2 for height',
          ),
        );
        final session = MainSessionState(
          initialLoaded: true,
          conversationItems: items,
        );
        const conn = HubConnectionState(
          phase: HubConnectionPhase.connected,
          user: HubUser(login: 'admin', admin: true),
        );
        const gov = GovernanceState(hasLoaded: true);
        const board = TicketBoardState();

        late BuildContext hostContext;

        await tester.pumpWidget(
          BlocProvider<ShellLayoutCubit>.value(
            value: layout,
            child: _wrapTestApp(
              Builder(
                builder: (ctx) {
                  hostContext = ctx;
                  return ConversationScrollFrame(
                    coordinator: coordinator,
                    showScrollToBottom: true,
                    child: ValueListenableBuilder<String?>(
                      valueListenable:
                          coordinator.highlightedMessageKeyListenable,
                      builder: (context, highlightedMessageKey, _) =>
                          RouterConversationView(
                            conn: conn,
                            gov: gov,
                            board: board,
                            session: session,
                            scrollControllerFor: coordinator.controllerFor,
                            onUserScroll: (n) =>
                                coordinator.handleUserScroll(context, n),
                            highlightedMessageKey: highlightedMessageKey,
                            wrapTarget: coordinator.wrapTarget,
                            onJumpToMessage: (targetId) =>
                                coordinator.jumpToMessage(
                                  context,
                                  targetId,
                                  slotId: slotId,
                                  isMounted: () => true,
                                ),
                            onSelectReplyTarget: (_) {},
                            readPaginationAnchor: (s) =>
                                coordinator.paginationAnchorFor(context, s),
                            writePaginationAnchor: (s, a) =>
                                coordinator.setPaginationAnchor(context, s, a),
                            isSlotReadyForLoadMore: (s) =>
                                coordinator.isSlotReadyForLoadMore(context, s),
                            isSlotVisuallySettled: (s) =>
                                coordinator.isSlotVisuallySettled(context, s),
                            measuredExtentsFor: coordinator.measuredExtentsFor,
                            onLoadMoreOlder: () {},
                          ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        coordinator.bindStandaloneSlot(
          hostContext,
          slotId: slotId,
          isMounted: () => true,
        );

        var routerViewRebuilds = 0;
        var pillRebuilds = 0;
        debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
          if (e.widget is RouterConversationView) routerViewRebuilds++;
          if (e.widget is ConversationScrollToBottomButton) pillRebuilds++;
        };

        // 1. Scroll up past threshold: pill appears, RouterConversationView stays idle.
        final ctrl = coordinator.controllerFor(slotId);
        ctrl.jumpTo(ChatScrollConstants.showScrollToBottomThreshold + 160);
        await _flushPostFrameCallbacks(tester);

        expect(find.byType(ConversationScrollToBottomButton), findsOneWidget);
        expect(
          routerViewRebuilds,
          0,
          reason: 'RouterConversationView must not rebuild when crossing scroll threshold',
        );

        // 2. Increment unread count: pill updates, RouterConversationView stays idle.
        coordinator.syncSlot(
          hostContext,
          prev: const ChatSlotState(slotId: slotId),
          next: const ChatSlotState(
            slotId: slotId,
            contentChanged: true,
            backgroundNonPersonAdded: 4,
          ),
          isMounted: () => true,
        );
        await _flushPostFrameCallbacks(tester);

        final pill = tester.widget<ConversationScrollToBottomButton>(
          find.byType(ConversationScrollToBottomButton),
        );
        expect(pill.unreadCount, 4);
        expect(pill.unread, isTrue);
        expect(
          routerViewRebuilds,
          0,
          reason: 'RouterConversationView must not rebuild on unread count increments',
        );

        // 3. Jump-to-message highlight: RouterConversationView rebuilds and highlights
        // target bubble; scroll pill does not rebuild.
        final targetId = 'conv:${items.last.id}';
        // Scroll back to bottom so the newest bubble is mounted for ensureVisible.
        ctrl.jumpTo(0);
        await _flushPostFrameCallbacks(tester);
        expect(routerViewRebuilds, 0);

        final pillRebuildsBeforeHighlight = pillRebuilds;
        coordinator.jumpToMessage(
          hostContext,
          targetId,
          slotId: slotId,
          isMounted: () => true,
        );
        await tester.pump();
        await tester.pump();

        expect(routerViewRebuilds, 1);
        expect(pillRebuilds, pillRebuildsBeforeHighlight);
        final highlightedBubble = tester
            .widgetList<ConversationBubble>(find.byType(ConversationBubble))
            .where((b) => b.item.id == items.last.id)
            .single;
        expect(highlightedBubble.highlighted, isTrue);

        // 4. After highlightDuration expires, RouterConversationView rebuilds and clears.
        await tester.pump(ChatScrollConstants.highlightDuration);
        await tester.pump();

        expect(routerViewRebuilds, 2);
        expect(pillRebuilds, pillRebuildsBeforeHighlight);
        final clearedBubble = tester
            .widgetList<ConversationBubble>(find.byType(ConversationBubble))
            .where((b) => b.item.id == items.last.id)
            .single;
        expect(clearedBubble.highlighted, isFalse);
      },
    );

    testWidgets(
      'RightPanelTaskDetail activates and clears message highlight via highlightedMessageKeyListenable',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport();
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
        addTearDown(() {
          layoutCubit.close();
          mainSession.close();
          detailBloc.close();
          plansBloc.close();
          board.close();
          conn.close();
        });

        const ticket = TicketSummary(
          id: 'T-1',
          shortName: 't-1',
          title: 'Highlight verification ticket',
          phase: TicketPhase.working,
        );
        const detail = TicketDetailState(
          ticket: ticket,
          messages: [
            TicketMessage(
              id: 101,
              body: 'First task reply to highlight',
              at: 1100,
            ),
            TicketMessage(id: 102, body: 'Second task reply', at: 1200),
          ],
        );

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
            child: _wrapTestApp(
              RightPanelTaskDetail(
                ticket: ticket,
                detail: detail,
                session: const MainSessionState(),
                gov: const GovernanceState(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final paneFinder = find.byType(ConversationPane<ConversationItemView>);
        expect(paneFinder, findsOneWidget);
        final pane = tester.widget<ConversationPane<ConversationItemView>>(
          paneFinder,
        );
        final bubbles = tester
            .widgetList<ConversationBubble>(find.byType(ConversationBubble))
            .toList();
        expect(bubbles, isNotEmpty);
        final targetItemId = bubbles.first.item.id;
        ConversationBubble findTargetBubble() => tester
            .widgetList<ConversationBubble>(find.byType(ConversationBubble))
            .where((b) => b.item.id == targetItemId)
            .single;

        expect(findTargetBubble().highlighted, isFalse);

        pane.coordinator.jumpToMessage(
          tester.element(paneFinder),
          'panelConv:$targetItemId',
          isMounted: () => true,
        );
        await tester.pump();
        await tester.pump();

        expect(findTargetBubble().highlighted, isTrue);

        await tester.pump(ChatScrollConstants.highlightDuration);
        await tester.pump();

        expect(findTargetBubble().highlighted, isFalse);
      },
    );

    testWidgets(
      'PlanConversationTab activates and clears message highlight via highlightedMessageKeyListenable',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final fake = FakeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detailBloc = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detailBloc,
        );
        final plansBloc = PlansBloc(connection: conn);
        final layoutCubit = ShellLayoutCubit();
        addTearDown(() {
          layoutCubit.close();
          plansBloc.close();
          mainSession.close();
          detailBloc.close();
          board.close();
          conn.close();
        });

        const planDetail = PlanDetailView(
          id: 1,
          slug: 'highlight-plan',
          title: 'Highlight plan',
          status: PlanStatus.executing,
        );
        const items = <ConversationItemView>[
          ConversationItemView(
            id: 201,
            at: 1000,
            speaker: 'person',
            author: 'Alice',
            text: 'Original plan message',
          ),
          ConversationItemView(
            id: 202,
            at: 2000,
            speaker: 'role',
            role: 'router',
            author: 'Router',
            text: 'Reply referencing original message',
            replyTo: ConversationReplyRef(
              id: 201,
              author: 'Alice',
              preview: 'Original plan message',
            ),
          ),
        ];

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<TicketBoardCubit>.value(value: board),
              BlocProvider<TicketDetailBloc>.value(value: detailBloc),
              BlocProvider<MainSessionBloc>.value(value: mainSession),
              BlocProvider<PlansBloc>.value(value: plansBloc),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
            ],
            child: _wrapTestApp(
              PlanConversationTab(
                plan: planDetail,
                gov: const GovernanceState(),
                items: items,
                loading: false,
                sending: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final paneFinder = find.byType(ConversationPane<ConversationItemView>);
        expect(paneFinder, findsOneWidget);
        final pane = tester.widget<ConversationPane<ConversationItemView>>(
          paneFinder,
        );

        ConversationBubble findBubble201() => tester
            .widgetList<ConversationBubble>(find.byType(ConversationBubble))
            .where((b) => b.item.id == 201)
            .single;

        expect(findBubble201().highlighted, isFalse);

        pane.coordinator.jumpToMessage(
          tester.element(paneFinder),
          'planConv:201',
          isMounted: () => true,
        );
        await tester.pump();
        await tester.pump();

        expect(findBubble201().highlighted, isTrue);

        await tester.pump(ChatScrollConstants.highlightDuration);
        await tester.pump();

        expect(findBubble201().highlighted, isFalse);
      },
    );
  });
}
