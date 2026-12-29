import 'dart:convert';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/shell/ui/center/workbench_composer.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';

import 'support/fake_transport.dart';

// 1x1 transparent PNG.
final Uint8List _validPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

const _testGov = GovernanceState(
  roles: [
    RoleView(
      name: 'Reviewer',
      collaboration: 'review',
      prompt: 'Code review role',
      providerName: 'anthropic',
      providerKind: 'approved_saas',
      modelId: 'm1',
    ),
    RoleView(
      name: 'Developer',
      collaboration: 'solo',
      prompt: 'Dev role',
      providerName: 'anthropic',
      providerKind: 'approved_saas',
      modelId: 'm1',
    ),
  ],
);

Widget _wrapComposer(Widget child, {bool dark = false}) {
  final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
  return MaterialApp(
    theme: ThemeData(
      brightness: dark ? Brightness.dark : Brightness.light,
      extensions: [tokens],
    ),
    home: FTheme(
      data: dark ? systemCjkDarkDesktopTheme : systemCjkLightDesktopTheme,
      child: Scaffold(
        body: Center(child: SizedBox(width: 680, child: child)),
      ),
    ),
  );
}

Future<void> _focusComposer(WidgetTester tester) async {
  await tester.tap(find.byKey(const Key('shell.composerField')));
  await tester.pump();
}

