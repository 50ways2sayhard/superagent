import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_material_theme.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/protocol/superagent_client.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/git_diff/ui/git_pr_action_bar.dart';
import 'package:superagent_gui/features/shell/ui/center/composer_mentions.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/detail/workspace_todo_checklist.dart';

import 'support/fake_transport.dart';

class _ControlledTodoTransport extends FakeTransport {
  Future<TicketTodosSnapshot> Function(String ticketId)? onTicketTodos;
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> Function({
    required String ticketId,
    required String content,
    String? status,
  })?
  onCreateTicketTodo;

  @override
  Future<TicketTodosSnapshot> ticketTodos(String ticketId) {
    final handler = onTicketTodos;
    if (handler != null) return handler(ticketId);
    return super.ticketTodos(ticketId);
  }

  @override
  Future<({TicketTodoItem item, List<TicketTodoItem> todos})> createTicketTodo({
    required String ticketId,
    required String content,
    String? status,
  }) {
    final handler = onCreateTicketTodo;
    if (handler != null) {
      return handler(ticketId: ticketId, content: content, status: status);
    }
    return super.createTicketTodo(
      ticketId: ticketId,
      content: content,
      status: status,
    );
  }
}

Widget _wrap(Widget child) {
  final theme = buildSystemCjkTheme(dark: false);
  return MaterialApp(
    theme: buildAppMaterialTheme(theme)
        .copyWith(extensions: const [AppVisualTokens.light]),
    home: AppTheme(
      data: theme,
      child: Scaffold(body: Center(child: child)),
    ),
  );
}

List<TicketTodoItem> _sampleTodos() => const [
  TicketTodoItem(
    id: 'todo-1',
    ticketId: 'T-101',
    content: '实现 Hub SQLite 表与接口',
    status: 'completed',
    source: 'agent',
    sortOrder: 0,
    createdAt: 1000,
    updatedAt: 1000,
  ),
  TicketTodoItem(
    id: 'todo-2',
    ticketId: 'T-101',
    content: '补充 Flutter @todos 补全与芯片',
    status: 'in_progress',
    source: 'agent',
    sortOrder: 1,
    createdAt: 1001,
    updatedAt: 1001,
  ),
  TicketTodoItem(
    id: 'todo-3',
    ticketId: 'T-101',
    content: '手动确认边界用例',
    status: 'pending',
    source: 'user',
    sortOrder: 2,
    createdAt: 1002,
    updatedAt: 1002,
  ),
];

