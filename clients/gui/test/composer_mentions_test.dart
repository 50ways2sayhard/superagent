import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/models/composer_reply_target.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_conversation_tab.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/shell/ui/center/project_mention.dart';
import 'package:superagent_gui/features/shell/ui/center/composer_mentions.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

/// WCAG relative luminance of [c] (alpha ignored).
double _luminance(Color c) {
  double channel(int v) {
    final s = v / 255.0;
    return s <= 0.03928
        ? s / 12.92
        : ((s + 0.055) / 1.055) * ((s + 0.055) / 1.055);
  }

  return 0.2126 * channel((c.r * 255).round()) +
      0.7152 * channel((c.g * 255).round()) +
      0.0722 * channel((c.b * 255).round());
}

/// WCAG contrast ratio between two opaque colors (1.0 = indistinguishable).
double _contrastRatio(Color a, Color b) {
  final la = _luminance(a);
  final lb = _luminance(b);
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  const gov = GovernanceState(
    roles: [
      RoleView(
        name: 'Reviewer',
        collaboration: 'review',
        prompt: '你是资深 AI 代码审查专家。',
        providerName: 'anthropic',
        providerKind: 'approved_saas',
        modelId: 'm1',
      ),
      RoleView(
        name: 'Developer',
        collaboration: 'solo',
        prompt: '扮演 IT 专家。',
        providerName: 'anthropic',
        providerKind: 'approved_saas',
        modelId: 'm1',
      ),
    ],
  );

  Widget wrap(Widget child, {required bool dark}) {
    final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
    return MaterialApp(
      theme: ThemeData(
        brightness: dark ? Brightness.dark : Brightness.light,
        extensions: [tokens],
      ),
      home: AppTheme(
        data: dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme,
        child: Scaffold(
          body: Center(child: SizedBox(width: 640, child: child)),
        ),
      ),
    );
  }

  Widget popup({required int selectedIndex}) {
    final candidates = [for (final r in gov.roles) ComposerMentionItem.role(r)];
    final controller = ScrollController();
    return ComposerMentionPopup(
      conn: const HubConnectionState(),
      gov: gov,
      candidates: candidates,
      query: '',
      selectedIndex: selectedIndex,
      searchingFiles: false,
      scrollController: controller,
      itemKeyFor: (suffix) => GlobalKey(debugLabel: 'mention:$suffix'),
      onSelect: (_) {},
    );
  }

  /// Resolves the row container's background for [keySuffix].
  Color rowFill(WidgetTester tester, String keySuffix) {
    // The row's own Container is the outermost one under the option key;
    // `RoleAvatar` nests another Container inside it.
    final containers = tester.widgetList<Container>(
      find.descendant(
        of: find.byKey(Key('shell.composer.mentionOption.$keySuffix')),
        matching: find.byType(Container),
      ),
    );
    final decoration = containers.first.decoration! as BoxDecoration;
    return decoration.color!;
  }

  group('ComposerMentionPopup selected row contrast', () {
    for (final dark in [true, false]) {
      final label = dark ? 'dark' : 'light';

      testWidgets('$label: selected row stands out from the popup surface', (
        tester,
      ) async {
        addTearDown(() {});
        await tester.pumpWidget(wrap(popup(selectedIndex: 0), dark: dark));
        await tester.pumpAndSettle();

        final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
        final selected = rowFill(tester, 'role.Reviewer');
        final unselected = rowFill(tester, 'role.Developer');

        expect(unselected, Colors.transparent);
        expect(
          selected,
          isNot(Colors.transparent),
          reason: 'the selected row must carry its own fill',
        );

        final ratio = _contrastRatio(selected, tokens.elevated);
        // A 1.0 ratio means the fill is invisible against the popup.
        expect(
          ratio,
          greaterThanOrEqualTo(1.12),
          reason:
              '$label selected row fill must be visibly distinct from the '
              'popup surface (elevated), got ratio ${ratio.toStringAsFixed(3)}',
        );
      });
    }
  });

  group('ComposerMentionPopup file search error and empty states', () {
    testWidgets(
      'renders compact inline error row with alert semantics and retry callback instead of empty text',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        var retried = false;

        await tester.pumpWidget(
          wrap(
            ComposerMentionPopup(
              conn: const HubConnectionState(),
              gov: gov,
              candidates: const [],
              query: 'file:hub',
              selectedIndex: 0,
              searchingFiles: false,
              fileSearchError: '请求超时，Hub 暂未响应，请稍后重试',
              onRetryFileSearch: () => retried = true,
              scrollController: controller,
              itemKeyFor: (suffix) => GlobalKey(debugLabel: 'mention:$suffix'),
              onSelect: (_) {},
            ),
            dark: false,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.mentionError')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsNothing,
        );
        expect(find.text('请求超时，Hub 暂未响应，请稍后重试'), findsOneWidget);

        final liveRegion = tester.widget<LiveStatusRegion>(
          find.descendant(
            of: find.byKey(const Key('shell.composer.mentionError')),
            matching: find.byType(LiveStatusRegion),
          ),
        );
        expect(liveRegion.kind, LiveStatusKind.alert);
        expect(liveRegion.label, '请求超时，Hub 暂未响应，请稍后重试');

        await tester.tap(
          find.byKey(const Key('shell.composer.mentionErrorRetry')),
        );
        await tester.pumpAndSettle();
        expect(retried, isTrue);
      },
    );

    testWidgets(
      'renders empty-results message when no error and no candidates',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);

        await tester.pumpWidget(
          wrap(
            ComposerMentionPopup(
              conn: const HubConnectionState(),
              gov: gov,
              candidates: const [],
              query: 'file:missing',
              selectedIndex: 0,
              searchingFiles: false,
              scrollController: controller,
              itemKeyFor: (suffix) => GlobalKey(debugLabel: 'mention:$suffix'),
              onSelect: (_) {},
            ),
            dark: false,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.mentionError')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      'renders error banner alongside matching candidates and wraps popup in TextFieldTapRegion',
      (tester) async {
        final controller = ScrollController();
        addTearDown(controller.dispose);
        const localProject = ProjectView(
          name: 'local-repo',
          kind: 'local',
          path: '/Users/alice/repo',
        );

        await tester.pumpWidget(
          wrap(
            ComposerMentionPopup(
              conn: const HubConnectionState(),
              gov: gov,
              candidates: [ComposerMentionItem.project(localProject)],
              query: '/Users/alice/',
              selectedIndex: 0,
              searchingFiles: false,
              fileSearchError: '权限不足：仅管理员可访问已注册项目目录之外的路径',
              onRetryFileSearch: () {},
              scrollController: controller,
              itemKeyFor: (suffix) => GlobalKey(debugLabel: 'mention:$suffix'),
              onSelect: (_) {},
            ),
            dark: false,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.ancestor(
            of: find.byKey(const Key('shell.composer.mentionPopup')),
            matching: find.byType(TextFieldTapRegion),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionError')),
          findsOneWidget,
        );
        expect(find.text('权限不足：仅管理员可访问已注册项目目录之外的路径'), findsOneWidget);
        expect(
          find.byKey(const Key('shell.composer.mentionOption.local-repo')),
          findsOneWidget,
        );
      },
    );
  });

  group('WorkbenchComposer @file: error handling and retry', () {
    testWidgets(
      'searchFiles failure shows inline error, retry re-runs same query, and browse CUSTOM_PATH_FORBIDDEN supports Esc and ignores stale failures',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        var searchAttempts = 0;
        final staleBrowse = Completer<FsListingView>();
        final fake = _AsyncComposerMentionTransport(
          onSearchFilesAsync: (project, path, query, limit) async {
            searchAttempts += 1;
            if (searchAttempts == 1) {
              throw const SuperAgentApiException(408, 'timed out');
            }
            return const [
              FileSearchMatchView(
                name: 'hub.ts',
                relativePath: 'src/hub.ts',
                path: '/Users/alice/repo/src/hub.ts',
                project: 'api-core',
                sizeBytes: 1024,
              ),
            ];
          },
          onListFsEntriesAsync: (path, showHidden) {
            if (path == '/stale') {
              return staleBrowse.future;
            }
            if (path == '/forbidden') {
              return Future<FsListingView>.error(
                const SuperAgentApiException(403, 'forbidden', {
                  'code': 'CUSTOM_PATH_FORBIDDEN',
                }),
              );
            }
            return Future.value(
              const FsListingView(
                path: '/allowed',
                home: '/Users/alice',
                parent: '/',
                entries: [
                  FsEntryView(
                    name: 'readme.md',
                    path: '/allowed/readme.md',
                    kind: 'file',
                  ),
                ],
              ),
            );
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

        final composerField = find.byKey(const Key('shell.composerField'));
        expect(composerField, findsOneWidget);

        // 1. searchFiles fails -> shows inline error instead of empty message.
        await tester.enterText(composerField, '@file:hub');
        await tester.pumpAndSettle();

        expect(searchAttempts, 1);
        expect(
          find.byKey(const Key('shell.composer.mentionError')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsNothing,
        );
        expect(find.text('请求超时，Hub 暂未响应，请稍后重试'), findsOneWidget);

        // Clicking retry executes a new searchFiles request for the exact same query.
        await tester.tap(
          find.byKey(const Key('shell.composer.mentionErrorRetry')),
        );
        await tester.pumpAndSettle();

        expect(searchAttempts, 2);
        expect(
          find.byKey(const Key('shell.composer.mentionError')),
          findsNothing,
        );
        expect(find.text('src/hub.ts'), findsOneWidget);

        // 2. listFsEntries CUSTOM_PATH_FORBIDDEN shows localized permission message and Esc dismisses.
        await tester.enterText(composerField, '@file:/forbidden/');
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.mentionError')),
          findsOneWidget,
        );
        expect(find.text('权限不足：仅管理员可访问已注册项目目录之外的路径'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsNothing,
        );

        // 3. Stale failed async response is ignored after user types a newer path.
        await tester.enterText(composerField, '@file:/stale/');
        await tester.pump();
        await tester.enterText(composerField, '@file:/allowed/');
        await tester.pumpAndSettle();
        expect(find.text('readme.md'), findsOneWidget);

        staleBrowse.completeError(
          const SuperAgentApiException(503, 'network error: stale failure'),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.mentionError')),
          findsNothing,
        );
        expect(find.text('readme.md'), findsOneWidget);
      },
    );

    testWidgets(
      'path prefix matching local project location still displays file browse error banner',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _AsyncComposerMentionTransport(
          initialProjects: const [
            ProjectView(
              name: 'alice-repo',
              kind: 'local',
              path: '/Users/alice/repo',
            ),
          ],
          onSearchFilesAsync: (project, path, query, limit) =>
              Future<List<FileSearchMatchView>>.error(
                const SuperAgentApiException(403, 'forbidden', {
                  'code': 'CUSTOM_PATH_FORBIDDEN',
                }),
              ),
          onListFsEntriesAsync: (path, showHidden) =>
              Future<FsListingView>.error(
                const SuperAgentApiException(403, 'forbidden', {
                  'code': 'CUSTOM_PATH_FORBIDDEN',
                }),
              ),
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

        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(composerField, '@Users/alice/');
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.mentionOption.alice-repo')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionError')),
          findsOneWidget,
        );
        expect(find.text('权限不足：仅管理员可访问已注册项目目录之外的路径'), findsOneWidget);
      },
    );

    testWidgets(
      'clicking retry while disconnected shows explicit disconnected error instead of empty state',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _AsyncComposerMentionTransport(
          onSearchFilesAsync: (project, path, query, limit) async {
            throw const SuperAgentApiException(408, 'timed out');
          },
          onListFsEntriesAsync: (path, showHidden) async => const FsListingView(
            path: '/',
            home: '/Users/alice',
            parent: null,
            entries: [],
          ),
        );

        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final composerController = WorkbenchComposerController();
        addTearDown(() async {
          composerController.dispose();
          await mainSessionBloc.close();
          await detailBloc.close();
          await boardCubit.close();
          await connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: mainSessionBloc),
            ],
            child: BlocBuilder<ConnectionBloc, HubConnectionState>(
              builder: (context, connState) => wrap(
                WorkbenchComposer(
                  controller: composerController,
                  conn: connState,
                  gov: gov,
                  board: const TicketBoardState(),
                  detail: const TicketDetailState(),
                  session: const MainSessionState(),
                  onJumpToMessage: (_) {},
                  onMessageSent: () {},
                ),
                dark: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(composerField, '@file:hub');
        await tester.pumpAndSettle();
        expect(find.text('请求超时，Hub 暂未响应，请稍后重试'), findsOneWidget);

        // Disconnect and click retry: must show explicit disconnected error, not empty state.
        connBloc.add(const ConnectionDisconnected());
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.composer.mentionErrorRetry')),
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.mentionError')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsNothing,
        );
        expect(find.text('未连接到 Hub，请重新连接后再试'), findsOneWidget);
      },
    );
  });

  group('Unified slash autocomplete & session actions', () {
    const sampleSkills = [
      LocalSkillSummaryView(
        name: 'diff-audit',
        version: 'v1',
        bind: 'match',
        description: 'Audit diff for bugs, regressions, and test gaps',
        files: ['SKILL.md'],
      ),
      LocalSkillSummaryView(
        name: 'release-notes',
        version: 'v1',
        bind: 'always',
        description: 'Draft changelog entries from merged pull requests',
        files: ['SKILL.md'],
      ),
      LocalSkillSummaryView(
        name: 'local/tdd',
        version: 'v2',
        bind: 'match',
        description: 'Red-green-refactor workflow for auth tests',
        files: ['SKILL.md', 'refs/tips.md'],
      ),
    ];

    test('detectSlashCommandQuery generalizes leading /<query> tokens', () {
      final root = detectSlashCommandQuery('/', 1);
      expect(root, isNotNull);
      expect(root!.isSlash, isTrue);
      expect(root.query, '/');

      final partial = detectSlashCommandQuery('/rev', 4);
      expect(partial, isNotNull);
      expect(partial!.isSlash, isTrue);
      expect(partial.query, '/rev');

      final namespaced = detectSlashCommandQuery('/local/tdd', 10);
      expect(namespaced, isNotNull);
      expect(namespaced!.isSlash, isTrue);
      expect(namespaced.query, '/local/tdd');

      expect(detectSlashCommandQuery('/compact focus', 14), isNull);
      expect(detectSlashCommandQuery('hello /plan', 11), isNull);
      expect(findActiveProjectMention('@/etc/hosts', 11)!.isSlash, isFalse);
    });

    test('buildComposerMentionCandidates ranks and groups built-in commands and local skills', () {
      final all = buildComposerMentionCandidates(
        query: '/',
        projects: const [],
        roles: const [],
        files: const [],
        skills: sampleSkills,
        isSlashQuery: true,
      );
      expect(all.map((c) => c.tokenToInsert(allProjects: const [])).toList(), [
        '/plan',
        '/compact',
        '/rewind',
        '/branch',
        '/code-review',
        '/export',
        '/diff-audit',
        '/release-notes',
        '/local/tdd',
      ]);
      expect(all[0].kind, ComposerMentionKind.slashCommand);
      expect(all[3].kind, ComposerMentionKind.slashCommand);
      expect(all[4].kind, ComposerMentionKind.slashCommand);
      expect(all[5].kind, ComposerMentionKind.slashCommand);
      expect(all[6].kind, ComposerMentionKind.skill);

      // Prefix match ranks before name substring match before description match.
      final rankedSkills = buildSlashMentionCandidates('/re', [
        const LocalSkillSummaryView(
          name: 'audit-auth',
          version: 'v1',
          description: 'Review security regressions',
        ),
        const LocalSkillSummaryView(
          name: 'pr-review',
          version: 'v1',
          description: 'Audit diff',
        ),
        const LocalSkillSummaryView(
          name: 'release-notes',
          version: 'v1',
          description: 'Draft changelog',
        ),
      ]);
      expect(
        rankedSkills
            .map((c) => c.tokenToInsert(allProjects: const []))
            .toList(),
        [
          '/rewind',
          '/code-review',
          '/release-notes',
          '/pr-review',
          '/audit-auth',
        ],
      );
    });

    test('parseLeadingSlashInvocation, extractComposerContextMentions, removal, and skill expansion', () {
      final parsedCompact = parseLeadingSlashInvocation(
        '/compact focus on auth',
        skills: sampleSkills,
      );
      expect(parsedCompact, isNotNull);
      expect(parsedCompact!.builtinCommand, BuiltinSlashCommandId.compact);
      expect(parsedCompact.body, 'focus on auth');

      final parsedSkill = parseLeadingSlashInvocation(
        '/local/tdd write unit test',
        skills: sampleSkills,
      );
      expect(parsedSkill, isNotNull);
      expect(parsedSkill!.isSkill, isTrue);
      expect(parsedSkill.name, 'local/tdd');
      expect(parsedSkill.body, 'write unit test');

      final ctx = extractComposerContextMentions(
        text: '/diff-audit check middleware',
        projects: const [],
        roles: const [],
        skills: sampleSkills,
      );
      expect(ctx.slashCommand, isNull);
      expect(ctx.skills, ['diff-audit']);
      expect(
        removeMentionTokenFromText(
          '/diff-audit check middleware',
          kind: ComposerMentionKind.skill,
          target: 'diff-audit',
        ),
        'check middleware',
      );
      expect(
        removeMentionTokenFromText(
          '/compact keep auth notes',
          kind: ComposerMentionKind.slashCommand,
          target: 'compact',
        ),
        'keep auth notes',
      );

      final expanded = formatExpandedSkillPrompt(
        skillName: 'code-review',
        skillContent: '---\nname: code-review\ndescription: Audit diff\n---\nCheck bugs and tests.',
        arguments: '@demo @Reviewer Inspect auth middleware',
      );
      expect(
        expanded,
        '@demo @Reviewer Inspect auth middleware\n\n---\n[Skill: code-review]\nCheck bugs and tests.',
      );

      final expandedNoArgs = formatExpandedSkillPrompt(
        skillName: 'code-review',
        skillContent: 'Check bugs and tests.',
        arguments: '',
      );
      expect(
        expandedNoArgs,
        '/code-review\n\n---\n[Skill: code-review]\nCheck bugs and tests.',
      );

      // Local skill shadowing an active built-in is excluded from popup candidates,
      // but becomes visible and invokable when that built-in is disallowed.
      const shadowedSkills = [
        LocalSkillSummaryView(
          name: 'plan',
          version: 'v1',
          description: 'Custom plan skill',
        ),
        LocalSkillSummaryView(
          name: 'code-review',
          version: 'v1',
          description: 'Audit diff',
        ),
      ];
      final mainCandidates = buildSlashMentionCandidates(
        '/',
        shadowedSkills,
        allowedBuiltinCommands: const {BuiltinSlashCommandId.plan},
      );
      expect(
        mainCandidates
            .where((c) => c.kind == ComposerMentionKind.skill)
            .map((c) => c.skill!.name),
        ['code-review'],
      );
      final planTabCandidates = buildSlashMentionCandidates(
        '/',
        shadowedSkills,
        allowedBuiltinCommands: const {},
      );
      expect(
        planTabCandidates
            .where((c) => c.kind == ComposerMentionKind.skill)
            .map((c) => c.skill!.name),
        ['plan', 'code-review'],
      );
      final parsedPlanSkill = parseLeadingSlashInvocation(
        '/plan review steps',
        skills: shadowedSkills,
        allowedBuiltinCommands: const {},
      );
      expect(parsedPlanSkill?.isSkill, isTrue);
      expect(parsedPlanSkill?.name, 'plan');
    });

    testWidgets(
      'typing /, filtering /rev, selecting skill chip, and empty slash hint',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = _SlashComposerTransport(initialSkills: sampleSkills);
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final composerController = WorkbenchComposerController();
        addTearDown(() {
          composerController.dispose();
          mainSessionBloc.close();
          detailBloc.close();
          boardCubit.close();
          govBloc.close();
          connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: mainSessionBloc),
            ],
            child: BlocBuilder<ConnectionBloc, HubConnectionState>(
              builder: (context, connState) => wrap(
                WorkbenchComposer(
                  controller: composerController,
                  conn: connState,
                  gov: const GovernanceState(skills: sampleSkills),
                  board: const TicketBoardState(),
                  detail: const TicketDetailState(),
                  session: const MainSessionState(),
                  onJumpToMessage: (_) {},
                  onMessageSent: () {},
                ),
                dark: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(composerField, '/');
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.plan')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.compact')),
          findsOneWidget,
        );
        // No active ticket on Main Session -> /rewind is hidden.
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.rewind')),
          findsNothing,
        );
        expect(
          find.byKey(
            const Key('shell.composer.mentionOption.slash.code-review'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('shell.composer.mentionOption.skill.diff-audit'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('shell.composer.mentionOption.skill.release-notes'),
          ),
          findsOneWidget,
        );
        expect(find.text('内置命令'), findsOneWidget);
        expect(find.text('本地技能'), findsOneWidget);

        // Filter by /aud -> narrows to /diff-audit.
        await tester.enterText(composerField, '/aud');
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const Key('shell.composer.mentionOption.skill.diff-audit'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.plan')),
          findsNothing,
        );

        // Selecting candidate inserts /diff-audit and renders removable skill chip.
        await tester.tap(
          find.byKey(
            const Key('shell.composer.mentionOption.skill.diff-audit'),
          ),
        );
        await tester.pumpAndSettle();
        expect(composerController.textController.text, '/diff-audit ');
        expect(
          find.byKey(const Key('shell.composer.chip.skill.diff-audit')),
          findsOneWidget,
        );

        // Unmatched prefix shows subtle empty hint without blocking typing.
        await tester.enterText(composerField, '/does-not-exist');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionEmpty')),
          findsOneWidget,
        );
        expect(find.text('未找到匹配的命令或技能，可继续输入或按 Esc 关闭'), findsOneWidget);
      },
    );

    testWidgets(
      '/compact routes to main-session/compact with feedback and admin error handling',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = _SlashComposerTransport(initialSkills: sampleSkills);
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final composerController = WorkbenchComposerController();
        addTearDown(() {
          composerController.dispose();
          mainSessionBloc.close();
          detailBloc.close();
          boardCubit.close();
          govBloc.close();
          connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: mainSessionBloc),
            ],
            child: BlocBuilder<ConnectionBloc, HubConnectionState>(
              builder: (context, connState) => wrap(
                WorkbenchComposer(
                  controller: composerController,
                  conn: connState,
                  gov: const GovernanceState(skills: sampleSkills),
                  board: const TicketBoardState(),
                  detail: const TicketDetailState(),
                  session: const MainSessionState(),
                  onJumpToMessage: (_) {},
                  onMessageSent: () {},
                ),
                dark: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        // Open a ticket whose Context tab is on 'ticket' — /compact must NOT
        // hijack it to 'main'.
        detailBloc.add(const TicketPanelOpened('T-ctx1'));
        await tester.pumpAndSettle();
        expect(detailBloc.state.contextTarget, 'ticket');
        fake.calls.clear();

        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(composerField, '/compact keep auth decisions');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.chip.slash.compact')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(fake.compactInstructions, ['keep auth decisions']);
        expect(fake.calls.where((c) => c.startsWith('instruct:')), isEmpty);
        expect(detailBloc.state.contextTarget, 'ticket');
        // FakeTransport.compactMainSession internally calls fetchContext('main')
        // once; TicketDetailBloc must NOT issue a second redundant RPC.
        expect(fake.calls.where((c) => c == 'context:main').length, 1);
        expect(composerController.textController.text, isEmpty);
        expect(
          find.byKey(const Key('shell.composer.slashNotice')),
          findsOneWidget,
        );
        expect(find.textContaining('已压缩主会话上下文'), findsOneWidget);

        // Admin error preserves draft and shows clear inline notice.
        fake.compactError = const SuperAgentApiException(403, 'admin required');
        await tester.enterText(composerField, '/compact retry');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(composerController.textController.text, '/compact retry');
        expect(
          find.byKey(const Key('shell.composer.slashNotice')),
          findsOneWidget,
        );
        expect(find.textContaining('admin required'), findsOneWidget);
      },
    );

    testWidgets(
      '/rewind opens checkpoint dialog without args and requires confirmation with checkpointId + reloads open ticket',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = _SlashComposerTransport(initialSkills: sampleSkills);
        fake.currentTickets = const [
          TicketSummary(
            id: 'T-rw1',
            shortName: 'T-rw1',
            title: 'Auth refactor',
            phase: TicketPhase.idle,
          ),
        ];
        fake.checkpointsByTicket['T-rw1'] = const TicketCheckpointsSnapshot(
          ticketId: 'T-rw1',
          isGitWorkspace: true,
          hasUncommittedChanges: false,
          checkpoints: [
            TicketCheckpointView(
              id: 'cp_turn_1',
              ticketId: 'T-rw1',
              ref: 'refs/superagent/checkpoints/T-rw1/cp_turn_1',
              kind: 'turn',
              createdAt: 1700000000000,
            ),
          ],
        );
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final composerController = WorkbenchComposerController();
        addTearDown(() {
          composerController.dispose();
          mainSessionBloc.close();
          detailBloc.close();
          boardCubit.close();
          govBloc.close();
          connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: mainSessionBloc),
            ],
            child: BlocBuilder<ConnectionBloc, HubConnectionState>(
              builder: (context, connState) =>
                  BlocBuilder<TicketDetailBloc, TicketDetailState>(
                    builder: (context, detailState) => wrap(
                      WorkbenchComposer(
                        controller: composerController,
                        conn: connState,
                        gov: const GovernanceState(skills: sampleSkills),
                        board: const TicketBoardState(),
                        detail: detailState,
                        session: const MainSessionState(),
                        onJumpToMessage: (_) {},
                        onMessageSent: () {},
                      ),
                      dark: false,
                    ),
                  ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();
        detailBloc.add(const TicketPanelOpened('T-rw1'));
        await tester.pumpAndSettle();
        fake.calls.clear();

        // 1) /rewind without checkpointId opens the checkpoint rewind dialog
        // instead of immediately mutating the Git working tree.
        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(composerField, '/rewind');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('shell.rewindDialog')), findsOneWidget);
        expect(
          fake.calls.where((c) => c.startsWith('tickets/rewind:')),
          isEmpty,
        );

        // Dismiss the checkpoint dialog.
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.rewindDialog')), findsNothing);

        // 2) /rewind cp_turn_1 opens confirmation dialog; no RPC until confirmed.
        await tester.enterText(composerField, '/rewind cp_turn_1');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.rewindDialog.confirmRestore')),
          findsOneWidget,
        );
        expect(
          fake.calls.where((c) => c.startsWith('tickets/rewind:')),
          isEmpty,
        );

        // Confirming executes rewind and reloads open ticket details.
        await tester.tap(
          find.byKey(const Key('shell.rewindDialog.confirmRestore')),
        );
        await tester.pumpAndSettle();

        expect(fake.calls, contains('tickets/rewind:T-rw1:cp_turn_1'));
        expect(fake.calls, contains('messages:T-rw1'));
        expect(composerController.textController.text, isEmpty);
        expect(
          find.textContaining('已将工单 T-rw1 回退至检查点 cp_turn_1'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '/<skill-name> fetches SKILL.md, puts user prompt first, and restores raw command on send failure',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = _SlashComposerTransport(
          initialSkills: sampleSkills,
          initialSkillFiles: const {
            'diff-audit:SKILL.md': '---\nname: diff-audit\n---\nAudit diff for bugs and missing tests.',
          },
        );
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final composerController = WorkbenchComposerController();
        addTearDown(() {
          composerController.dispose();
          mainSessionBloc.close();
          detailBloc.close();
          boardCubit.close();
          govBloc.close();
          connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: mainSessionBloc),
            ],
            child: BlocBuilder<ConnectionBloc, HubConnectionState>(
              builder: (context, connState) =>
                  BlocBuilder<MainSessionBloc, MainSessionState>(
                    builder: (context, sessionState) => wrap(
                      WorkbenchComposer(
                        controller: composerController,
                        conn: connState,
                        gov: const GovernanceState(skills: sampleSkills),
                        board: const TicketBoardState(),
                        detail: const TicketDetailState(),
                        session: sessionState,
                        onJumpToMessage: (_) {},
                        onMessageSent: () {},
                      ),
                      dark: false,
                    ),
                  ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(
          composerField,
          '/diff-audit check auth middleware',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(fake.calls, contains('skills/file:diff-audit:SKILL.md'));
        expect(fake.dispatchedTexts, hasLength(1));
        expect(
          fake.dispatchedTexts.single,
          'check auth middleware\n\n---\n[Skill: diff-audit]\nAudit diff for bugs and missing tests.',
        );
        expect(composerController.textController.text, isEmpty);

        // On send failure, composer restores raw `/diff-audit ...` (not SKILL.md)
        // and rolls back the failed prompt from history.
        fake.instructError = const SuperAgentApiException(500, 'hub offline');
        await tester.enterText(composerField, '/diff-audit failed send');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(
          composerController.textController.text,
          '/diff-audit failed send',
        );
        expect(
          composerController.promptHistoryFor(
            composerController.currentSessionId,
          ),
          isNot(contains('/diff-audit failed send')),
        );
        expect(
          composerController.promptHistoryFor(
            composerController.currentSessionId,
          ),
          contains('/diff-audit check auth middleware'),
        );
      },
    );

    testWidgets(
      'PlanConversationTab receives GovernanceState.skills via CenterStagePane and scopes out built-in slash commands',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        const plan = PlanDetailView(
          id: 51,
          slug: 'skills-plan',
          title: 'Skills Plan',
          summary: 'Plan conversation skills propagation',
          bodyMarkdown: '# Plan',
          status: PlanStatus.executing,
          project: 'demo',
          authorRole: 'coder',
          version: 1,
          stepCount: 1,
          expandedStepCount: 1,
          completedTaskCount: 0,
          totalTaskCount: 1,
          steps: [],
        );
        final fake = _SlashComposerTransport(initialSkills: sampleSkills);
        fake.currentPlans = [plan];
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        addTearDown(connBloc.close);

        tester.view.physicalSize = const Size(1280, 820);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await connBloc.stream.firstWhere((s) => s.isConnected);

        await tester.pumpWidget(SuperAgentGuiApp(connectionBloc: connBloc));
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.sidebar.plan.skills-plan')),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('plans.detail.conversation.composer')),
          findsOneWidget,
        );

        final planComposerField = find.descendant(
          of: find.byKey(const Key('plans.detail.conversation.composer')),
          matching: find.byKey(const Key('shell.composerField')),
        );
        await tester.enterText(planComposerField, '/');
        await tester.pumpAndSettle();

        // Local skills propagated through NavSection.work govSlice -> BoardStage -> PlanConversationTab.
        expect(
          find.byKey(
            const Key('shell.composer.mentionOption.skill.diff-audit'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('shell.composer.mentionOption.slash.code-review'),
          ),
          findsOneWidget,
        );
        // Main-session-only and ticket-only built-ins are NOT advertised in PlanConversationTab.
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.plan')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.compact')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.rewind')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'per-surface and admin gating hides /compact for non-admins and scopes ticket composer to /rewind',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = _SlashComposerTransport(
          initialSkills: sampleSkills,
          user: const HubUser(login: 'bob', admin: false),
        );
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final composerController = WorkbenchComposerController();
        addTearDown(() {
          composerController.dispose();
          mainSessionBloc.close();
          detailBloc.close();
          boardCubit.close();
          govBloc.close();
          connBloc.close();
        });

        var useTicketSurface = false;
        late StateSetter setHostState;

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: mainSessionBloc),
            ],
            child: StatefulBuilder(
              builder: (context, setState) {
                setHostState = setState;
                return BlocBuilder<ConnectionBloc, HubConnectionState>(
                  builder: (context, connState) => wrap(
                    WorkbenchComposer(
                      controller: composerController,
                      conn: connState,
                      gov: const GovernanceState(skills: sampleSkills),
                      board: const TicketBoardState(),
                      detail: useTicketSurface
                          ? const TicketDetailState(
                              openTicketId: 'T-9',
                              ticket: TicketSummary(
                                id: 'T-9',
                                shortName: 'T-9',
                                title: 'Ticket',
                                phase: TicketPhase.idle,
                              ),
                            )
                          : const TicketDetailState(),
                      session: const MainSessionState(),
                      onSubmitOverride: useTicketSurface
                          ? ({
                              required text,
                              draftText,
                              required images,
                              required replyTarget,
                            }) => true
                          : null,
                      onJumpToMessage: (_) {},
                      onMessageSent: () {},
                    ),
                    dark: false,
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-bob',
          ),
        );
        await tester.pumpAndSettle();

        // Non-admin Main Session: /plan visible, /compact & /rewind hidden.
        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(composerField, '/');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.plan')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.compact')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.rewind')),
          findsNothing,
        );

        // Ticket surface: /rewind visible, /plan & /compact hidden.
        setHostState(() => useTicketSurface = true);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.rewind')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.plan')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.compact')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'leading Unix path suppresses empty slash popup and allows ArrowUp history recall; CJK IME Enter does not commit selection',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = _SlashComposerTransport(initialSkills: sampleSkills);
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final composerController = WorkbenchComposerController();
        composerController.recordSentPrompt('previous prompt');
        addTearDown(() {
          composerController.dispose();
          mainSessionBloc.close();
          detailBloc.close();
          boardCubit.close();
          govBloc.close();
          connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: mainSessionBloc),
            ],
            child: BlocBuilder<ConnectionBloc, HubConnectionState>(
              builder: (context, connState) => wrap(
                WorkbenchComposer(
                  controller: composerController,
                  conn: connState,
                  gov: const GovernanceState(skills: sampleSkills),
                  board: const TicketBoardState(),
                  detail: const TicketDetailState(),
                  session: const MainSessionState(),
                  onJumpToMessage: (_) {},
                  onMessageSent: () {},
                ),
                dark: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.tap(composerField);
        await tester.pumpAndSettle();

        // 1) Leading Unix path does not open empty slash popup and allows ArrowUp history.
        await tester.enterText(composerField, '/Users/foo/bar.ts');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionPopup')),
          findsNothing,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(composerController.textController.text, 'previous prompt');

        // 2) CJK IME active composing range: Enter must NOT commit slash candidate.
        composerController.textController.value = const TextEditingValue(
          text: '/pl',
          selection: TextSelection.collapsed(offset: 3),
          composing: TextRange(start: 1, end: 3),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.plan')),
          findsOneWidget,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pumpAndSettle();
        expect(composerController.textController.text, '/pl');
      },
    );

    test('TicketDetailBloc.rewindTicketNow guards concurrent rewinds and tracks rewinding state', () async {
      final rewindGate = Completer<void>();
      final fake = _SlashComposerTransport(
        onRewindDelay: () => rewindGate.future,
      );
      fake.currentTickets = const [
        TicketSummary(
          id: 'T-conc',
          shortName: 'T-conc',
          title: 'Concurrency test',
          phase: TicketPhase.idle,
        ),
      ];
      fake.checkpointsByTicket['T-conc'] = const TicketCheckpointsSnapshot(
        ticketId: 'T-conc',
        isGitWorkspace: true,
        hasUncommittedChanges: false,
        checkpoints: [
          TicketCheckpointView(
            id: 'cp_1',
            ticketId: 'T-conc',
            ref: 'refs/superagent/checkpoints/T-conc/cp_1',
            kind: 'turn',
            createdAt: 1700000000000,
          ),
        ],
      );
      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final boardCubit = TicketBoardCubit(connection: connBloc);
      final detailBloc = TicketDetailBloc(
        connection: connBloc,
        board: boardCubit,
      );
      addTearDown(() {
        detailBloc.close();
        boardCubit.close();
        connBloc.close();
      });

      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await connBloc.stream.firstWhere((s) => s.isConnected);
      detailBloc.add(const TicketPanelOpened('T-conc'));
      await detailBloc.stream.firstWhere((s) => s.openTicketId == 'T-conc');

      final firstRewind = detailBloc.rewindTicketNow(
        ticketId: 'T-conc',
        checkpointId: 'cp_1',
      );
      await detailBloc.stream.firstWhere((s) => s.rewinding);

      await expectLater(
        detailBloc.rewindTicketNow(ticketId: 'T-conc', checkpointId: 'cp_2'),
        throwsA(
          isA<SuperAgentApiException>().having((e) => e.status, 'status', 409),
        ),
      );
      expect(fake.rewindAttempts, 1);

      rewindGate.complete();
      await firstRewind;
      expect(detailBloc.state.rewinding, isFalse);
      expect(
        fake.calls.where((c) => c.startsWith('tickets/rewind:')).length,
        1,
      );
    });

    testWidgets(
      'in-flight slash action does not freeze a newly switched session',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final compactGate = Completer<void>();
        final fake = _SlashComposerTransport(
          initialSkills: sampleSkills,
          onCompactDelay: () => compactGate.future,
        );
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final mainSessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final composerController = WorkbenchComposerController();
        addTearDown(() {
          composerController.dispose();
          mainSessionBloc.close();
          detailBloc.close();
          boardCubit.close();
          govBloc.close();
          connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: mainSessionBloc),
            ],
            child: BlocBuilder<ConnectionBloc, HubConnectionState>(
              builder: (context, connState) => wrap(
                WorkbenchComposer(
                  controller: composerController,
                  conn: connState,
                  gov: const GovernanceState(skills: sampleSkills),
                  board: const TicketBoardState(),
                  detail: const TicketDetailState(),
                  session: const MainSessionState(),
                  onJumpToMessage: (_) {},
                  onMessageSent: () {},
                ),
                dark: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        // Start /compact on session A.
        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(composerField, '/compact');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pump();

        // Switch to session B while /compact is still in flight — session B
        // must be immediately interactive and able to send messages.
        composerController.switchSession('session-b');
        await tester.pumpAndSettle();
        await tester.enterText(composerField, 'hello from session b');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(fake.dispatchedTexts, ['hello from session b']);

        compactGate.complete();
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      '/rewind ignores replyTarget when openTicketId is null or a different ticket and does not hang dialog',
      (tester) async {
        const otherTicket = TicketSummary(
          id: 'T-other',
          shortName: 'T-other',
          title: 'Other Ticket',
          phase: TicketPhase.idle,
        );
        const replyTicket = TicketSummary(
          id: 'T-reply',
          shortName: 'T-reply',
          title: 'Replied Ticket',
          phase: TicketPhase.idle,
        );
        final fake =
            _SlashComposerTransport(
                user: const HubUser(login: 'alice', admin: true),
              )
              ..currentTickets = [otherTicket, replyTicket]
              ..checkpointsByTicket['T-other'] =
                  const TicketCheckpointsSnapshot(
                    ticketId: 'T-other',
                    isGitWorkspace: true,
                    hasUncommittedChanges: false,
                    checkpoints: [
                      TicketCheckpointView(
                        id: 'cp-other-1',
                        ticketId: 'T-other',
                        kind: 'pre_turn',
                        ref: 'refs/superagent/checkpoints/T-other/cp-other-1',
                        createdAt: 100,
                      ),
                    ],
                  );
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final sessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final composerController = WorkbenchComposerController();
        addTearDown(() {
          composerController.dispose();
          sessionBloc.close();
          detailBloc.close();
          boardCubit.close();
          govBloc.close();
          connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: boardCubit),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: sessionBloc),
            ],
            child: BlocBuilder<ConnectionBloc, HubConnectionState>(
              builder: (context, connState) {
                return wrap(
                  WorkbenchComposer(
                    controller: composerController,
                    conn: connState,
                    gov: const GovernanceState(),
                    board: TicketBoardState(
                      tickets: [otherTicket, replyTicket],
                    ),
                    detail: const TicketDetailState(),
                    session: const MainSessionState(),
                    onJumpToMessage: (_) {},
                    onMessageSent: () {},
                  ),
                  dark: false,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        // Even with a replyTarget pointing to T-reply (while openTicketId is
        // null), Main Session must not advertise /rewind or hang a rewind dialog.
        composerController.selectReplyTarget(
          const ComposerReplyTarget(
            conversationId: 77,
            author: 'coder',
            preview: 'Finished step',
            ticketId: 'T-reply',
            defaultFork: false,
            isFork: false,
          ),
        );
        await tester.pumpAndSettle();

        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(composerField, '/');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.rewind')),
          findsNothing,
        );

        // Directly typing /rewind + Enter must show an inline notice rather
        // than opening a stuck dialog or posting literal "/rewind" to the LLM.
        await tester.enterText(composerField, '/rewind');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.slashNotice')),
          findsOneWidget,
        );
        expect(find.text('正在加载检查点…'), findsNothing);
        expect(fake.dispatchedTexts, isEmpty);
        expect(fake.rewindAttempts, 0);

        // Now open T-other in TicketDetailBloc while Main Session still replies
        // to T-reply: /rewind in Main Session must still be rejected without
        // touching T-other's checkpoints.
        detailBloc.add(const TicketPanelOpened('T-other'));
        await tester.pumpAndSettle();
        await tester.enterText(composerField, '/rewind cp-reply-1');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.slashNotice')),
          findsOneWidget,
        );
        expect(fake.dispatchedTexts, isEmpty);
        expect(fake.rewindAttempts, 0);
        expect(detailBloc.state.openTicketId, 'T-other');
      },
    );

    testWidgets(
      'PlanConversationTab replying to a step-ticket bubble does not expose or run /rewind',
      (tester) async {
        const stepTicket = TicketSummary(
          id: 'T-step-1',
          shortName: 'T-step-1',
          title: 'Step Ticket',
          phase: TicketPhase.idle,
        );
        final fake = _SlashComposerTransport(
          user: const HubUser(login: 'alice', admin: true),
        )..currentTickets = [stepTicket];
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final plansBloc = PlansBloc(connection: connBloc);
        final composerController = WorkbenchComposerController();
        addTearDown(() {
          composerController.dispose();
          plansBloc.close();
          detailBloc.close();
          boardCubit.close();
          govBloc.close();
          connBloc.close();
        });

        const plan = PlanDetailView(
          id: 42,
          slug: 'auth-plan',
          title: 'Auth Plan',
          status: PlanStatus.drafting,
          project: 'app',
          stepCount: 1,
          createdAt: 1,
          updatedAt: 1,
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: boardCubit),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: plansBloc),
            ],
            child: WorkbenchComposerScope(
              controller: composerController,
              child: wrap(
                const PlanConversationTab(
                  plan: plan,
                  items: [],
                  loading: false,
                  sending: false,
                  gov: GovernanceState(),
                ),
                dark: false,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        // Simulate replying to a step-ticket bubble inside PlanConversationTab.
        composerController.switchSession('plan:${plan.id}');
        composerController.selectReplyTarget(
          const ComposerReplyTarget(
            conversationId: 88,
            author: 'coder',
            preview: 'Step output',
            ticketId: 'T-step-1',
            defaultFork: false,
            isFork: false,
          ),
        );
        await tester.pumpAndSettle();

        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(composerField, '/');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.rewind')),
          findsNothing,
        );

        await tester.enterText(composerField, '/rewind');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.slashNotice')),
          findsOneWidget,
        );
        expect(find.text('正在加载检查点…'), findsNothing);
        expect(fake.rewindAttempts, 0);
      },
    );

    testWidgets(
      '_selectComposerMention and _removeContextMention respect allowedBuiltinCommands for shadowed local skills',
      (tester) async {
        const skills = [
          LocalSkillSummaryView(
            name: 'compact',
            version: '1.0.0',
            description: 'Custom local compact helper',
            files: ['SKILL.md'],
          ),
        ];
        const projects = [
          ProjectView(
            id: 'p-app',
            name: 'app',
            kind: 'local',
            path: '/tmp/app',
          ),
        ];
        final fake = _SlashComposerTransport(
          initialSkills: skills,
          user: const HubUser(login: 'bob', admin: false),
        );
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final sessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final composerController = WorkbenchComposerController();
        addTearDown(() {
          composerController.dispose();
          sessionBloc.close();
          detailBloc.close();
          boardCubit.close();
          govBloc.close();
          connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: boardCubit),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: sessionBloc),
            ],
            child: BlocBuilder<ConnectionBloc, HubConnectionState>(
              builder: (context, connState) {
                return wrap(
                  WorkbenchComposer(
                    controller: composerController,
                    conn: connState,
                    gov: const GovernanceState(
                      projects: projects,
                      skills: skills,
                    ),
                    board: const TicketBoardState(),
                    detail: const TicketDetailState(),
                    session: const MainSessionState(),
                    onJumpToMessage: (_) {},
                    onMessageSent: () {},
                  ),
                  dark: false,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-bob',
          ),
        );
        await tester.pumpAndSettle();

        // Non-admin user selects local skill `/compact` from popup: must render
        // the skill chip, NOT the built-in `/compact` chip.
        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(composerField, '/com');
        await tester.pumpAndSettle();
        final skillOption = find.byKey(
          const Key('shell.composer.mentionOption.skill.compact'),
        );
        expect(skillOption, findsOneWidget);
        await tester.tap(skillOption);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.chip.skill.compact')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.chip.slash.compact')),
          findsNothing,
        );

        // Append `@app` and remove its chip via `_removeContextMention`:
        // `/compact` must remain a skill chip, not flip into a built-in chip.
        await tester.enterText(composerField, '/compact @app check');
        await tester.pumpAndSettle();
        final removeAppChip = find.descendant(
          of: find.byKey(const Key('shell.composer.chip.project.app')),
          matching: find.byType(GestureDetector),
        );
        await tester.tap(removeAppChip.first);
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.chip.skill.compact')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.chip.slash.compact')),
          findsNothing,
        );
      },
    );

    testWidgets(
      'directly typing disallowed built-in commands shows inline notice and never sends literal slash text to LLM',
      (tester) async {
        final fake = _SlashComposerTransport(
          user: const HubUser(login: 'bob', admin: false),
        );
        final connBloc = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final govBloc = GovernanceBloc(connection: connBloc);
        final boardCubit = TicketBoardCubit(connection: connBloc);
        final detailBloc = TicketDetailBloc(
          connection: connBloc,
          board: boardCubit,
        );
        final sessionBloc = MainSessionBloc(
          connection: connBloc,
          board: boardCubit,
          detail: detailBloc,
        );
        final composerController = WorkbenchComposerController();
        var overrideCalls = 0;
        var useOverrideSurface = false;
        late StateSetter rebuildHost;
        addTearDown(() {
          composerController.dispose();
          sessionBloc.close();
          detailBloc.close();
          boardCubit.close();
          govBloc.close();
          connBloc.close();
        });

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: govBloc),
              BlocProvider.value(value: boardCubit),
              BlocProvider.value(value: detailBloc),
              BlocProvider.value(value: sessionBloc),
            ],
            child: StatefulBuilder(
              builder: (context, setState) {
                rebuildHost = setState;
                return BlocBuilder<ConnectionBloc, HubConnectionState>(
                  builder: (context, connState) {
                    return wrap(
                      WorkbenchComposer(
                        controller: composerController,
                        conn: connState,
                        gov: const GovernanceState(),
                        board: const TicketBoardState(),
                        detail: const TicketDetailState(),
                        session: const MainSessionState(),
                        onSubmitOverride: useOverrideSurface
                            ? ({
                                required text,
                                draftText,
                                required images,
                                required replyTarget,
                              }) {
                                overrideCalls++;
                                return true;
                              }
                            : null,
                        onJumpToMessage: (_) {},
                        onMessageSent: () {},
                      ),
                      dark: false,
                    );
                  },
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        connBloc.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-bob',
          ),
        );
        await tester.pumpAndSettle();

        final composerField = find.byKey(const Key('shell.composerField'));
        final sendButton = find.byKey(const Key('shell.composerSendButton'));

        // 1. Non-admin Main Session typing `/compact`: intercepted, draft kept.
        await tester.enterText(composerField, '/compact focus auth');
        await tester.pumpAndSettle();
        await tester.tap(sendButton);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.slashNotice')),
          findsOneWidget,
        );
        expect(composerController.textController.text, '/compact focus auth');
        expect(fake.dispatchedTexts, isEmpty);
        expect(fake.compactInstructions, isEmpty);

        // 2. Main Session without open ticket typing `/rewind`: intercepted.
        await tester.enterText(composerField, '/rewind cp-1');
        await tester.pumpAndSettle();
        await tester.tap(sendButton);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.slashNotice')),
          findsOneWidget,
        );
        expect(composerController.textController.text, '/rewind cp-1');
        expect(fake.dispatchedTexts, isEmpty);
        expect(fake.rewindAttempts, 0);

        // 3. Restricted surface (`onSubmitOverride != null`) typing `/plan`:
        // intercepted without invoking `onSubmitOverride`.
        rebuildHost(() => useOverrideSurface = true);
        await tester.pumpAndSettle();
        await tester.enterText(composerField, '/plan refactor auth');
        await tester.pumpAndSettle();
        await tester.tap(sendButton);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.composer.slashNotice')),
          findsOneWidget,
        );
        expect(composerController.textController.text, '/plan refactor auth');
        expect(overrideCalls, 0);
        expect(fake.dispatchedTexts, isEmpty);
      },
    );

    test('PlanMessageSubmitted preserves raw draftText in FailedComposerDraft when skill-expanded send fails', () async {
      final fake = _FailingPlanMessageTransport();
      final connBloc = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
      );
      final plansBloc = PlansBloc(connection: connBloc);
      addTearDown(() {
        plansBloc.close();
        connBloc.close();
      });

      connBloc.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await connBloc.stream.firstWhere((s) => s.isConnected);

      plansBloc.add(
        const PlanMessageSubmitted(
          planId: 7,
          planSlug: 'auth-plan',
          text: 'audit middleware\n\n---\n[Skill: code-review]\nLong SKILL.md body...',
          draftText: '/code-review audit middleware',
        ),
      );
      final failedState = await plansBloc.stream.firstWhere(
        (s) => s.failedDraftFor(7) != null,
      );
      expect(
        failedState.failedDraftFor(7)?.text,
        '/code-review audit middleware',
      );
    });
  });
}

