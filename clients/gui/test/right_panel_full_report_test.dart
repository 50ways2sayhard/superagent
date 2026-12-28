import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/core/widgets/markdown_message_body.dart';
import 'package:superagent_gui/core/widgets/message_image_thumbnails.dart';

import 'support/fake_transport.dart';

void main() {
  testWidgets(
    'task detail shows the full ticket message instead of the truncated role note',
    (tester) async {
      const summaryNote =
          'MR !5155 评论拉全了：115 discussion / 126 note。\n'
          '**真问题 6 条（建议改）**\n'
          '| # | 严重度 | 问题 |';
      const fullReport =
          'MR !5155 评论拉全了：115 discussion / 126 note。\n\n'
          '**真问题 6 条（建议改）**\n'
          '| # | 严重度 | 问题 |\n'
          '|---|---|---|\n'
          '| 1 | 中危·生产 | ImageCache flush 竞态 |\n\n'
          '尾部只在完整报告里的细节。';

      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport(
        initialMessages: {
          'T-101': const [TicketMessage(id: 2, body: fullReport, at: 2000)],
        },
        initialConversation: [
          ConversationItemView(
            id: 1,
            speaker: 'role',
            author: 'coder',
            role: 'coder',
            ticketId: 'T-101',
            text: summaryNote,
            at: 2000,
            taskCard: const TaskCardMeta(
              ticketId: 'T-101',
              title: 'MR review',
              phase: TicketPhase.ended,
              event: 'ready',
              summary: summaryNote,
              hasFullReport: true,
            ),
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
      await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
      await tester.pumpAndSettle();

      final panel = find.byKey(const Key('shell.rightPanel.conclusiveChat'));
      expect(panel, findsOneWidget);
      expect(
        find.descendant(
          of: panel,
          matching: find.byWidgetPredicate(
            (w) => w is MarkdownMessageBody && w.data.contains('尾部只在完整报告里的细节'),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: panel,
          matching: find.byWidgetPredicate(
            (w) => w is MarkdownMessageBody && w.data == summaryNote,
          ),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'task detail renders multiple inputs and messages sharing identical timestamps without duplicate GlobalKey exceptions',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport(
        initialInputs: {
          'T-101': const [
            TicketInput(
              id: 'in-1',
              author: 'alice',
              source: 'gui',
              text: '同一毫秒输入一',
              at: 2000,
            ),
            TicketInput(
              id: 'in-2',
              author: 'alice',
              source: 'gui',
              text: '同一毫秒输入二',
              at: 2000,
            ),
          ],
        },
        initialMessages: {
          'T-101': const [
            TicketMessage(id: 10, body: '同一毫秒回复一', at: 3000),
            TicketMessage(id: 11, body: '同一毫秒回复二', at: 3000),
          ],
        },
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
      await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('同一毫秒输入一'), findsOneWidget);
      expect(find.text('同一毫秒输入二'), findsOneWidget);
      expect(find.text('同一毫秒回复一'), findsOneWidget);
      expect(find.text('同一毫秒回复二'), findsOneWidget);
    },
  );

  testWidgets(
    'task detail suppresses duplicate main-session InlineTaskCard even when summary is truncated with ellipsis or rewritten',
    (tester) async {
      const truncatedSummary =
          'commit 1ba9397 (worker 回显) 测试完成，未发现回归。\n'
          '实测（当前 HEAD 4fafc5a，...';
      const fullReport =
          '### commit 1ba9397 (worker 回显) 测试完成，未发现回归。\n\n'
          '**功能**：TicketView 增加 worker 字段。\n\n'
          '尾部只在完整报告里的细节。';

      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport(
        initialMessages: {
          'T-101': const [TicketMessage(id: 2, body: fullReport, at: 2000)],
        },
        initialConversation: [
          ConversationItemView(
            id: 1,
            speaker: 'role',
            author: 'Coder',
            role: 'Coder',
            ticketId: 'T-101',
            origin: ConversationOrigin.forwarded,
            originMeta: const ConversationOriginMeta(
              sourceKind: 'role',
              ticketId: 'T-101',
              role: 'Coder',
            ),
            text: truncatedSummary,
            at: 2000,
            taskCard: const TaskCardMeta(
              ticketId: 'T-101',
              title: '1ba9397 测试',
              role: 'Coder',
              phase: TicketPhase.ended,
              event: 'ready',
              summary: truncatedSummary,
              hasFullReport: true,
            ),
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
      await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
      await tester.pumpAndSettle();

      final panel = find.byKey(const Key('shell.rightPanel.conclusiveChat'));
      expect(panel, findsOneWidget);
      expect(
        find.descendant(
          of: panel,
          matching: find.byWidgetPredicate(
            (w) => w is MarkdownMessageBody && w.data.contains('尾部只在完整报告里的细节'),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: panel,
          matching: find.byKey(const Key('shell.conversation.taskCard.T-101')),
        ),
        findsNothing,
      );
      expect(
        find.descendant(of: panel, matching: find.text('查看完整结果')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: panel,
          matching: find.byKey(const Key('shell.conversation.provenance.1')),
        ),
        findsNothing,
      );
    },
  );

  testWidgets(
    'task detail shows pasted images attached to an ask, including image-only asks',
    (tester) async {
      // A 1x1 PNG: enough for the thumbnail widget, which never needs a real photo.
      const pixelPng =
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGO4Y2PzHwAFoAJUs8jFdAAAAABJRU5ErkJggg==';
      const image = ImageAttachmentView(
        data: pixelPng,
        mimeType: 'image/png',
        bytes: 70,
      );

      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = FakeTransport(
        initialInputs: {
          'T-101': const [
            TicketInput(
              id: 'in-1',
              author: 'alice',
              source: 'gui',
              text: '加上探针。',
              at: 2000,
              images: [image],
            ),
            TicketInput(
              id: 'in-2',
              author: 'alice',
              source: 'gui',
              text: '',
              at: 3000,
              images: [image],
            ),
          ],
        },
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
      await tester.tap(find.byKey(const Key('shell.board.card.T-101')));
      await tester.pumpAndSettle();

      final panel = find.byKey(const Key('shell.rightPanel.conclusiveChat'));
      expect(panel, findsOneWidget);
      // Both asks carry a pasted image: the text one and the image-only one.
      expect(
        find.descendant(
          of: panel,
          matching: find.byType(MessageImageThumbnails),
        ),
        findsNWidgets(2),
      );
    },
  );
}