void main() {
  group('WorkspaceTodoChecklist widget', () {
    testWidgets(
      'renders items, enforces >=24x24 touch targets, and supports add/edit/toggle/delete',
      (tester) async {
        final created = <String>[];
        final updated = <(String, String)>[];
        final toggled = <String>[];
        final deleted = <String>[];

        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 360,
              child: WorkspaceTodoChecklist(
                ticketId: 'T-101',
                todos: _sampleTodos(),
                onCreate: created.add,
                onUpdateContent: (id, content) => updated.add((id, content)),
                onToggle: toggled.add,
                onDelete: deleted.add,
              ),
            ),
          ),
        );

        expect(find.text('工作区待办'), findsOneWidget);
        expect(find.text('1/3'), findsOneWidget);
        expect(find.text('Agent'), findsNWidgets(2));
        expect(find.text('我'), findsOneWidget);

        // Verify minimum >=24x24 logical px touch targets on toggle & delete controls.
        final toggleFinder = find.byKey(
          const Key('workspace.todo.toggle.todo-2'),
        );
        final deleteFinder = find.byKey(
          const Key('workspace.todo.delete.todo-3'),
        );
        final toggleSize = tester.getSize(toggleFinder);
        final deleteSize = tester.getSize(deleteFinder);
        expect(toggleSize.width, greaterThanOrEqualTo(24));
        expect(toggleSize.height, greaterThanOrEqualTo(24));
        expect(deleteSize.width, greaterThanOrEqualTo(24));
        expect(deleteSize.height, greaterThanOrEqualTo(24));

        // Toggle
        await tester.tap(toggleFinder);
        await tester.pump();
        expect(toggled, ['todo-2']);

        // Delete
        await tester.tap(deleteFinder);
        await tester.pump();
        expect(deleted, ['todo-3']);

        // Inline edit
        await tester.tap(find.byKey(const Key('workspace.todo.label.todo-3')));
        await tester.pump();
        final editField = find.byKey(
          const Key('workspace.todo.editInput.todo-3'),
        );
        expect(editField, findsOneWidget);
        await tester.enterText(editField, '更新后的边界用例');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(updated, [('todo-3', '更新后的边界用例')]);

        // Inline add
        final addField = find.byKey(const Key('workspace.todo.addInput'));
        await tester.enterText(addField, '新增人工验收项');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        await tester.pump();
        expect(created, ['新增人工验收项']);
      },
    );

    testWidgets('shows 50-item limit notice and hides add input at cap', (
      tester,
    ) async {
      final fullList = List.generate(
        TicketTodoItem.maxItems,
        (i) => TicketTodoItem(
          id: 'todo-$i',
          ticketId: 'T-101',
          content: 'Item $i',
          status: 'pending',
          source: 'user',
          sortOrder: i,
          createdAt: 1000 + i,
          updatedAt: 1000 + i,
        ),
      );

      await tester.pumpWidget(
        _wrap(
          SizedBox(
            width: 360,
            child: WorkspaceTodoChecklist(ticketId: 'T-101', todos: fullList),
          ),
        ),
      );

      expect(
        find.byKey(const Key('workspace.todo.limitNotice')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('workspace.todo.addInput')), findsNothing);
    });

    testWidgets(
      'preserves add input on failed mutation, clears on success, and cancels inline edit on Escape',
      (tester) async {
        var mutating = false;
        String? error;
        late StateSetter setHostState;

        await tester.pumpWidget(
          _wrap(
            StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return SizedBox(
                  width: 360,
                  child: WorkspaceTodoChecklist(
                    ticketId: 'T-101',
                    todos: _sampleTodos(),
                    mutating: mutating,
                    error: error,
                    onCreate: (_) {},
                  ),
                );
              },
            ),
          ),
        );

        // Escape cancels inline edit cleanly.
        await tester.tap(find.byKey(const Key('workspace.todo.label.todo-3')));
        await tester.pump();
        expect(
          find.byKey(const Key('workspace.todo.editInput.todo-3')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(
          find.byKey(const Key('workspace.todo.editInput.todo-3')),
          findsNothing,
        );

        // Failed create preserves typed input text.
        final addField = find.byKey(const Key('workspace.todo.addInput'));
        await tester.enterText(addField, '保留失败输入');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        setHostState(() => mutating = true);
        await tester.pump();
        setHostState(() {
          mutating = false;
          error = '添加待办失败';
        });
        await tester.pump();
        expect(find.text('保留失败输入'), findsOneWidget);

        // Successful create clears typed input text.
        setHostState(() => error = null);
        await tester.pump();
        await tester.enterText(addField, '成功后清空');
        await tester.testTextInput.receiveAction(TextInputAction.done);
        setHostState(() => mutating = true);
        await tester.pump();
        setHostState(() => mutating = false);
        await tester.pump();
        expect(find.text('成功后清空'), findsNothing);
      },
    );
  });

  group('SuperAgentClient ticket todo wire-format parsing', () {
    test('parses backend { todo, todos, openCount, totalCount } shapes across CRUD calls', () async {
      final requests = <Map<String, dynamic>>[];
      final wireTodo1 = {
        'id': 'todo_aaa111',
        'ticketId': 'T-101',
        'content': 'Verify mobile layout',
        'status': 'pending',
        'source': 'user',
        'sortOrder': 0,
        'createdAt': 1000,
        'updatedAt': 1000,
      };
      final wireTodo1Updated = {
        ...wireTodo1,
        'content': 'Verify mobile layout v2',
        'updatedAt': 2000,
      };
      final wireTodo1Toggled = {
        ...wireTodo1Updated,
        'status': 'completed',
        'updatedAt': 3000,
      };

      final mockHttp = MockClient((req) async {
        final body = jsonDecode(req.body) as Map<String, dynamic>;
        requests.add({'path': req.url.path, 'body': body});
        switch (req.url.path) {
          case '/api/v1/tickets/todos':
            return http.Response(
              jsonEncode({
                'ticketId': 'T-101',
                'todos': [wireTodo1],
                'openCount': 1,
                'totalCount': 1,
              }),
              200,
            );
          case '/api/v1/tickets/todos/create':
            return http.Response(
              jsonEncode({
                'ticketId': 'T-101',
                'todo': wireTodo1,
                'todos': [wireTodo1],
                'openCount': 1,
                'totalCount': 1,
              }),
              200,
            );
          case '/api/v1/tickets/todos/update':
            return http.Response(
              jsonEncode({
                'ticketId': 'T-101',
                'todo': wireTodo1Updated,
                'todos': [wireTodo1Updated],
                'openCount': 1,
                'totalCount': 1,
              }),
              200,
            );
          case '/api/v1/tickets/todos/toggle':
            return http.Response(
              jsonEncode({
                'ticketId': 'T-101',
                'todo': wireTodo1Toggled,
                'todos': [wireTodo1Toggled],
                'openCount': 0,
                'totalCount': 1,
              }),
              200,
            );
          case '/api/v1/tickets/todos/delete':
            return http.Response(
              jsonEncode({
                'ticketId': 'T-101',
                'deleted': true,
                'todos': <dynamic>[],
                'openCount': 0,
                'totalCount': 0,
              }),
              200,
            );
          default:
            return http.Response(jsonEncode({'error': 'not found'}), 404);
        }
      });

      final client = SuperAgentClient(
        baseUrl: 'http://127.0.0.1:7788',
        token: 'tok',
        httpClient: mockHttp,
      );

      final snap = await client.ticketTodos('T-101');
      expect(snap.ticketId, 'T-101');
      expect(snap.todos, hasLength(1));
      expect(snap.todos.first.id, 'todo_aaa111');

      final created = await client.createTicketTodo(
        ticketId: 'T-101',
        content: 'Verify mobile layout',
      );
      expect(created.item.id, 'todo_aaa111');
      expect(created.item.content, 'Verify mobile layout');
      expect(created.todos, hasLength(1));

      final updated = await client.updateTicketTodo(
        ticketId: 'T-101',
        id: 'todo_aaa111',
        content: 'Verify mobile layout v2',
      );
      expect(updated.item.id, 'todo_aaa111');
      expect(updated.item.content, 'Verify mobile layout v2');

      final toggled = await client.toggleTicketTodo(
        ticketId: 'T-101',
        id: 'todo_aaa111',
      );
      expect(toggled.item.id, 'todo_aaa111');
      expect(toggled.item.isCompleted, isTrue);

      final afterDelete = await client.deleteTicketTodo(
        ticketId: 'T-101',
        id: 'todo_aaa111',
      );
      expect(afterDelete, isEmpty);

      // Verify unsupported fields are never sent over the wire.
      for (final r in requests) {
        final b = r['body'] as Map<String, dynamic>;
        expect(b.containsKey('activeForm'), isFalse);
        expect(b.containsKey('sortOrder'), isFalse);
      }

      await client.close();
    });
  });

  group('@todos composer mention, chip, and prompt injection', () {
    test('builds @todos candidate and extracts/removes @todos token', () {
      final candidates = buildComposerMentionCandidates(
        query: 'tod',
        projects: const [],
        roles: const [],
        files: const [],
        includeTodosCandidate: true,
        openTodoCount: 2,
      );
      expect(
        candidates.any((c) => c.kind == ComposerMentionKind.todos),
        isTrue,
      );
      final todoItem = candidates.firstWhere(
        (c) => c.kind == ComposerMentionKind.todos,
      );
      expect(todoItem.tokenToInsert(allProjects: const []), '@todos');

      final extracted = extractComposerContextMentions(
        text: '请按 @todos 逐项完成',
        projects: const [],
        roles: const [],
      );
      expect(extracted.includeTodos, isTrue);
      expect(extracted.isEmpty, isFalse);

      final removed = removeMentionTokenFromText(
        '请按 @todos 逐项完成',
        kind: ComposerMentionKind.todos,
        target: 'todos',
      );
      expect(removed, '请按 逐项完成');
    });

    test('injects only unchecked todos when @todos mention is present', () {
      final todos = _sampleTodos();
      final injected = injectOpenTodosIntoMessage('请继续处理 @todos 中的剩余项', todos);
      expect(injected, contains('[Workspace Open Todos'));
      expect(
        injected,
        contains('- [ ] [agent] 补充 Flutter @todos 补全与芯片 (in_progress)'),
      );
      expect(injected, contains('- [ ] [user] 手动确认边界用例'));
      expect(injected, isNot(contains('实现 Hub SQLite 表与接口')));

      // Without @todos, message is untouched.
      const plain = '普通消息不注入待办';
      expect(injectOpenTodosIntoMessage(plain, todos), plain);
    });

    testWidgets('ComposerContextChips renders removable @todos chip', (
      tester,
    ) async {
      (ComposerMentionKind, String)? removed;
      await tester.pumpWidget(
        _wrap(
          ComposerContextChips(
            mentions: const ComposerContextMentions(includeTodos: true),
            openTodoCount: 2,
            onRemove: (kind, target) => removed = (kind, target),
          ),
        ),
      );

      expect(
        find.byKey(const Key('shell.composer.chip.todos')),
        findsOneWidget,
      );
      expect(find.text('@todos · 2 项未完成'), findsOneWidget);

      await tester.tap(find.byIcon(LucideIcons.x));
      await tester.pumpAndSettle();
      expect(removed, (ComposerMentionKind.todos, 'todos'));
    });
  });

  group('GitPrActionBar PR merge gate', () {
    GitStatusView makeStatus() => const GitStatusView(
      isGitRepo: true,
      repoRoot: '/tmp/repo',
      branch: 'feat/todos',
      checkedOutBranch: 'feat/todos',
      scope: 'working',
    );

    PrStatusView makePrStatus() => const PrStatusView(
      isGitRepo: true,
      repoRoot: '/tmp/repo',
      branch: 'feat/todos',
      ghAvailable: true,
      ghAuthenticated: true,
      pr: PullRequestInfoView(
        number: 42,
        title: 'Shared ticket todos',
        url: 'https://github.com/acme/app/pull/42',
        state: 'OPEN',
      ),
    );

    testWidgets(
      'disables mergePrButton and renders clickable unfinishedTodosBadge when openTodoCount > 0',
      (tester) async {
        var openTodosTapped = false;
        var mergeTapped = false;

        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 900,
              child: GitPrActionBar(
                status: makeStatus(),
                prStatus: makePrStatus(),
                prLoading: false,
                openTodoCount: 2,
                mutationBusy: false,
                mutationError: null,
                mutationNotice: null,
                onCommitOrPush: () {},
                onCreatePr: () {},
                onOpenPr: () {},
                onOpenTodos: () => openTodosTapped = true,
                onFixChecks: () {},
                onMergePr: () => mergeTapped = true,
                onDismissFeedback: () {},
              ),
            ),
          ),
        );

        final badge = find.byKey(
          const Key('shell.gitDiff.unfinishedTodosBadge'),
        );
        expect(badge, findsOneWidget);
        expect(find.text('2 项待办未完成'), findsOneWidget);

        await tester.tap(badge);
        await tester.pump();
        expect(openTodosTapped, isTrue);

        // Merge button must be disabled while openTodoCount > 0.
        await tester.tap(find.byKey(const Key('shell.gitDiff.prActionsMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.gitDiff.mergePrButton')));
        await tester.pumpAndSettle();
        expect(mergeTapped, isFalse);
      },
    );

    testWidgets(
      'enables mergePrButton and hides unfinishedTodosBadge when openTodoCount == 0',
      (tester) async {
        var mergeTapped = false;

        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 900,
              child: GitPrActionBar(
                status: makeStatus(),
                prStatus: makePrStatus(),
                prLoading: false,
                openTodoCount: 0,
                mutationBusy: false,
                mutationError: null,
                mutationNotice: null,
                onCommitOrPush: () {},
                onCreatePr: () {},
                onOpenPr: () {},
                onFixChecks: () {},
                onMergePr: () => mergeTapped = true,
                onDismissFeedback: () {},
              ),
            ),
          ),
        );

        expect(
          find.byKey(const Key('shell.gitDiff.unfinishedTodosBadge')),
          findsNothing,
        );

        await tester.tap(find.byKey(const Key('shell.gitDiff.prActionsMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.gitDiff.mergePrButton')));
        await tester.pump();
        expect(mergeTapped, isTrue);
      },
    );
  });

  group('TicketDetailBloc todo refresh vs mutation sequencing', () {
    test('failed refresh while a mutation is in flight does not leave todosMutating stuck true', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = _ControlledTodoTransport();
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
      await Future<void>.delayed(const Duration(milliseconds: 25));

      detail.add(const TicketPanelOpened('T-101'));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(detail.state.openTicketId, 'T-101');
      expect(detail.state.todosMutating, isFalse);

      // 1) Start a mutation that stays in flight, then trigger a refresh that fails.
      final createCompleter =
          Completer<({TicketTodoItem item, List<TicketTodoItem> todos})>();
      fake.onCreateTicketTodo = ({
        required ticketId,
        required content,
        status,
      }) => createCompleter.future;

      detail.add(
        const TicketTodoCreateRequested(
          ticketId: 'T-101',
          content: 'Survive failed refresh',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(detail.state.todosMutating, isTrue);

      // Concurrent refresh fails.
      fake.onTicketTodos = (_) async {
        throw const SuperAgentApiException(503, 'transient refresh error');
      };
      detail.add(const TicketTodosRefreshRequested('T-101'));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(detail.state.todosMutating, isTrue);

      // Mutation succeeds -> updates todos and clears todosMutating.
      const created = TicketTodoItem(
        id: 'todo-new-1',
        ticketId: 'T-101',
        content: 'Survive failed refresh',
        status: 'pending',
        source: 'user',
        sortOrder: 0,
        createdAt: 1000,
        updatedAt: 1000,
      );
      createCompleter.complete((item: created, todos: const [created]));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(detail.state.todosMutating, isFalse);
      expect(detail.state.todos, hasLength(1));
      expect(detail.state.todos.first.id, 'todo-new-1');
      expect(detail.state.todosError, isNull);

      // 2) Same race when the mutation itself fails -> still clears todosMutating and reports error.
      final failingCompleter =
          Completer<({TicketTodoItem item, List<TicketTodoItem> todos})>();
      fake.onCreateTicketTodo = ({
        required ticketId,
        required content,
        status,
      }) => failingCompleter.future;

      detail.add(
        const TicketTodoCreateRequested(
          ticketId: 'T-101',
          content: 'Fail after failed refresh',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(detail.state.todosMutating, isTrue);

      detail.add(const TicketTodosRefreshRequested('T-101'));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      failingCompleter.completeError(
        const SuperAgentApiException(500, 'write failed'),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(detail.state.todosMutating, isFalse);
      expect(detail.state.todosError, contains('write failed'));
    });

    test('stale refresh started before a mutation does not overwrite or clear todosMutating', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = _ControlledTodoTransport();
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
      await Future<void>.delayed(const Duration(milliseconds: 25));

      detail.add(const TicketPanelOpened('T-101'));
      await Future<void>.delayed(const Duration(milliseconds: 25));

      // Start a slow refresh first.
      final refreshCompleter = Completer<TicketTodosSnapshot>();
      fake.onTicketTodos = (_) => refreshCompleter.future;
      detail.add(const TicketTodosRefreshRequested('T-101'));
      await Future<void>.delayed(const Duration(milliseconds: 10));

      // Start a mutation while the refresh is still in flight.
      final createCompleter =
          Completer<({TicketTodoItem item, List<TicketTodoItem> todos})>();
      fake.onCreateTicketTodo = ({
        required ticketId,
        required content,
        status,
      }) => createCompleter.future;
      detail.add(
        const TicketTodoCreateRequested(
          ticketId: 'T-101',
          content: 'Fresh mutation item',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(detail.state.todosMutating, isTrue);

      // Stale refresh resolves with empty list -> must be dropped and keep todosMutating true.
      refreshCompleter.complete(
        const TicketTodosSnapshot(ticketId: 'T-101', todos: []),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(detail.state.todosMutating, isTrue);

      // Mutation resolves -> applies fresh list and clears todosMutating.
      const created = TicketTodoItem(
        id: 'todo-fresh',
        ticketId: 'T-101',
        content: 'Fresh mutation item',
        status: 'pending',
        source: 'user',
        sortOrder: 0,
        createdAt: 2000,
        updatedAt: 2000,
      );
      createCompleter.complete((item: created, todos: const [created]));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(detail.state.todosMutating, isFalse);
      expect(detail.state.todos.map((t) => t.id), ['todo-fresh']);
    });
  });
}
