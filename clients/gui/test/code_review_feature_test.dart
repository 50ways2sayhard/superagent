import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/conversation/state/code_review_card_parser.dart';
import 'package:superagent_gui/features/conversation/ui/cards/card_renderer_registry.dart';
import 'package:superagent_gui/features/conversation/ui/cards/inline_code_review_card.dart';
import 'package:superagent_gui/features/git_diff/state/diff_parser.dart';
import 'package:superagent_gui/features/git_diff/state/git_diff_cubit.dart';
import 'package:superagent_gui/features/git_diff/state/review_comment.dart';
import 'package:superagent_gui/features/git_diff/ui/git_pr_action_bar.dart';
import 'package:superagent_gui/features/shell/state/right_dock_cubit.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';

Widget _wrapThemed(Widget child, {bool dark = false}) {
  final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
  return MaterialApp(
    theme: ThemeData(
      brightness: dark ? Brightness.dark : Brightness.light,
      extensions: [tokens],
    ),
    home: FTheme(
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
      expect(parseCodeReviewCard('普通 Markdown 回复，没有结构化块。'), isNull);
      expect(
        parseCodeReviewCard('```superagent-code-review\n{not valid json}\n```'),
        isNull,
      );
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
}