void main() {
  group('WorkbenchComposerController prompt history', () {
    late WorkbenchComposerController controller;

    setUp(() {
      controller = WorkbenchComposerController();
    });

    tearDown(() {
      controller.dispose();
    });

    test(
      'records prompts per session, deduplicates consecutive, and bounds size',
      () {
        controller.recordSentPrompt('   ');
        expect(controller.promptHistoryFor('router'), isEmpty);

        controller.recordSentPrompt('first');
        controller.recordSentPrompt('first');
        controller.recordSentPrompt('second');
        controller.recordSentPrompt('first');
        expect(controller.promptHistoryFor('router'), [
          'first',
          'second',
          'first',
        ]);

        controller.switchSession('ticket-42');
        expect(controller.promptHistoryFor('ticket-42'), isEmpty);
        controller.recordSentPrompt('ticket prompt');
        expect(controller.promptHistoryFor('ticket-42'), ['ticket prompt']);
        expect(controller.promptHistoryFor('router'), [
          'first',
          'second',
          'first',
        ]);

        // Bound enforcement.
        controller.switchSession('bounded');
        for (
          var i = 0;
          i < WorkbenchComposerController.maxPromptHistory + 10;
          i++
        ) {
          controller.recordSentPrompt('prompt-$i');
        }
        final bounded = controller.promptHistoryFor('bounded');
        expect(bounded.length, WorkbenchComposerController.maxPromptHistory);
        expect(bounded.first, 'prompt-10');
        expect(
          bounded.last,
          'prompt-${WorkbenchComposerController.maxPromptHistory + 9}',
        );
      },
    );

    test(
      'cycles backward/forward while stashing and restoring unsent draft',
      () {
        controller.recordSentPrompt('older');
        controller.recordSentPrompt('newer');
        controller.textController.text = 'wip draft';

        expect(controller.recallPreviousPrompt(), isTrue);
        expect(controller.textController.text, 'newer');
        expect(controller.isNavigatingHistory, isTrue);

        expect(controller.recallPreviousPrompt(), isTrue);
        expect(controller.textController.text, 'older');

        // Already at oldest entry.
        expect(controller.recallPreviousPrompt(), isFalse);
        expect(controller.textController.text, 'older');

        expect(controller.recallNextPrompt(), isTrue);
        expect(controller.textController.text, 'newer');

        // Advancing past newest restores stashed draft.
        expect(controller.recallNextPrompt(), isTrue);
        expect(controller.textController.text, 'wip draft');
        expect(controller.isNavigatingHistory, isFalse);

        // Not navigating anymore.
        expect(controller.recallNextPrompt(), isFalse);
      },
    );

    test('switchSession resets active history navigation', () {
      controller.recordSentPrompt('p1');
      controller.textController.text = 'draft A';
      expect(controller.recallPreviousPrompt(), isTrue);
      expect(controller.isNavigatingHistory, isTrue);

      controller.switchSession('plan-1');
      expect(controller.isNavigatingHistory, isFalse);

      controller.switchSession('router');
      expect(controller.isNavigatingHistory, isFalse);
      // After reset, recallNextPrompt does not overwrite text.
      expect(controller.recallNextPrompt(), isFalse);
      expect(controller.textController.text, 'p1');
    });
  });

  group('WorkbenchComposer keyboard history & mention precedence', () {
    Future<
      ({
        WorkbenchComposerController controller,
        ConnectionBloc connBloc,
        MainSessionBloc mainSessionBloc,
        FakeTransport transport,
      })
    >
    mountComposer(
      WidgetTester tester, {
      String hubUrl = 'http://127.0.0.1:7788',
      WorkbenchComposerSubmit? onSubmitOverride,
      bool sendingOverride = false,
      GovernanceState gov = _testGov,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      final fake = FakeTransport();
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
      final controller = WorkbenchComposerController();
      addTearDown(() async {
        controller.dispose();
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
            BlocProvider.value(value: boardCubit),
          ],
          child: _wrapComposer(
            WorkbenchComposer(
              controller: controller,
              conn: HubConnectionState(
                phase: HubConnectionPhase.connected,
                hubUrl: hubUrl,
                token: 'tok-test',
              ),
              gov: gov,
              board: const TicketBoardState(),
              detail: const TicketDetailState(),
              session: const MainSessionState(),
              onJumpToMessage: (_) {},
              onMessageSent: () {},
              onSubmitOverride: onSubmitOverride,
              sendingOverride: sendingOverride,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return (
        controller: controller,
        connBloc: connBloc,
        mainSessionBloc: mainSessionBloc,
        transport: fake,
      );
    }

    testWidgets(
      'records sent prompts on override send and cycles history with Up/Down while preserving draft',
      (tester) async {
        final submitted = <String>[];
        final env = await mountComposer(
          tester,
          onSubmitOverride:
              ({required text, required images, required replyTarget}) {
                submitted.add(text);
                return true;
              },
        );

        await _focusComposer(tester);
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'first prompt',
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'second prompt',
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        expect(submitted, ['first prompt', 'second prompt']);
        expect(env.controller.promptHistoryFor('router'), [
          'first prompt',
          'second prompt',
        ]);

        // Type an unsent draft.
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'unsent work',
        );
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(env.controller.textController.text, 'second prompt');

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(env.controller.textController.text, 'first prompt');

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(env.controller.textController.text, 'second prompt');

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(env.controller.textController.text, 'unsent work');
      },
    );

    testWidgets('records sent prompts on default MainSessionBloc send path', (
      tester,
    ) async {
      final env = await mountComposer(tester);

      await _focusComposer(tester);
      await tester.enterText(
        find.byKey(const Key('shell.composerField')),
        'hello router',
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(env.controller.promptHistoryFor('router'), ['hello router']);
      expect(env.controller.textController.text, isEmpty);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(env.controller.textController.text, 'hello router');
    });

    testWidgets('manual edit resets history navigation', (tester) async {
      final env = await mountComposer(tester);
      env.controller.recordSentPrompt('old prompt');
      await _focusComposer(tester);

      await tester.enterText(
        find.byKey(const Key('shell.composerField')),
        'stashed draft',
      );
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(env.controller.textController.text, 'old prompt');
      expect(env.controller.isNavigatingHistory, isTrue);

      // Manually edit the recalled prompt.
      await tester.enterText(
        find.byKey(const Key('shell.composerField')),
        'old prompt edited',
      );
      await tester.pump();
      expect(env.controller.isNavigatingHistory, isFalse);

      // Pressing Down must NOT restore the old stashed draft.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(env.controller.textController.text, 'old prompt edited');
    });

    testWidgets('multiline cursor movement only recalls on first/last line', (
      tester,
    ) async {
      final env = await mountComposer(tester);
      env.controller.recordSentPrompt('previous prompt');
      await _focusComposer(tester);

      // Put cursor on second line of a 2-line draft.
      env.controller.textController.value = const TextEditingValue(
        text: 'line one\nline two',
        selection: TextSelection.collapsed(offset: 13),
      );
      await tester.pump();

      // Up on second line should NOT recall history.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(env.controller.textController.text, 'line one\nline two');
      expect(env.controller.isNavigatingHistory, isFalse);

      // Put cursor on first line -> Up recalls history.
      env.controller.textController.value = const TextEditingValue(
        text: 'line one\nline two',
        selection: TextSelection.collapsed(offset: 4),
      );
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(env.controller.textController.text, 'previous prompt');

      // Recall into multiline history entry, put cursor on line 1 -> Down
      // should NOT advance past history until cursor is on last line.
      env.controller.recordSentPrompt('multi 1\nmulti 2');
      env.controller.textController.value = const TextEditingValue(
        text: 'draft',
        selection: TextSelection.collapsed(offset: 5),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(env.controller.textController.text, 'multi 1\nmulti 2');

      // Move caret to first line (text unchanged, so still navigating history).
      env.controller.textController.value = const TextEditingValue(
        text: 'multi 1\nmulti 2',
        selection: TextSelection.collapsed(offset: 2),
      );
      await tester.pump();
      expect(env.controller.isNavigatingHistory, isTrue);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(env.controller.textController.text, 'multi 1\nmulti 2');

      // Move caret to last line -> Down restores draft.
      env.controller.textController.value = const TextEditingValue(
        text: 'multi 1\nmulti 2',
        selection: TextSelection.collapsed(offset: 12),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(env.controller.textController.text, 'draft');
    });

    testWidgets(
      'mention popup takes precedence over prompt history on Up/Down',
      (tester) async {
        final env = await mountComposer(tester);
        env.controller.recordSentPrompt('earlier prompt');
        await _focusComposer(tester);

        // Trigger @ mention popup.
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          '@',
        );
        await tester.pumpAndSettle();

        expect(
          find.byKey(const Key('shell.composer.mentionOption.role.Reviewer')),
          findsOneWidget,
        );

        // ArrowUp should cycle mention popup, NOT replace draft with history.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(env.controller.textController.text, '@');
        expect(env.controller.isNavigatingHistory, isFalse);
      },
    );

    testWidgets(
      'ignores Up/Down during Shift selection, non-collapsed selection, and IME composition',
      (tester) async {
        final env = await mountComposer(tester);
        env.controller.recordSentPrompt('saved prompt');
        await _focusComposer(tester);

        // 1. Shift+Up should be ignored.
        env.controller.textController.value = const TextEditingValue(
          text: 'hello',
          selection: TextSelection.collapsed(offset: 5),
        );
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(env.controller.textController.text, 'hello');

        // 2. Non-collapsed selection should be ignored.
        env.controller.textController.value = const TextEditingValue(
          text: 'hello',
          selection: TextSelection(baseOffset: 1, extentOffset: 4),
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(env.controller.textController.text, 'hello');

        // 3. Active IME composition should be ignored.
        env.controller.textController.value = const TextEditingValue(
          text: 'ni',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 0, end: 2),
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(env.controller.textController.text, 'ni');
      },
    );
  });

  group('WorkbenchComposer desktop DropTarget', () {
    Future<WorkbenchComposerController> mountDropComposer(
      WidgetTester tester, {
      String hubUrl = 'http://127.0.0.1:7788',
      bool sendingOverride = false,
    }) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = ConnectionStorage(prefs);
      final fake = FakeTransport();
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
      final controller = WorkbenchComposerController();
      addTearDown(() async {
        controller.dispose();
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
            BlocProvider.value(value: boardCubit),
          ],
          child: _wrapComposer(
            WorkbenchComposer(
              controller: controller,
              conn: HubConnectionState(
                phase: HubConnectionPhase.connected,
                hubUrl: hubUrl,
                token: 'tok-test',
              ),
              gov: _testGov,
              board: const TicketBoardState(),
              detail: const TicketDetailState(),
              session: const MainSessionState(),
              onJumpToMessage: (_) {},
              onMessageSent: () {},
              sendingOverride: sendingOverride,
            ),
          ),
        ),
      );
      if (sendingOverride) {
        await tester.pump();
      } else {
        await tester.pumpAndSettle();
      }
      return controller;
    }

    testWidgets('shows drop overlay on drag hover without shifting card size', (
      tester,
    ) async {
      await mountDropComposer(tester);

      final cardFinder = find.byKey(const Key('shell.composerCard'));
      final sizeBefore = tester.getSize(cardFinder);
      expect(find.byKey(const Key('shell.composerDropOverlay')), findsNothing);

      final dropTarget = tester.widget<DropTarget>(find.byType(DropTarget));
      expect(dropTarget.enable, isTrue);

      dropTarget.onDragEntered?.call(
        DropEventDetails(
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('shell.composerDropOverlay')),
        findsOneWidget,
      );
      expect(find.text('释放以添加图片或文件'), findsOneWidget);
      expect(tester.getSize(cardFinder), sizeBefore);

      dropTarget.onDragExited?.call(
        DropEventDetails(
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('shell.composerDropOverlay')), findsNothing);
    });

    testWidgets('ignores drag hover and drop while sending', (tester) async {
      final controller = await mountDropComposer(tester, sendingOverride: true);

      final dropTarget = tester.widget<DropTarget>(find.byType(DropTarget));
      expect(dropTarget.enable, isFalse);

      dropTarget.onDragEntered?.call(
        DropEventDetails(
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('shell.composerDropOverlay')), findsNothing);

      dropTarget.onDragDone?.call(
        DropDoneDetails(
          files: [
            DropItemFile.fromData(
              _validPngBytes,
              name: 'shot.png',
              mimeType: 'image/png',
            ),
          ],
          localPosition: Offset.zero,
          globalPosition: Offset.zero,
        ),
      );
      await tester.pump();
      expect(controller.stagedImages, isEmpty);
    });

    testWidgets(
      'drops images through stageComposerImages and surfaces limits',
      (tester) async {
        final controller = await mountDropComposer(tester);
        final dropTarget = tester.widget<DropTarget>(find.byType(DropTarget));

        // Drop a valid PNG image.
        dropTarget.onDragDone?.call(
          DropDoneDetails(
            files: [
              DropItemFile.fromData(
                _validPngBytes,
                name: 'screenshot.png',
                mimeType: 'image/png',
              ),
            ],
            localPosition: Offset.zero,
            globalPosition: Offset.zero,
          ),
        );
        await tester.pumpAndSettle();

        expect(controller.stagedImages.length, 1);
        expect(controller.stagedImages.first.mimeType, 'image/png');
        expect(
          find.byKey(const Key('shell.composerImageStaging')),
          findsOneWidget,
        );

        // Drop 6 more images to exceed maxStagedImages (6).
        dropTarget.onDragDone?.call(
          DropDoneDetails(
            files: [
              for (var i = 0; i < 6; i++)
                DropItemFile.fromData(
                  _validPngBytes,
                  name: 'img_$i.png',
                  mimeType: 'image/png',
                ),
            ],
            localPosition: Offset.zero,
            globalPosition: Offset.zero,
          ),
        );
        await tester.pumpAndSettle();

        expect(controller.stagedImages.length, 6);
        expect(find.textContaining('最多 6 张图片'), findsOneWidget);
      },
    );

    testWidgets(
      'drops non-image files as @file tokens on loopback Hub and rejects on remote Hub',
      (tester) async {
        // Loopback Hub: inserts formatted @file: tokens.
        final localController = await mountDropComposer(
          tester,
          hubUrl: 'http://127.0.0.1:7788',
        );
        final localDropTarget = tester.widget<DropTarget>(
          find.byType(DropTarget),
        );
        localDropTarget.onDragDone?.call(
          DropDoneDetails(
            files: [
              DropItemFile('/Users/dev/repo/README.md', name: 'README.md'),
              DropItemFile('/Users/dev/repo/my spec.pdf', name: 'my spec.pdf'),
            ],
            localPosition: Offset.zero,
            globalPosition: Offset.zero,
          ),
        );
        await tester.pumpAndSettle();

        expect(
          localController.textController.text,
          '@file:/Users/dev/repo/README.md @file:"/Users/dev/repo/my spec.pdf" ',
        );

        // Remote Hub: surfaces clear error and does not insert local paths.
        final remoteController = await mountDropComposer(
          tester,
          hubUrl: 'https://hub.example.com',
        );
        final remoteDropTarget = tester.widget<DropTarget>(
          find.byType(DropTarget),
        );
        remoteDropTarget.onDragDone?.call(
          DropDoneDetails(
            files: [
              DropItemFile('/Users/dev/repo/secret.pdf', name: 'secret.pdf'),
            ],
            localPosition: Offset.zero,
            globalPosition: Offset.zero,
          ),
        );
        await tester.pumpAndSettle();

        expect(remoteController.textController.text, isEmpty);
        expect(find.textContaining('远程 Hub'), findsOneWidget);
      },
    );

    testWidgets(
      'mixed drop routes images to staging and files to insertToken',
      (tester) async {
        final controller = await mountDropComposer(
          tester,
          hubUrl: 'http://localhost:7788',
        );
        final dropTarget = tester.widget<DropTarget>(find.byType(DropTarget));

        dropTarget.onDragDone?.call(
          DropDoneDetails(
            files: [
              DropItemFile.fromData(
                _validPngBytes,
                name: 'ui.png',
                mimeType: 'image/png',
              ),
              DropItemFile('/tmp/report.pdf', name: 'report.pdf'),
            ],
            localPosition: Offset.zero,
            globalPosition: Offset.zero,
          ),
        );
        await tester.pumpAndSettle();

        expect(controller.stagedImages.length, 1);
        expect(controller.textController.text, '@file:/tmp/report.pdf ');
      },
    );
  });
}
