import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/app/app.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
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
      home: FTheme(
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
        name: 'code-review',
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
        '/code-review',
        '/release-notes',
        '/local/tdd',
      ]);
      expect(all[0].kind, ComposerMentionKind.slashCommand);
      expect(all[3].kind, ComposerMentionKind.skill);

      // Prefix match ranks before name substring match before description match.
      final rankedSkills = buildSlashMentionCandidates('/re', [
        const LocalSkillSummaryView(
          name: 'audit-auth',
          version: 'v1',
          description: 'Review security regressions',
        ),
        const LocalSkillSummaryView(
          name: 'code-review',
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
        ['/rewind', '/release-notes', '/code-review', '/audit-auth'],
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
        text: '/code-review check middleware',
        projects: const [],
        roles: const [],
        skills: sampleSkills,
      );
      expect(ctx.slashCommand, isNull);
      expect(ctx.skills, ['code-review']);
      expect(
        removeMentionTokenFromText(
          '/code-review check middleware',
          kind: ComposerMentionKind.skill,
          target: 'code-review',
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
        arguments: 'Inspect auth middleware',
      );
      expect(
        expanded,
        '[Skill: code-review]\nCheck bugs and tests.\n\nInspect auth middleware',
      );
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
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.rewind')),
          findsOneWidget,
        );
        expect(
          find.byKey(
            const Key('shell.composer.mentionOption.skill.code-review'),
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

        // Filter by /rev -> narrows to /code-review.
        await tester.enterText(composerField, '/rev');
        await tester.pumpAndSettle();
        expect(
          find.byKey(
            const Key('shell.composer.mentionOption.skill.code-review'),
          ),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.composer.mentionOption.slash.plan')),
          findsNothing,
        );

        // Selecting candidate inserts /code-review and renders removable skill chip.
        await tester.tap(
          find.byKey(
            const Key('shell.composer.mentionOption.skill.code-review'),
          ),
        );
        await tester.pumpAndSettle();
        expect(composerController.textController.text, '/code-review ');
        expect(
          find.byKey(const Key('shell.composer.chip.skill.code-review')),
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
      '/rewind guards missing ticket context and calls tickets/rewind when active ticket is set',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = _SlashComposerTransport(initialSkills: sampleSkills);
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

        var currentDetail = const TicketDetailState();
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
                      detail: currentDetail,
                      session: const MainSessionState(),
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
            token: 'tok-alice',
          ),
        );
        await tester.pumpAndSettle();

        final composerField = find.byKey(const Key('shell.composerField'));
        await tester.enterText(composerField, '/rewind');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(
          fake.calls.where((c) => c.startsWith('tickets/rewind:')),
          isEmpty,
        );
        expect(fake.calls.where((c) => c.startsWith('ask:')), isEmpty);
        expect(find.textContaining('当前没有选中的活跃工单'), findsOneWidget);

        // Now provide an active ticket context and re-submit /rewind.
        setHostState(() {
          currentDetail = const TicketDetailState(
            openTicketId: 'T-rw1',
            ticket: TicketSummary(
              id: 'T-rw1',
              shortName: 'T-rw1',
              title: 'Auth refactor',
              phase: TicketPhase.idle,
            ),
          );
        });
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(fake.calls, contains('tickets/rewind:T-rw1:latest'));
        expect(composerController.textController.text, isEmpty);
        expect(
          find.textContaining('已将工单 T-rw1 回退至检查点 cp_turn_1'),
          findsOneWidget,
        );
      },
    );

    testWidgets(
      '/<skill-name> fetches SKILL.md via skills/file and dispatches expanded prompt',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final fake = _SlashComposerTransport(
          initialSkills: sampleSkills,
          initialSkillFiles: const {
            'code-review:SKILL.md': '---\nname: code-review\n---\nAudit diff for bugs and missing tests.',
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
        await tester.enterText(
          composerField,
          '/code-review check auth middleware',
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('shell.composerSendButton')));
        await tester.pumpAndSettle();

        expect(fake.calls, contains('skills/file:code-review:SKILL.md'));
        expect(fake.dispatchedTexts, hasLength(1));
        expect(
          fake.dispatchedTexts.single,
          '[Skill: code-review]\nAudit diff for bugs and missing tests.\n\ncheck auth middleware',
        );
        expect(composerController.textController.text, isEmpty);
      },
    );
  });
}

class _SlashComposerTransport extends FakeTransport {
  final List<String?> compactInstructions = [];
  final List<String> dispatchedTexts = [];
  Object? compactError;

  _SlashComposerTransport({
    List<LocalSkillSummaryView> initialSkills = const [],
    Map<String, String> initialSkillFiles = const {},
  }) {
    currentSkills = List<LocalSkillSummaryView>.from(initialSkills);
    skillFiles.addAll(initialSkillFiles);
  }

  @override
  Future<SessionContextView?> compactMainSession({String? instructions}) async {
    compactInstructions.add(instructions);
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
  }) {
    dispatchedTexts.add(text);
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