class _FailingPlanMessageTransport extends FakeTransport {
  @override
  Future<({int messageId, int planId, String sessionId})> sendPlanMessage({
    required Object planRef,
    required String text,
    String? requestId,
    int? replyToId,
    List<ImageAttachmentView> images = const [],
  }) async {
    throw const SuperAgentApiException(500, 'plan send failed');
  }
}

class _SlashComposerTransport extends FakeTransport {
  final List<String?> compactInstructions = [];
  final List<String> dispatchedTexts = [];
  int rewindAttempts = 0;
  Object? compactError;
  final Future<void> Function()? onRewindDelay;
  final Future<void> Function()? onCompactDelay;

  _SlashComposerTransport({
    List<LocalSkillSummaryView> initialSkills = const [],
    Map<String, String> initialSkillFiles = const {},
    super.user,
    this.onRewindDelay,
    this.onCompactDelay,
  }) {
    currentSkills = List<LocalSkillSummaryView>.from(initialSkills);
    skillFiles.addAll(initialSkillFiles);
  }

  @override
  Future<TicketRewindResult> rewindTicket({
    required String ticketId,
    String? checkpointId,
  }) async {
    rewindAttempts++;
    if (onRewindDelay != null) {
      await onRewindDelay!();
    }
    return super.rewindTicket(ticketId: ticketId, checkpointId: checkpointId);
  }

