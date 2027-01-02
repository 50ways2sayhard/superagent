import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/state/code_review_card_parser.dart';
import 'package:superagent_gui/features/conversation/ui/cards/card_renderer_registry.dart';
import 'package:superagent_gui/features/conversation/ui/cards/inline_code_review_card.dart';
import 'package:superagent_gui/features/git_diff/state/diff_parser.dart';
import 'package:superagent_gui/features/git_diff/state/git_diff_cubit.dart';
import 'package:superagent_gui/features/git_diff/state/review_comment.dart';
import 'package:superagent_gui/features/git_diff/ui/git_diff_tab.dart';
import 'package:superagent_gui/features/git_diff/ui/git_pr_action_bar.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/features/shell/ui/lobe_shell_view.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

Widget _wrapThemed(Widget child, {bool dark = false}) {
  final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
  return MaterialApp(
    theme: ThemeData(
      brightness: dark ? Brightness.dark : Brightness.light,
      extensions: [tokens],
    ),
    home: AppTheme(
      data: dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme,
      child: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: child,
        ),
      ),
    ),
  );
}

const _sampleReviewResponse = '''
已完成当前变更的只读代码评审。

```superagent-code-review
{
  "summary": "发现 3 个需要关注的问题。",
  "repoPath": "/workspace/superagent",
  "scope": "working",
  "baseRef": "main",
  "findings": [
    {
      "id": "f1",
      "file": "lib/auth/session.dart",
      "line": 42,
      "endLine": 45,
      "severity": "important",
      "title": "未校验过期令牌导致越权访问",
      "description": "当 token 过期时缺少提前返回，后续中间件仍会继续执行。",
      "suggestion": "在 validateToken 中先校验 expiresAt 并在过期时立即抛出未授权错误。"
    },
    {
      "id": "f2",
      "file": "lib/auth/session.dart",
      "line": 88,
      "severity": "nit",
      "title": "日志字段命名不统一",
      "description": "此处使用了 user_id，其余日志均使用 userId。",
      "suggestion": "统一改为 userId。"
    },
    {
      "id": "f3",
      "file": "lib/ui/login_page.dart",
      "line": 12,
      "severity": "pre_existing",
      "title": "控制器未在 dispose 中释放",
      "description": "原有代码遗漏了 TextEditingController.dispose()。",
      "suggestion": "在 dispose 中调用 _controller.dispose()。"
    }
  ]
}
```
''';

