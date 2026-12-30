import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/git_diff/ui/git_pr_action_bar.dart';
import 'package:superagent_gui/features/shell/ui/center/composer_mentions.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';
import 'package:superagent_gui/features/tickets/ui/detail/workspace_todo_checklist.dart';

Widget _wrap(Widget child) {
  final theme = buildSystemCjkTheme(dark: false);
  return MaterialApp(
    theme: theme.toApproximateMaterialTheme().copyWith(
      extensions: const [AppVisualTokens.light],
    ),
    home: FTheme(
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
      expect(injected, contains('[Workspace Open Todos]'));
      expect(injected, contains('- [ ] 补充 Flutter @todos 补全与芯片 (in_progress)'));
      expect(injected, contains('- [ ] 手动确认边界用例'));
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

      await tester.tap(find.byIcon(FLucideIcons.x));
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

        await tester.tap(find.byKey(const Key('shell.gitDiff.mergePrButton')));
        await tester.pump();
        expect(mergeTapped, isTrue);
      },
    );
  });
}