  @override
  Future<SessionContextView?> compactMainSession({String? instructions}) async {
    compactInstructions.add(instructions);
    if (onCompactDelay != null) {
      await onCompactDelay!();
    }
    if (compactError != null) throw compactError!;
    return super.compactMainSession(instructions: instructions);
  }

  @override
  Future<AskResult> instruct({
    required String text,
    required String requestId,
    String? scope,
    String? role,
    List<String>? dependsOn,
    String? startMode,
    int? replyToId,
    bool fork = false,
    String? to,
    List<ImageAttachmentView>? images,
    String? permissionMode,
    String? sandboxPolicy,
    String? effort,
  }) async {
    dispatchedTexts.add(text);
    if (instructError != null) throw instructError!;
    return super.instruct(
      text: text,
      requestId: requestId,
      scope: scope,
      role: role,
      dependsOn: dependsOn,
      startMode: startMode,
      replyToId: replyToId,
      fork: fork,
      to: to,
      images: images,
    );
  }
}

class _AsyncComposerMentionTransport extends FakeTransport {
  final Future<List<FileSearchMatchView>> Function(
    String? project,
    String? path,
    String? query,
    int limit,
  )
  onSearchFilesAsync;
  final Future<FsListingView> Function(String path, bool showHidden)
  onListFsEntriesAsync;

  _AsyncComposerMentionTransport({
    super.initialProjects,
    required this.onSearchFilesAsync,
    required this.onListFsEntriesAsync,
  });

  @override
  Future<List<FileSearchMatchView>> searchFiles({
    String? project,
    String? path,
    String? query,
    int limit = 20,
  }) => onSearchFilesAsync(project, path, query, limit);

  @override
  Future<FsListingView> listFsEntries({
    String? path,
    bool showHidden = false,
  }) => onListFsEntriesAsync(path ?? '', showHidden);
}