void main() {
  group('/code-review slash command & prompt helpers', () {
    test('resolves /code-review and /review alias to BuiltinSlashCommandId.codeReview', () {
      expect(
        builtinSlashCommandByName('code-review')?.id,
        BuiltinSlashCommandId.codeReview,
      );
      expect(
        builtinSlashCommandByName('review')?.id,
        BuiltinSlashCommandId.codeReview,
      );

      final parsedPrimary = parseLeadingSlashInvocation(
        '/code-review --fix check auth',
      );
      expect(parsedPrimary, isNotNull);
      expect(parsedPrimary!.builtinCommand, BuiltinSlashCommandId.codeReview);
      expect(parsedPrimary.body, '--fix check auth');

      final parsedAlias = parseLeadingSlashInvocation(
        '/review focus error handling',
      );
      expect(parsedAlias, isNotNull);
      expect(parsedAlias!.builtinCommand, BuiltinSlashCommandId.codeReview);
      expect(parsedAlias.body, 'focus error handling');

      expect(
        removeMentionTokenFromText(
          '/review --fix focus auth',
          kind: ComposerMentionKind.slashCommand,
          target: 'code-review',
        ),
        '--fix focus auth',
      );
    });

    test('buildSlashMentionCandidates matches /code-review by name and /review alias', () {
      final byAlias = buildSlashMentionCandidates('/rev', const []);
      expect(
        byAlias.map((c) => c.slashCommand?.id).toList(),
        contains(BuiltinSlashCommandId.codeReview),
      );
      final byName = buildSlashMentionCandidates('/code', const []);
      expect(byName.map((c) => c.slashCommand?.id).toList(), [
        BuiltinSlashCommandId.codeReview,
      ]);
    });

    test('parseCodeReviewArguments parses --fix flag and focus notes', () {
      final empty = parseCodeReviewArguments('');
      expect(empty.autoFix, isFalse);
      expect(empty.focusNotes, isEmpty);

      final readOnlyNotes = parseCodeReviewArguments('focus on auth & tests');
      expect(readOnlyNotes.autoFix, isFalse);
      expect(readOnlyNotes.focusNotes, 'focus on auth & tests');

      final fixFlag = parseCodeReviewArguments('--fix check null safety');
      expect(fixFlag.autoFix, isTrue);
      expect(fixFlag.focusNotes, 'check null safety');

      final fixFlagMiddle = parseCodeReviewArguments('auth --FIX middleware');
      expect(fixFlagMiddle.autoFix, isTrue);
      expect(fixFlagMiddle.focusNotes, 'auth middleware');
    });

    test('formatAiCodeReviewPrompt includes read-only directive, repo/scope/files, REVIEW.md, and schema', () {
      final readOnlyPrompt = formatAiCodeReviewPrompt(
        repoPath: '/workspace/demo',
        repoLabel: 'demo',
        scope: 'compare',
        baseRef: 'main',
        targetRef: 'main',
        sourceRef: 'feat/review',
        compareMode: 'three-dot',
        changedFiles: const ['lib/a.dart', 'lib/b.dart'],
        focusNotes: 'check race conditions',
        reviewMdPath: '/workspace/demo/REVIEW.md',
        reviewMdContent: 'Always check cancellation tokens.',
        autoFix: false,
      );
      expect(readOnlyPrompt, contains('Read-only inspection'));
      expect(
        readOnlyPrompt,
        contains('Do NOT edit, write, or modify any files'),
      );
      expect(readOnlyPrompt, contains('/workspace/demo'));
      expect(readOnlyPrompt, contains('compare (main...feat/review)'));
      expect(readOnlyPrompt, contains('lib/a.dart'));
      expect(readOnlyPrompt, contains('check race conditions'));
      expect(readOnlyPrompt, contains('Always check cancellation tokens.'));
      expect(readOnlyPrompt, contains('```superagent-code-review'));

      final autoFixPrompt = formatAiCodeReviewPrompt(
        repoPath: '/workspace/demo',
        scope: 'working',
        autoFix: true,
      );
      expect(autoFixPrompt, contains('`--fix` is enabled'));
      expect(
        autoFixPrompt,
        isNot(contains('Do NOT edit, write, or modify any files')),
      );
    });

    test('formatCodeReviewFixPrompt formats single and batch fix prompts', () {
      final single = formatCodeReviewFixPrompt(
        repoPath: '/workspace/demo',
        applyAll: false,
        findings: const [
          (
            file: 'lib/a.dart',
            startLine: 10,
            endLine: 14,
            severityLabel: '重要',
            title: '空指针风险',
            description: '缺少判空',
            suggestion: '添加 null guard',
          ),
        ],
      );
      expect(single, contains('Please fix this code review finding:'));
      expect(single, contains('lib/a.dart:10-14'));
      expect(single, contains('添加 null guard'));

      final batch = formatCodeReviewFixPrompt(
        repoPath: '/workspace/demo',
        applyAll: true,
        findings: const [
          (
            file: 'lib/a.dart',
            startLine: 10,
            endLine: 10,
            severityLabel: '重要',
            title: '问题 1',
            description: null,
            suggestion: null,
          ),
          (
            file: 'lib/b.dart',
            startLine: 20,
            endLine: 22,
            severityLabel: '细节建议',
            title: '问题 2',
            description: null,
            suggestion: null,
          ),
        ],
      );
      expect(batch, contains('all 2 code review findings'));
      expect(batch, contains('lib/a.dart:10'));
      expect(batch, contains('lib/b.dart:20-22'));
    });
  });

  group('Code review card parser', () {
    test('parses file-grouped findings, severities, and metadata', () {
      final parsed = parseCodeReviewCard(_sampleReviewResponse);
      expect(parsed, isNotNull);
      expect(parsed!.summary, contains('3 个需要关注的问题'));
      expect(parsed.repoPath, '/workspace/superagent');
      expect(parsed.scope, 'working');
      expect(parsed.baseRef, 'main');
      expect(parsed.findings, hasLength(3));
      expect(parsed.findingsByFile.keys.toList(), [
        'lib/auth/session.dart',
        'lib/ui/login_page.dart',
      ]);
      expect(parsed.findingsByFile['lib/auth/session.dart'], hasLength(2));
      expect(parsed.findingsByFile['lib/ui/login_page.dart'], hasLength(1));
      expect(parsed.leadingText, '已完成当前变更的只读代码评审。');
      expect(parsed.findings[0].severity, CodeReviewSeverity.important);
      expect(parsed.findings[0].lineLabel, '第 42-45 行');
      expect(parsed.findings[1].severity, CodeReviewSeverity.nit);
      expect(parsed.findings[1].lineLabel, '第 88 行');
      expect(parsed.findings[2].severity, CodeReviewSeverity.preExisting);
    });

    test('gracefully returns null for freeform markdown or malformed JSON', () {
      expect(parseCodeReviewCard(''), isNull);
      expect(parseCodeReviewCard('普通 Markdown 回复，没有结构化块。'), isNull);
      expect(parseCodeReviewCard('inline `code` and ``double`` ticks'), isNull);
      expect(
        parseCodeReviewCard('```superagent-code-review\n{not valid json}\n```'),
        isNull,
      );
    });

    test('parses uppercase code-review fence tags identically', () {
      const uppercaseFence = '''
```CODE-REVIEW
{
  "summary": "Uppercase tag",
  "findings": [
    {
      "id": "u1",
      "file": "lib/app.dart",
      "line": 9,
      "severity": "important",
      "title": "Check null"
    }
  ]
}
```
''';
      final parsed = parseCodeReviewCard(uppercaseFence);
      expect(parsed, isNotNull);
      expect(parsed!.summary, 'Uppercase tag');
      expect(parsed.findings, hasLength(1));
      expect(parsed.findings.single.filePath, 'lib/app.dart');
    });

    test('returns null when non-empty findings array drops all entries instead of showing no-issues banner', () {
      const allInvalidObject = '''
```superagent-code-review
{
  "summary": "Review",
  "findings": [
    {"id": "bad1", "file": "", "title": "missing file"},
    {"id": "bad2", "file": "lib/a.dart", "title": "", "description": ""},
    "not-an-object"
  ]
}
```
''';
      expect(parseCodeReviewCard(allInvalidObject), isNull);

      const allInvalidList = '''
```code-review
[
  {"file": "", "title": "missing file"},
  123
]
```
''';
      expect(parseCodeReviewCard(allInvalidList), isNull);

      // Explicitly empty findings array is still valid and represents "no issues found".
      const explicitEmpty = '''
```superagent-code-review
{
  "summary": "Clean diff",
  "findings": []
}
```
''';
      final emptyParsed = parseCodeReviewCard(explicitEmpty);
      expect(emptyParsed, isNotNull);
      expect(emptyParsed!.findings, isEmpty);
    });

    test('parses JSON strings containing triple backticks without early fence truncation', () {
      const withBackticks = r'''
Leading note.

```superagent-code-review
{
  "summary": "Has code example",
  "findings": [
    {
      "id": "f-bt",
      "file": "lib/foo.dart",
      "line": 10,
      "severity": "important",
      "title": "Use guarded block",
      "suggestion": "Replace with ```dart\nif (ok) { run(); }\n``` safely."
    }
  ]
}
```

Trailing note.
''';
      final parsed = parseCodeReviewCard(withBackticks);
      expect(parsed, isNotNull);
      expect(parsed!.findings, hasLength(1));
      expect(parsed.findings.first.suggestion, contains('```dart'));
      expect(parsed.leadingText, 'Leading note.');
      expect(parsed.trailingText, 'Trailing note.');
    });
  });

  group('InlineCodeReviewCard & CardRendererRegistry', () {
    testWidgets(
      'renders file-grouped card and fires locate, fix-one, and apply-all actions',
      (tester) async {
        final card = parseCodeReviewCard(_sampleReviewResponse)!;
        String? jumpedFile;
        int? jumpedStart;
        int? jumpedEnd;
        String? jumpedRepo;
        String? lastFixPrompt;
        bool? lastFixApplyAll;
        int? lastFixCount;

        for (final dark in [false, true]) {
          await tester.pumpWidget(
            _wrapThemed(
              InlineCodeReviewCard(
                messageId: 42,
                review: card,
                onJumpToDiff:
                    ({
                      required String filePath,
                      int? startLine,
                      int? endLine,
                      String? repoPath,
                    }) {
                      jumpedFile = filePath;
                      jumpedStart = startLine;
                      jumpedEnd = endLine;
                      jumpedRepo = repoPath;
                    },
                onRequestFix:
                    ({
                      required String prompt,
                      required bool applyAll,
                      required int findingCount,
                    }) {
                      lastFixPrompt = prompt;
                      lastFixApplyAll = applyAll;
                      lastFixCount = findingCount;
                    },
              ),
              dark: dark,
            ),
          );
          await tester.pumpAndSettle();

          expect(
            find.byKey(const Key('shell.codeReview.card.42')),
            findsOneWidget,
          );
          expect(find.text('代码评审结果'), findsOneWidget);
          expect(find.text('lib/auth/session.dart'), findsOneWidget);
          expect(find.text('lib/ui/login_page.dart'), findsOneWidget);
          expect(find.text('重要'), findsOneWidget);
          expect(find.text('细节建议'), findsOneWidget);
          expect(find.text('已有问题'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }

        await tester.tap(find.byKey(const Key('shell.codeReview.jump.42.0')));
        await tester.pumpAndSettle();
        expect(jumpedFile, 'lib/auth/session.dart');
        expect(jumpedStart, 42);
        expect(jumpedEnd, 45);
        expect(jumpedRepo, '/workspace/superagent');

        await tester.tap(find.byKey(const Key('shell.codeReview.fixOne.42.0')));
        await tester.pumpAndSettle();
        expect(lastFixApplyAll, isFalse);
        expect(lastFixCount, 1);
        expect(lastFixPrompt, contains('lib/auth/session.dart:42-45'));

        await tester.tap(find.byKey(const Key('shell.codeReview.applyAll.42')));
        await tester.pumpAndSettle();
        expect(lastFixApplyAll, isTrue);
        expect(lastFixCount, 3);
        expect(lastFixPrompt, contains('all 3 code review findings'));
      },
    );

    testWidgets(
      'default locate action opens RightDock diff tab with focus file and line range',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        final card = parseCodeReviewCard(_sampleReviewResponse)!;
        final connBloc = ConnectionBloc();
        final shellLayout = ShellLayoutCubit();
        final rightDock = RightDockCubit(connection: connBloc);
        addTearDown(() async {
          await shellLayout.close();
          await rightDock.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: shellLayout),
              BlocProvider.value(value: rightDock),
            ],
            child: _wrapThemed(
              InlineCodeReviewCard(messageId: 7, review: card),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.codeReview.jump.7.0')));
        await tester.pumpAndSettle();

        expect(shellLayout.state.rightInspectorOpen, isTrue);
        final diffTab = rightDock.state.tabs.firstWhere(
          (t) => t.kind == RightPanelTabKind.diff,
        );
        expect(diffTab.rootPath, '/workspace/superagent');
        expect(diffTab.previewFilePath, 'lib/auth/session.dart');
        expect(diffTab.highlightStartLine, 42);
        expect(diffTab.highlightEndLine, 45);

        // Re-locating another finding reuses the same diff tab and bumps openSeq.
        final firstSeq = diffTab.openSeq;
        await tester.tap(find.byKey(const Key('shell.codeReview.jump.7.2')));
        await tester.pumpAndSettle();
        final diffTabs = rightDock.state.tabs
            .where((t) => t.kind == RightPanelTabKind.diff)
            .toList();
        expect(diffTabs, hasLength(1));
        expect(diffTabs.single.previewFilePath, 'lib/ui/login_page.dart');
        expect(diffTabs.single.highlightStartLine, 12);
        expect(diffTabs.single.openSeq, greaterThan(firstSeq));
      },
    );

    test('CardRendererRegistry recognizes structured code review messages for assistant only', () {
      final assistantMsg = ConversationItemView(
        id: 1,
        speaker: 'agent',
        author: 'Reviewer',
        text: _sampleReviewResponse,
        at: 1000,
      );
      final personMsg = ConversationItemView(
        id: 2,
        speaker: 'person',
        author: 'You',
        text: _sampleReviewResponse,
        at: 1001,
      );
      final plainMsg = ConversationItemView(
        id: 3,
        speaker: 'agent',
        author: 'Reviewer',
        text: 'Looks good to me!',
        at: 1002,
      );

      expect(
        CardRendererRegistry.hasPrimaryStructuredCard(assistantMsg),
        isTrue,
      );
      expect(CardRendererRegistry.hasPrimaryStructuredCard(personMsg), isFalse);
      expect(CardRendererRegistry.hasPrimaryStructuredCard(plainMsg), isFalse);
    });

    testWidgets(
      'CardRendererRegistry caches multiple assistant bubbles across repeated builds and skips plain text',
      (tester) async {
        CardRendererRegistry.resetReviewCacheForTest();
        addTearDown(CardRendererRegistry.resetReviewCacheForTest);

        const secondReviewResponse = '''
```code-review
{
  "summary": "发现 1 个问题。",
  "findings": [
    {
      "id": "s1",
      "file": "lib/router.dart",
      "line": 14,
      "severity": "nit",
      "title": "补充注释"
    }
  ]
}
```
''';
        const dartSnippet = '''
```dart
void main() {
  final count = 1;
}
```
''';
        const malformedReview = '''
```superagent-code-review
{not valid json
```
''';

        final messages = <ConversationItemView>[
          ConversationItemView(
            id: 101,
            speaker: 'agent',
            author: 'Reviewer',
            text: _sampleReviewResponse,
            at: 1000,
          ),
          ConversationItemView(
            id: 102,
            speaker: 'agent',
            author: 'Reviewer',
            text: secondReviewResponse,
            at: 1001,
          ),
          ConversationItemView(
            id: 103,
            speaker: 'agent',
            author: 'Reviewer',
            text: dartSnippet,
            at: 1002,
          ),
          ConversationItemView(
            id: 104,
            speaker: 'agent',
            author: 'Reviewer',
            text: malformedReview,
            at: 1003,
          ),
          ConversationItemView(
            id: 105,
            speaker: 'agent',
            author: 'Reviewer',
            text: 'Plain assistant response with no code fences.',
            at: 1004,
          ),
        ];

        late BuildContext capturedContext;
        await tester.pumpWidget(
          _wrapThemed(
            Builder(
              builder: (context) {
                capturedContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        // Simulate 25 rebuild frames alternating all 5 assistant bubbles,
        // invoking both hasPrimaryStructuredCard and buildPrimaryBody just
        // like ConversationBubble.build does.
        for (var frame = 0; frame < 25; frame++) {
          for (final item in messages) {
            final hasCard = CardRendererRegistry.hasPrimaryStructuredCard(item);
            final body = CardRendererRegistry.buildPrimaryBody(
              capturedContext,
              ConversationCardContext(
                item: item,
                wrapQuoteSource: (child) => child,
              ),
            );
            final expectReviewCard = item.id == 101 || item.id == 102;
            expect(hasCard, expectReviewCard);
            expect(
              body,
              expectReviewCard ? isA<InlineCodeReviewCard>() : isNull,
            );
          }
          if (frame == 0) {
            // Only the 4 fenced messages should have been parsed; plain text
            // bypasses both the parser and the cache.
            expect(CardRendererRegistry.reviewParseCount, 4);
            expect(CardRendererRegistry.reviewCacheLength, 4);
          }
        }

        // Parse count stays constant across all 25 frames (4 parses instead of
        // 250 with a single-slot cache).
        expect(CardRendererRegistry.reviewParseCount, 4);
        expect(CardRendererRegistry.reviewCacheLength, 4);
      },
    );

    test('CardRendererRegistry bounds cache size with LRU eviction and promotes hits', () {
      CardRendererRegistry.resetReviewCacheForTest();
      addTearDown(CardRendererRegistry.resetReviewCacheForTest);

      final capacity = CardRendererRegistry.reviewCacheCapacity;
      ConversationItemView fencedItem(int index) => ConversationItemView(
        id: index,
        speaker: 'agent',
        author: 'Reviewer',
        text: '```dart\nfinal v = $index;\n```',
        at: 2000 + index,
      );

      // Fill cache to capacity: keys 0 .. capacity - 1.
      for (var i = 0; i < capacity; i++) {
        expect(
          CardRendererRegistry.hasPrimaryStructuredCard(fencedItem(i)),
          isFalse,
        );
      }
      expect(CardRendererRegistry.reviewCacheLength, capacity);
      expect(CardRendererRegistry.reviewParseCount, capacity);

      // Touch entry 0 to promote it to most-recently-used; entry 1 is now LRU.
      expect(
        CardRendererRegistry.hasPrimaryStructuredCard(fencedItem(0)),
        isFalse,
      );
      expect(CardRendererRegistry.reviewParseCount, capacity);

      // Insert one more entry; cache stays bounded and evicts entry 1, not 0.
      expect(
        CardRendererRegistry.hasPrimaryStructuredCard(fencedItem(capacity)),
        isFalse,
      );
      expect(CardRendererRegistry.reviewCacheLength, capacity);
      expect(CardRendererRegistry.reviewParseCount, capacity + 1);

      // Entry 0 is still cached (no additional parse).
      expect(
        CardRendererRegistry.hasPrimaryStructuredCard(fencedItem(0)),
        isFalse,
      );
      expect(CardRendererRegistry.reviewParseCount, capacity + 1);

      // Entry 1 was evicted and triggers a fresh parse.
      expect(
        CardRendererRegistry.hasPrimaryStructuredCard(fencedItem(1)),
        isFalse,
      );
      expect(CardRendererRegistry.reviewCacheLength, capacity);
      expect(CardRendererRegistry.reviewParseCount, capacity + 2);

      // Plain messages without triple backticks never evict cached entries.
      for (var i = 0; i < capacity * 2; i++) {
        final plain = ConversationItemView(
          id: 10000 + i,
          speaker: 'agent',
          author: 'Reviewer',
          text: 'Plain streaming update #$i without fences',
          at: 3000 + i,
        );
        expect(CardRendererRegistry.hasPrimaryStructuredCard(plain), isFalse);
      }
      expect(CardRendererRegistry.reviewParseCount, capacity + 2);
      expect(
        CardRendererRegistry.hasPrimaryStructuredCard(fencedItem(0)),
        isFalse,
      );
      expect(CardRendererRegistry.reviewParseCount, capacity + 2);
    });

    test('CardRendererRegistry handles growing streaming messages and uppercase fences cleanly', () {
      CardRendererRegistry.resetReviewCacheForTest();
      addTearDown(CardRendererRegistry.resetReviewCacheForTest);

      final capacity = CardRendererRegistry.reviewCacheCapacity;
      final prefix = '```CODE-REVIEW\n{"summary":"Streaming","findings":[';
      final buffer = StringBuffer(prefix);

      // Stream more intermediate chunks than cache capacity to verify bounding.
      for (var i = 0; i < capacity + 12; i++) {
        if (i > 0) buffer.write(',');
        buffer.write(
          '{"id":"f$i","file":"lib/f$i.dart","line":${i + 1},"title":"Issue $i"}',
        );
        final partial = ConversationItemView(
          id: 500,
          speaker: 'agent',
          author: 'Reviewer',
          text: buffer.toString(),
          at: 4000 + i,
        );
        expect(CardRendererRegistry.hasPrimaryStructuredCard(partial), isFalse);
        expect(
          CardRendererRegistry.reviewCacheLength,
          lessThanOrEqualTo(capacity),
        );
      }

      // Once the closing fence arrives, the completed message parses cleanly
      // and subsequent calls hit the cache.
      buffer.write(']}\n```');
      final complete = ConversationItemView(
        id: 500,
        speaker: 'agent',
        author: 'Reviewer',
        text: buffer.toString(),
        at: 5000,
      );
      expect(CardRendererRegistry.hasPrimaryStructuredCard(complete), isTrue);
      final parsesAfterComplete = CardRendererRegistry.reviewParseCount;
      expect(CardRendererRegistry.hasPrimaryStructuredCard(complete), isTrue);
      expect(CardRendererRegistry.reviewParseCount, parsesAfterComplete);
    });
  });

  group('GitPrActionBar AI 评审 trigger & GitDiffState highlight matching', () {
    testWidgets(
      'renders AI 评审 button when onAiReview is provided and invokes callback',
      (tester) async {
        var triggered = false;
        const status = GitStatusView(
          isGitRepo: true,
          repoRoot: '/workspace/demo',
          branch: 'feat/code-review',
          scope: 'working',
          files: [
            GitChangedFileView(
              path: 'lib/app.dart',
              absolutePath: '/workspace/demo/lib/app.dart',
              status: 'modified',
            ),
          ],
        );

        await tester.pumpWidget(
          _wrapThemed(
            GitPrActionBar(
              status: status,
              prStatus: null,
              prLoading: false,
              prError: null,
              mutationBusy: false,
              mutationError: null,
              mutationNotice: null,
              canMutate: true,
              isDetachedHead: false,
              workingTreeDirty: true,
              onCommitOrPush: () {},
              onCreatePr: () {},
              onOpenPr: () {},
              onFixChecks: () {},
              onMergePr: () {},
              onAiReview: () => triggered = true,
              onDismissFeedback: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.gitDiff.prActionsMenu')));
        await tester.pumpAndSettle();
        final aiButton = find.byKey(const Key('shell.gitDiff.aiReviewButton'));
        expect(aiButton, findsOneWidget);
        expect(find.text('AI 评审'), findsOneWidget);

        await tester.tap(aiButton);
        await tester.pumpAndSettle();
        expect(triggered, isTrue);
      },
    );

    test('GitDiffState.isLineHighlighted matches lines inside highlighted range for selected file', () {
      final state = GitDiffState(
        selectedFilePath: 'lib/auth/session.dart',
        highlightedFilePath: 'lib/auth/session.dart',
        highlightedStartLine: 42,
        highlightedEndLine: 45,
      );
      const line41 = DiffLine(
        kind: DiffLineKind.context,
        oldLine: 41,
        newLine: 41,
        content: 'before',
        flatIndex: 0,
      );
      const line42 = DiffLine(
        kind: DiffLineKind.added,
        oldLine: null,
        newLine: 42,
        content: 'added',
        flatIndex: 1,
      );
      const line45 = DiffLine(
        kind: DiffLineKind.removed,
        oldLine: 45,
        newLine: null,
        content: 'removed',
        flatIndex: 2,
      );
      const line46 = DiffLine(
        kind: DiffLineKind.context,
        oldLine: 46,
        newLine: 46,
        content: 'after',
        flatIndex: 3,
      );

      expect(state.isLineHighlighted(line41), isFalse);
      expect(state.isLineHighlighted(line42), isTrue);
      expect(state.isLineHighlighted(line45), isTrue);
      expect(state.isLineHighlighted(line46), isFalse);

      final differentFile = state.copyWith(selectedFilePath: 'lib/other.dart');
      expect(differentFile.isLineHighlighted(line42), isFalse);
    });
  });

  group('PR review regression tests', () {
    test('RightDockCubit.openDiffTab without root/project/focus creates a new tab and preserves existing highlight', () async {
      final fake = FakeTransport();
      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final dock = RightDockCubit(connection: conn);
      addTearDown(() async {
        await dock.close();
        await conn.close();
      });

      final focused = dock.openDiffTab(
        rootPath: '/workspace/demo',
        focusFilePath: 'lib/auth/session.dart',
        highlightStartLine: 42,
        highlightEndLine: 45,
      );
      expect(focused, isNotNull);
      expect(focused!.previewFilePath, 'lib/auth/session.dart');
      expect(focused.highlightStartLine, 42);

      // Opening a plain Diff tab without root/project/focus must NOT reuse
      // the existing tab or wipe its previewFilePath/highlight.
      final plain = dock.openDiffTab();
      expect(plain, isNotNull);
      expect(plain!.id, isNot(focused.id));
      expect(
        dock.state.tabs.where((t) => t.kind == RightPanelTabKind.diff),
        hasLength(2),
      );
      final originalAfter = dock.state.tabById(focused.id)!;
      expect(originalAfter.previewFilePath, 'lib/auth/session.dart');
      expect(originalAfter.highlightStartLine, 42);
      expect(originalAfter.highlightEndLine, 45);

      // Focusing a file without root/project still reuses an existing diff tab.
      final reusedForFocus = dock.openDiffTab(
        focusFilePath: 'lib/ui/login_page.dart',
        highlightStartLine: 12,
      );
      expect(reusedForFocus?.id, focused.id);
      expect(reusedForFocus?.previewFilePath, 'lib/ui/login_page.dart');
      expect(reusedForFocus?.highlightStartLine, 12);
    });

    test('GitDiffCubit.focusFileAndLines ignores stale async completion when superseded by a newer focus call', () async {
      const repoPath = '/workspace/demo';
      final slowDiffA = Completer<GitFileDiffView>();
      final fake = FakeTransport();
      fake.gitStatuses[repoPath] = const GitStatusView(
        isGitRepo: true,
        repoRoot: repoPath,
        branch: 'main',
        scope: 'working',
        files: [
          GitChangedFileView(
            path: 'lib/a.dart',
            absolutePath: '$repoPath/lib/a.dart',
            status: 'M',
          ),
          GitChangedFileView(
            path: 'lib/b.dart',
            absolutePath: '$repoPath/lib/b.dart',
            status: 'M',
          ),
        ],
      );
      fake.onGitDiff = (path, filePath, scope, baseRef) {
        if (filePath == 'lib/a.dart') {
          return slowDiffA.future;
        }
        return Future.value(
          GitFileDiffView(
            repoRoot: repoPath,
            filePath: filePath,
            absolutePath: '$repoPath/$filePath',
            status: 'M',
            diff: '@@ -1,3 +1,4 @@\n context\n+added in b\n context2\n',
          ),
        );
      };

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final cubit = GitDiffCubit(sessionPort: conn);
      addTearDown(() async {
        await cubit.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok',
        ),
      );
      await conn.stream.firstWhere((s) => s.isConnected);

      // Initialize with empty file diff first, then trigger slow A followed by fast B.
      final initFuture = cubit.initialize(
        initialRoot: repoPath,
        localProjects: const [],
      );
      // Complete the initial auto-selected diff for lib/a.dart or let it be superseded.
      await Future<void>.delayed(Duration.zero);

      final focusA = cubit.focusFileAndLines(
        filePath: 'lib/a.dart',
        startLine: 10,
        endLine: 12,
      );
      final focusB = cubit.focusFileAndLines(
        filePath: 'lib/b.dart',
        startLine: 2,
        endLine: 2,
      );
      await focusB;
      expect(cubit.state.highlightedFilePath, 'lib/b.dart');
      expect(cubit.state.highlightedStartLine, 2);
      expect(cubit.state.highlightedEndLine, 2);

      // Now complete slow A — it MUST NOT overwrite B's highlight.
      slowDiffA.complete(
        const GitFileDiffView(
          repoRoot: repoPath,
          filePath: 'lib/a.dart',
          absolutePath: '$repoPath/lib/a.dart',
          status: 'M',
          diff: '@@ -10,2 +10,3 @@\n old\n+new in a\n end\n',
        ),
      );
      await focusA;
      await initFuture;

      expect(cubit.state.selectedFilePath, 'lib/b.dart');
      expect(cubit.state.highlightedFilePath, 'lib/b.dart');
      expect(cubit.state.highlightedStartLine, 2);
      expect(cubit.state.highlightedEndLine, 2);
    });

    testWidgets(
      'GitDiffTab renders highlighted diff lines and triggers _handleAiReview with REVIEW.md and re-entrancy guard',
      (tester) async {
        const repoPath = '/workspace/demo';
        const proj = ProjectView(name: 'demo', kind: 'local', path: repoPath);
        final readMdCompleter = Completer<FsFilePreviewView>();
        var readFileCalls = 0;
        final fake = _AsyncReadFileTransport(
          initialProjects: const [proj],
          onReadFileAsync: (path) {
            readFileCalls++;
            if (path == '$repoPath/REVIEW.md') {
              return readMdCompleter.future;
            }
            return Future.error(const SuperAgentApiException(404, 'not found'));
          },
        );
        fake.gitStatuses[repoPath] = const GitStatusView(
          isGitRepo: true,
          repoRoot: repoPath,
          branch: 'feat/review',
          scope: 'working',
          files: [
            GitChangedFileView(
              path: 'lib/a.dart',
              absolutePath: '$repoPath/lib/a.dart',
              status: 'M',
              added: 2,
              removed: 1,
            ),
            GitChangedFileView(
              path: 'lib/b.dart',
              absolutePath: '$repoPath/lib/b.dart',
              status: 'M',
              added: 1,
              removed: 0,
            ),
          ],
          totalAdded: 3,
          totalRemoved: 1,
        );
        fake.gitDiffs['lib/a.dart'] = const GitFileDiffView(
          repoRoot: repoPath,
          filePath: 'lib/a.dart',
          absolutePath: '$repoPath/lib/a.dart',
          status: 'M',
          diff: '@@ -1,2 +1,3 @@\n line1\n+line2\n line3\n',
        );
        fake.gitDiffs['lib/b.dart'] = const GitFileDiffView(
          repoRoot: repoPath,
          filePath: 'lib/b.dart',
          absolutePath: '$repoPath/lib/b.dart',
          status: 'M',
          diff: '@@ -40,2 +40,4 @@\n ctx40\n+added41\n+added42\n ctx43\n',
        );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        addTearDown(conn.close);
        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        final dispatchedPrompts = <(String, DiffPromptKind)>[];

        await tester.pumpWidget(
          BlocProvider<ConnectionBloc>.value(
            value: conn,
            child: _wrapThemed(
              SizedBox(
                width: 760,
                height: 600,
                child: GitDiffTab(
                  tab: const RightPanelTab(
                    id: 'diff-1',
                    kind: RightPanelTabKind.diff,
                    rootPath: repoPath,
                    projectName: 'demo',
                    previewFilePath: 'lib/b.dart',
                    highlightStartLine: 41,
                    highlightEndLine: 42,
                    openSeq: 1,
                    ordinal: 1,
                  ),
                  projects: const [proj],
                  onSendReviewBatch:
                      (prompt, {kind = DiffPromptKind.reviewBatch}) {
                        dispatchedPrompts.add((prompt, kind));
                        return true;
                      },
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Focused file lib/b.dart should be selected and its added line 41 rendered with highlight surface.
        expect(find.text('added41'), findsOneWidget);
        final highlightedRow = find.byKey(const Key('shell.gitDiff.line.1'));
        expect(highlightedRow, findsOneWidget);
        final highlightedBox = tester
            .widgetList<Container>(
              find.descendant(
                of: highlightedRow,
                matching: find.byType(Container),
              ),
            )
            .where((c) {
              final deco = c.decoration;
              return deco is BoxDecoration &&
                  deco.color == AppVisualTokens.light.statusInfoSurface;
            });
        expect(highlightedBox, isNotEmpty);

        // Tap AI 评审 twice while REVIEW.md read is in flight: re-entrancy guard blocks second tap.
        await tester.tap(find.byKey(const Key('shell.gitDiff.prActionsMenu')));
        await tester.pumpAndSettle();
        final aiButton = find.byKey(const Key('shell.gitDiff.aiReviewButton'));
        expect(aiButton, findsOneWidget);
        await tester.tap(aiButton);
        await tester.pump();
        await tester.tap(find.byKey(const Key('shell.gitDiff.prActionsMenu')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.gitDiff.aiReviewButton')));
        await tester.pump();
        expect(readFileCalls, 1);

        readMdCompleter.complete(
          const FsFilePreviewView(
            path: '$repoPath/REVIEW.md',
            name: 'REVIEW.md',
            content: 'Always verify async cancellation.',
          ),
        );
        await tester.pumpAndSettle();

        expect(dispatchedPrompts, hasLength(1));
        expect(dispatchedPrompts.single.$2, DiffPromptKind.aiReviewRequest);
        expect(
          dispatchedPrompts.single.$1,
          contains('Always verify async cancellation.'),
        );
        expect(dispatchedPrompts.single.$1, contains('lib/b.dart'));
      },
    );

    testWidgets(
      'InlineCodeReviewCard._handleFix prioritizes item.ticketId over active plan and resolves label via TicketBoardCubit',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        const ticketA = TicketSummary(
          id: 'T-A',
          shortName: 'auth-fix',
          title: 'Fix auth session',
          scope: 'acme/gui',
          role: 'coder',
          phase: TicketPhase.working,
        );
        const ticketB = TicketSummary(
          id: 'T-B',
          shortName: 'other-task',
          title: 'Other active task',
          scope: 'acme/gui',
          role: 'coder',
          phase: TicketPhase.working,
        );
        const activePlan = PlanDetailView(
          id: 99,
          slug: 'plan-alpha',
          title: 'Alpha Plan',
          status: PlanStatus.executing,
        );

        final fake = FakeTransport(initialTickets: const [ticketA, ticketB]);
        fake.currentPlans = const [activePlan];

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final plans = PlansBloc(connection: conn);
        final layout = ShellLayoutCubit();
        addTearDown(() async {
          await layout.close();
          await plans.close();
          await mainSession.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok',
          ),
        );
        await conn.stream.firstWhere((s) => s.isConnected);
        await board.stream.firstWhere((s) => s.tickets.length >= 2);
        detail.add(const TicketPanelOpened('T-B'));
        await detail.stream.firstWhere((s) => s.ticket?.id == 'T-B');
        plans.add(const PlanSelected(99));
        await plans.stream.firstWhere((s) => s.detail?.id == 99);
        layout.selectSection(NavSection.work);
        layout.setBoardViewMode('plans');

        final card = parseCodeReviewCard(_sampleReviewResponse)!;
        final ticketItem = ConversationItemView(
          id: 55,
          speaker: 'agent',
          author: 'Reviewer',
          text: _sampleReviewResponse,
          at: 1000,
          ticketId: 'T-A',
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: mainSession),
              BlocProvider.value(value: plans),
              BlocProvider.value(value: layout),
            ],
            child: _wrapThemed(
              ActionToastHost(
                child: InlineCodeReviewCard(
                  messageId: 55,
                  item: ticketItem,
                  review: card,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.codeReview.fixOne.55.0')));
        await tester.pumpAndSettle();

        // Must route to ticket T-A (NOT plan 99 and NOT active ticket T-B).
        expect(fake.calls.any((c) => c.startsWith('reply:T-A:')), isTrue);
        expect(fake.calls.any((c) => c.startsWith('reply:T-B:')), isFalse);
        expect(fake.calls.any((c) => c.startsWith('planMessage:')), isFalse);
        // Toast must show T-A's shortName ('auth-fix'), not T-B's ('other-task').
        expect(find.text('已发送单项修复请求到任务 auth-fix'), findsOneWidget);
      },
    );

    testWidgets(
      'WorkbenchComposer /code-review loads gitStatus & REVIEW.md, saves historyText, and cancels stale epoch',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        const repoPath = '/workspace/demo';
        const proj = ProjectView(name: 'demo', kind: 'local', path: repoPath);

        final fake = FakeTransport(initialProjects: const [proj]);
        fake.gitStatuses[repoPath] = const GitStatusView(
          isGitRepo: true,
          repoRoot: repoPath,
          branch: 'feat/slash',
          baseRef: 'main',
          scope: 'working',
          files: [
            GitChangedFileView(
              path: 'lib/service.dart',
              absolutePath: '$repoPath/lib/service.dart',
              status: 'M',
            ),
          ],
        );
        fake.filePreviews['$repoPath/REVIEW.md'] = const FsFilePreviewView(
          path: '$repoPath/REVIEW.md',
          name: 'REVIEW.md',
          content: 'Check null safety in service layer.',
        );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final controller = WorkbenchComposerController();
        addTearDown(() async {
          controller.dispose();
          await mainSession.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: mainSession),
            ],
            child: BlocBuilder<ConnectionBloc, HubConnectionState>(
              builder: (context, connState) => _wrapThemed(
                WorkbenchComposer(
                  controller: controller,
                  conn: connState,
                  gov: const GovernanceState(projects: [proj]),
                  board: const TicketBoardState(),
                  detail: const TicketDetailState(),
                  session: const MainSessionState(),
                  onJumpToMessage: (_) {},
                  onMessageSent: () {},
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok',
          ),
        );
        await tester.pumpAndSettle();

        final field = find.byKey(const Key('shell.composerField'));
        await tester.enterText(field, '/code-review focus error handling');
        await tester.pump();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        final instructCalls = fake.calls
            .where((c) => c.startsWith('instruct:'))
            .toList();
        expect(instructCalls, hasLength(1));
        expect(instructCalls.single, contains('lib/service.dart'));
        expect(
          instructCalls.single,
          contains('Check null safety in service layer.'),
        );
        expect(instructCalls.single, contains('focus error handling'));
        expect(instructCalls.single, contains('Read-only inspection'));

        // Verify raw slash command was stored in composer history (Up arrow recalls it).
        await tester.tap(field);
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(
          controller.textController.text,
          '/code-review focus error handling',
        );

        // Now verify _slashActionEpoch cancellation when a slow /code-review is
        // superseded by a concurrent slash command in the same session.
        final staleStatusCompleter = Completer<GitStatusView>();
        var statusCallCount = 0;
        fake.onGitStatus = (path, scope, baseRef) {
          statusCallCount++;
          if (statusCallCount == 1) {
            return staleStatusCompleter.future;
          }
          return Future.value(fake.gitStatuses[repoPath]!);
        };
        fake.calls.clear();

        await tester.enterText(field, '/code-review first-stale-run');
        await tester.pump();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();

        // Switch to a different session, run another /code-review (bumping
        // _slashActionEpoch), then switch back to the original session before
        // the first gitStatus resolves.
        final originalSession = controller.currentSessionId;
        controller.switchSession('session-other');
        await tester.pump();
        await tester.enterText(field, '/code-review second-winning-run');
        await tester.pump();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        controller.switchSession(originalSession);
        await tester.pump();

        // Now resolve the stale first gitStatus; it must NOT dispatch despite
        // currentSessionId matching submitSessionId again.
        staleStatusCompleter.complete(fake.gitStatuses[repoPath]!);
        await tester.pumpAndSettle();

        final postRaceInstructs = fake.calls
            .where((c) => c.startsWith('instruct:'))
            .toList();
        expect(postRaceInstructs, hasLength(1));
        expect(postRaceInstructs.single, contains('second-winning-run'));
        expect(postRaceInstructs.single, isNot(contains('first-stale-run')));
      },
    );

    testWidgets(
      'LobeShellView shows localized Toast when Git Diff AI 评审 triggers on Workbench fallback',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        const repoPath = '/workspace/demo';
        const proj = ProjectView(name: 'demo', kind: 'local', path: repoPath);
        final fake = FakeTransport(initialProjects: const [proj]);
        fake.gitStatuses[repoPath] = const GitStatusView(
          isGitRepo: true,
          repoRoot: repoPath,
          branch: 'feat/ai-review',
          scope: 'working',
          files: [
            GitChangedFileView(
              path: 'lib/app.dart',
              absolutePath: '$repoPath/lib/app.dart',
              status: 'M',
            ),
          ],
        );
        fake.gitDiffs['lib/app.dart'] = const GitFileDiffView(
          repoRoot: repoPath,
          filePath: 'lib/app.dart',
          absolutePath: '$repoPath/lib/app.dart',
          status: 'M',
          diff: '@@ -1,1 +1,2 @@\n a\n+b\n',
        );

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final gov = GovernanceBloc(connection: conn);
        final insights = InsightsBloc(connection: conn);
        final plans = PlansBloc(connection: conn);
        final layoutCubit = ShellLayoutCubit(storage: storage);
        final rightDock = RightDockCubit(connection: conn);

        tester.view.physicalSize = const Size(1440, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() async {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
          await rightDock.close();
          await layoutCubit.close();
          await plans.close();
          await insights.close();
          await gov.close();
          await mainSession.close();
          await detail.close();
          await board.close();
          await conn.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider<ConnectionBloc>.value(value: conn),
              BlocProvider<TicketBoardCubit>.value(value: board),
              BlocProvider<TicketDetailBloc>.value(value: detail),
              BlocProvider<MainSessionBloc>.value(value: mainSession),
              BlocProvider<GovernanceBloc>.value(value: gov),
              BlocProvider<InsightsBloc>.value(value: insights),
              BlocProvider<PlansBloc>.value(value: plans),
              BlocProvider<ShellLayoutCubit>.value(value: layoutCubit),
              BlocProvider<RightDockCubit>.value(value: rightDock),
            ],
            child: MaterialApp(
              theme: ThemeData(extensions: const [AppVisualTokens.light]),
              home: AppTheme(
                data: systemCjkLightDesktopTheme,
                child: const LobeShellView(),
              ),
            ),
          ),
        );

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok',
          ),
        );
        await tester.pumpAndSettle();

        // Open Right Dock inspector, launch a Git Diff tab, and tap AI 评审.
        layoutCubit.openInspector(sizeClass: WindowSizeClass.expanded);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.rightDock.launch.diff')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.gitDiff.prActionsMenu')));
        await tester.pumpAndSettle();
        final aiButton = find.byKey(const Key('shell.gitDiff.aiReviewButton'));
        expect(aiButton, findsOneWidget);
        await tester.tap(aiButton);
        await tester.pumpAndSettle();

        expect(find.text('已将 AI 代码评审请求插入工作台输入框'), findsOneWidget);
      },
    );
  });
}

class _AsyncReadFileTransport extends FakeTransport {
  final Future<FsFilePreviewView> Function(String path) onReadFileAsync;

  _AsyncReadFileTransport({
    super.initialProjects,
    required this.onReadFileAsync,
  });

  @override
  Future<FsFilePreviewView> readFile({required String path, int? maxBytes}) {
    calls.add('readFile:$path');
    return onReadFileAsync(path);
  }
}
