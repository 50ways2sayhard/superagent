import 'dart:async';
import 'dart:convert';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/image_picker.dart';
import 'package:superagent_gui/core/platform/pasteboard_images.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/modal_overlay_shell.dart';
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
    home: AppTheme(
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

    test('manual text edit resets history navigation and caret move exits direct cycling inside controller', () {
      controller.recordSentPrompt('line1\nline2');
      controller.textController.text = 'draft';

      expect(controller.recallPreviousPrompt(), isTrue);
      expect(controller.isNavigatingHistory, isTrue);
      expect(controller.canCycleHistoryDirectly, isTrue);

      // Moving caret without changing text keeps isNavigatingHistory but
      // disables direct multiline cycling so arrow keys move within the entry.
      controller.textController.selection = const TextSelection.collapsed(
        offset: 2,
      );
      expect(controller.isNavigatingHistory, isTrue);
      expect(controller.canCycleHistoryDirectly, isFalse);

      // Editing text resets history navigation completely.
      controller.textController.text = 'line1\nline2 edited';
      expect(controller.isNavigatingHistory, isFalse);
      expect(controller.canCycleHistoryDirectly, isFalse);
    });

    test('canInsertDroppedLocalFilePath and isUsableDroppedLocalFilePath guard Web, mobile, remote Hub, and URI schemes', () {
      expect(
        canInsertDroppedLocalFilePath(
          hubUrl: 'http://127.0.0.1:7788',
          isWebOverride: false,
          platformOverride: TargetPlatform.macOS,
        ),
        isTrue,
      );
      expect(
        canInsertDroppedLocalFilePath(
          hubUrl: 'http://localhost:7788',
          isWebOverride: true,
          platformOverride: TargetPlatform.macOS,
        ),
        isFalse,
      );
      expect(
        canInsertDroppedLocalFilePath(
          hubUrl: 'http://127.0.0.1:7788',
          isWebOverride: false,
          platformOverride: TargetPlatform.android,
        ),
        isFalse,
      );
      expect(
        canInsertDroppedLocalFilePath(
          hubUrl: 'https://hub.example.com',
          isWebOverride: false,
          platformOverride: TargetPlatform.linux,
        ),
        isFalse,
      );

      expect(isUsableDroppedLocalFilePath('/tmp/readme.md'), isTrue);
      expect(
        isUsableDroppedLocalFilePath('blob:http://localhost:7788/1234'),
        isFalse,
      );
      expect(
        isUsableDroppedLocalFilePath('content://media/external/file/1'),
        isFalse,
      );
      expect(isUsableDroppedLocalFilePath('   '), isFalse);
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
      if (sendingOverride) {
        await tester.pump();
      } else {
        await tester.pumpAndSettle();
      }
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
              ({
                required text,
                draftText,
                required images,
                required replyTarget,
              }) {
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

    testWidgets(
      'soft-wrapped prose without newlines does not hijack ArrowUp from wrapped visual lines',
      (tester) async {
        final env = await mountComposer(tester);
        env.controller.recordSentPrompt('earlier prompt');
        await _focusComposer(tester);

        // Long single-paragraph draft (no '\n') that soft-wraps across multiple
        // visual lines inside the 680px composer card.
        final longParagraph = List.filled(24, 'wrappedword').join(' ');
        env.controller.textController.value = TextEditingValue(
          text: longParagraph,
          selection: TextSelection.collapsed(offset: longParagraph.length),
        );
        await tester.pump();

        // Caret is on the last visual line -> ArrowUp must NOT replace draft.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(env.controller.textController.text, longParagraph);
        expect(env.controller.isNavigatingHistory, isFalse);

        // Move caret to offset 0 (first visual line) -> ArrowUp recalls history.
        env.controller.textController.value = TextEditingValue(
          text: longParagraph,
          selection: const TextSelection.collapsed(offset: 0),
        );
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(env.controller.textController.text, 'earlier prompt');
        expect(env.controller.isNavigatingHistory, isTrue);
      },
    );

    testWidgets(
      'cycles symmetrically backward and forward across multiline history entries',
      (tester) async {
        final env = await mountComposer(tester);
        env.controller.recordSentPrompt('first line 1\nfirst line 2');
        env.controller.recordSentPrompt('second line 1\nsecond line 2');
        await _focusComposer(tester);

        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'current draft',
        );
        await tester.pump();

        // First Up recalls newest multiline entry.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(
          env.controller.textController.text,
          'second line 1\nsecond line 2',
        );

        // Second Up immediately cycles to older multiline entry (not trapped).
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump();
        expect(
          env.controller.textController.text,
          'first line 1\nfirst line 2',
        );

        // Down cycles forward symmetrically.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(
          env.controller.textController.text,
          'second line 1\nsecond line 2',
        );

        // Down again restores stashed draft.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump();
        expect(env.controller.textController.text, 'current draft');
        expect(env.controller.isNavigatingHistory, isFalse);
      },
    );

    testWidgets('ignores history recall keys while sending', (tester) async {
      final env = await mountComposer(tester, sendingOverride: true);
      env.controller.recordSentPrompt('previous prompt');
      env.controller.textController.text = '';
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(env.controller.textController.text, isEmpty);
      expect(env.controller.isNavigatingHistory, isFalse);
    });

    testWidgets(
      'restoring a failed send removes the failed prompt from promptHistory',
      (tester) async {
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
        controller.recordSentPrompt('succeeded prompt');
        addTearDown(() async {
          controller.dispose();
          await mainSessionBloc.close();
          await detailBloc.close();
          await boardCubit.close();
          await connBloc.close();
        });

        Widget buildTree(MainSessionState session) => MultiBlocProvider(
          providers: [
            BlocProvider.value(value: connBloc),
            BlocProvider.value(value: mainSessionBloc),
            BlocProvider.value(value: boardCubit),
          ],
          child: _wrapComposer(
            WorkbenchComposer(
              controller: controller,
              conn: const HubConnectionState(
                phase: HubConnectionPhase.connected,
                hubUrl: 'http://127.0.0.1:7788',
                token: 'tok-test',
              ),
              gov: _testGov,
              board: const TicketBoardState(),
              detail: const TicketDetailState(),
              session: session,
              onJumpToMessage: (_) {},
              onMessageSent: () {},
            ),
          ),
        );

        await tester.pumpWidget(buildTree(const MainSessionState()));
        await tester.pumpAndSettle();

        await _focusComposer(tester);
        await tester.enterText(
          find.byKey(const Key('shell.composerField')),
          'failing prompt',
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        expect(controller.promptHistoryFor('router'), [
          'succeeded prompt',
          'failing prompt',
        ]);

        // Simulate MainSessionBloc failing and emitting failedDraft.
        await tester.pumpWidget(
          buildTree(
            const MainSessionState(
              failedDraftNonce: 1,
              failedDraftText: 'failing prompt',
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(controller.textController.text, 'failing prompt');
        expect(controller.promptHistoryFor('router'), ['succeeded prompt']);
      },
    );
  });

  group('WorkbenchComposer desktop DropTarget', () {
    Future<WorkbenchComposerController> mountDropComposer(
      WidgetTester tester, {
      String hubUrl = 'http://127.0.0.1:7788',
      bool sendingOverride = false,
      bool? isWebOverride,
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
              isWebOverride: isWebOverride,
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
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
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
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'rejects Web and non-desktop loopback non-image drops and blob:/content:/empty paths',
      (tester) async {
        try {
          // 1. Flutter Web + loopback Hub: must NOT insert @file:blob:...
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          final webController = await mountDropComposer(
            tester,
            hubUrl: 'http://127.0.0.1:7788',
            isWebOverride: true,
          );
          final webDropTarget = tester.widget<DropTarget>(
            find.byType(DropTarget),
          );
          webDropTarget.onDragDone?.call(
            DropDoneDetails(
              files: [
                DropItemFile(
                  'blob:http://localhost:7788/7f3b-abc',
                  name: 'notes.md',
                ),
              ],
              localPosition: Offset.zero,
              globalPosition: Offset.zero,
            ),
          );
          await tester.pumpAndSettle();
          expect(webController.textController.text, isEmpty);
          expect(find.textContaining('@file:'), findsOneWidget);

          // 2. Non-desktop mobile (Android) + loopback Hub: rejected with @file: guidance.
          debugDefaultTargetPlatformOverride = TargetPlatform.android;
          final mobileController = await mountDropComposer(
            tester,
            hubUrl: 'http://127.0.0.1:7788',
          );
          final mobileDropTarget = tester.widget<DropTarget>(
            find.byType(DropTarget),
          );
          mobileDropTarget.onDragDone?.call(
            DropDoneDetails(
              files: [DropItemFile('/sdcard/notes.md', name: 'notes.md')],
              localPosition: Offset.zero,
              globalPosition: Offset.zero,
            ),
          );
          await tester.pumpAndSettle();
          expect(mobileController.textController.text, isEmpty);
          expect(find.textContaining('当前环境不支持直接拖入本地文件'), findsOneWidget);

          // 3. Desktop + loopback Hub with unusable blob:/content:/empty paths.
          debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
          final desktopController = await mountDropComposer(
            tester,
            hubUrl: 'http://127.0.0.1:7788',
          );
          final desktopDropTarget = tester.widget<DropTarget>(
            find.byType(DropTarget),
          );
          desktopDropTarget.onDragDone?.call(
            DropDoneDetails(
              files: [
                DropItemFile('blob:http://localhost:7788/1', name: 'a.txt'),
                DropItemFile('content://provider/doc/2', name: 'b.txt'),
                DropItemFile('', name: 'c.txt'),
              ],
              localPosition: Offset.zero,
              globalPosition: Offset.zero,
            ),
          );
          await tester.pumpAndSettle();
          expect(desktopController.textController.text, isEmpty);
          expect(find.textContaining('缺少可用本地路径'), findsOneWidget);
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );

    testWidgets(
      'rejects dropped directories (including .png-suffixed folders) with clear error',
      (tester) async {
        final controller = await mountDropComposer(
          tester,
          hubUrl: 'http://127.0.0.1:7788',
        );
        final dropTarget = tester.widget<DropTarget>(find.byType(DropTarget));

        dropTarget.onDragDone?.call(
          DropDoneDetails(
            files: [
              DropItemDirectory('/tmp/my-folder', const [], name: 'my-folder'),
              DropItemDirectory('/tmp/fake.png', const [], name: 'fake.png'),
            ],
            localPosition: Offset.zero,
            globalPosition: Offset.zero,
          ),
        );
        await tester.pumpAndSettle();

        expect(controller.textController.text, isEmpty);
        expect(controller.stagedImages, isEmpty);
        expect(find.textContaining('暂不支持直接拖入文件夹'), findsOneWidget);
        expect(find.textContaining('无法读取所选图片'), findsNothing);
      },
    );

    testWidgets(
      'disables DropTarget and clears hover overlay behind modal dialog routes and ModalOverlayShell',
      (tester) async {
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

        var overlayActive = false;
        late StateSetter setOverlayState;

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: connBloc),
              BlocProvider.value(value: mainSessionBloc),
              BlocProvider.value(value: boardCubit),
            ],
            child: StatefulBuilder(
              builder: (context, setState) {
                setOverlayState = setState;
                return _wrapComposer(
                  ModalOverlayShell(
                    active: overlayActive,
                    debugLabel: 'test.quickSearch',
                    overlay: const Center(child: Text('Quick Search')),
                    child: WorkbenchComposer(
                      controller: controller,
                      conn: const HubConnectionState(
                        phase: HubConnectionPhase.connected,
                        hubUrl: 'http://127.0.0.1:7788',
                        token: 'tok-test',
                      ),
                      gov: _testGov,
                      board: const TicketBoardState(),
                      detail: const TicketDetailState(),
                      session: const MainSessionState(),
                      onJumpToMessage: (_) {},
                      onMessageSent: () {},
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initially enabled.
        expect(
          tester.widget<DropTarget>(find.byType(DropTarget)).enable,
          isTrue,
        );

        // Simulate active drag hover.
        tester
            .widget<DropTarget>(find.byType(DropTarget))
            .onDragEntered
            ?.call(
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

        // Activate ModalOverlayShell (e.g. Quick Search / overlay Dock).
        setOverlayState(() => overlayActive = true);
        await tester.pumpAndSettle();
        expect(
          tester.widget<DropTarget>(find.byType(DropTarget)).enable,
          isFalse,
        );
        expect(
          find.byKey(const Key('shell.composerDropOverlay')),
          findsNothing,
        );

        // Dismiss overlay -> re-enabled.
        setOverlayState(() => overlayActive = false);
        await tester.pumpAndSettle();
        expect(
          tester.widget<DropTarget>(find.byType(DropTarget)).enable,
          isTrue,
        );

        // Push a modal dialog route -> DropTarget disabled without throwing.
        final navigator = Navigator.of(
          tester.element(find.byType(WorkbenchComposer)),
        );
        unawaited(
          showDialog<void>(
            context: navigator.context,
            builder: (_) => const AlertDialog(title: Text('Modal Dialog')),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          tester.widget<DropTarget>(find.byType(DropTarget)).enable,
          isFalse,
        );

        // Pop dialog -> re-enabled.
        navigator.pop();
        await tester.pumpAndSettle();
        expect(
          tester.widget<DropTarget>(find.byType(DropTarget)).enable,
          isTrue,
        );
      },
    );

    testWidgets(
      'ignores dropped image read result if session switches mid-read',
      (tester) async {
        final controller = await mountDropComposer(
          tester,
          hubUrl: 'http://127.0.0.1:7788',
        );
        final dropTarget = tester.widget<DropTarget>(find.byType(DropTarget));

        final completer = Completer<Uint8List>();
        final delayedImage = _DelayedDropItemFile(
          completer.future,
          name: 'slow.png',
          mimeType: 'image/png',
        );

        dropTarget.onDragDone?.call(
          DropDoneDetails(
            files: [delayedImage],
            localPosition: Offset.zero,
            globalPosition: Offset.zero,
          ),
        );
        await tester.pump();

        // Switch session before read completes.
        controller.switchSession('ticket-99');
        completer.complete(_validPngBytes);
        await tester.pumpAndSettle();

        expect(controller.stagedImagesFor('ticket-99'), isEmpty);
        expect(controller.stagedImagesFor('router'), isEmpty);
      },
    );
  });

  group('WorkbenchComposer Web paste adapter and key pass-through', () {
    Future<
      ({
        WorkbenchComposerController controller,
        List<LogicalKeyboardKey> parentSeenKeys,
      })
    >
    mountPasteComposer(
      WidgetTester tester, {
      PasteboardImagesPort? pasteboardImages,
      bool? isWebOverride,
      bool sendingOverride = false,
      bool wrapInModalOverlay = false,
      ValueNotifier<bool>? overlayActive,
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
      final parentSeenKeys = <LogicalKeyboardKey>[];
      addTearDown(() async {
        controller.dispose();
        await mainSessionBloc.close();
        await detailBloc.close();
        await boardCubit.close();
        await connBloc.close();
      });

      Widget buildComposer() => Focus(
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent) {
            parentSeenKeys.add(event.logicalKey);
          }
          return KeyEventResult.ignored;
        },
        child: WorkbenchComposer(
          controller: controller,
          conn: const HubConnectionState(
            phase: HubConnectionPhase.connected,
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-test',
          ),
          gov: _testGov,
          board: const TicketBoardState(),
          detail: const TicketDetailState(),
          session: const MainSessionState(),
          onJumpToMessage: (_) {},
          onMessageSent: () {},
          sendingOverride: sendingOverride,
          pasteboardImages: pasteboardImages,
          isWebOverride: isWebOverride,
        ),
      );

      Widget body = buildComposer();
      if (wrapInModalOverlay) {
        final activeNotifier = overlayActive ?? ValueNotifier<bool>(false);
        body = ValueListenableBuilder<bool>(
          valueListenable: activeNotifier,
          builder: (context, active, child) => ModalOverlayShell(
            active: active,
            debugLabel: 'test.webPasteOverlay',
            overlay: const Center(child: Text('Overlay Active')),
            child: child!,
          ),
          child: body,
        );
      }

      await tester.pumpWidget(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: connBloc),
            BlocProvider.value(value: mainSessionBloc),
            BlocProvider.value(value: boardCubit),
          ],
          child: _wrapComposer(body),
        ),
      );
      if (sendingOverride) {
        await tester.pump();
      } else {
        await tester.pumpAndSettle();
      }
      return (controller: controller, parentSeenKeys: parentSeenKeys);
    }

    testWidgets(
      'passes Cmd/Ctrl+V through on Web without invoking native readImages',
      (tester) async {
        final fakePasteboard = _FakePasteboardImagesPort();
        final env = await mountPasteComposer(
          tester,
          pasteboardImages: fakePasteboard,
          isWebOverride: true,
        );

        await _focusComposer(tester);

        // Cmd+V on Web: returns KeyEventResult.ignored so browser paste fires.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pump();

        // Ctrl+V on Web: also ignored.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();

        expect(fakePasteboard.readImagesCalls, 0);
        expect(
          env.parentSeenKeys.where((k) => k == LogicalKeyboardKey.keyV).length,
          2,
        );
      },
    );

    testWidgets(
      'stages images from Web paste listener and enforces count and byte limits',
      (tester) async {
        final fakePasteboard = _FakePasteboardImagesPort();
        final env = await mountPasteComposer(
          tester,
          pasteboardImages: fakePasteboard,
          isWebOverride: true,
        );

        expect(fakePasteboard.listenCalls, 1);
        expect(fakePasteboard.cancelCalls, 0);

        await _focusComposer(tester);
        expect(fakePasteboard.canHandleNow, isTrue);

        // 1. Valid PNG paste stages thumbnail.
        fakePasteboard.emitImages([
          PasteboardImage(bytes: _validPngBytes, mimeType: 'image/png'),
        ]);
        await tester.pumpAndSettle();

        expect(env.controller.stagedImages.length, 1);
        expect(env.controller.stagedImages.first.mimeType, 'image/png');
        expect(
          find.byKey(const Key('shell.composerImageStaging')),
          findsOneWidget,
        );

        // 2. Exceeding maxStagedImages (6) clamps and surfaces limit error.
        fakePasteboard.emitImages([
          for (var i = 0; i < 6; i++)
            PasteboardImage(bytes: _validPngBytes, mimeType: 'image/png'),
        ]);
        await tester.pumpAndSettle();

        expect(env.controller.stagedImages.length, 6);
        expect(find.textContaining('最多 6 张图片'), findsOneWidget);

        // 3. Oversized image (> 4 MiB) is rejected via stageComposerImages.
        env.controller.clearStagedImages();
        await tester.pumpAndSettle();
        final oversizedPng = Uint8List((4 << 20) + 1);
        oversizedPng.setRange(0, _validPngBytes.length, _validPngBytes);
        fakePasteboard.emitImages([
          PasteboardImage(bytes: oversizedPng, mimeType: 'image/png'),
        ]);
        await tester.pumpAndSettle();

        expect(env.controller.stagedImages, isEmpty);
        expect(find.textContaining('不超过 4 MiB'), findsOneWidget);

        // 4. Unmounting cancels the paste listener.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        expect(fakePasteboard.cancelCalls, 1);
      },
    );

    testWidgets(
      'gates Web paste events on focus, modal overlays, dialog routes, and sending state',
      (tester) async {
        final fakePasteboard = _FakePasteboardImagesPort();
        final overlayActive = ValueNotifier<bool>(false);
        addTearDown(overlayActive.dispose);

        final env = await mountPasteComposer(
          tester,
          pasteboardImages: fakePasteboard,
          isWebOverride: true,
          wrapInModalOverlay: true,
          overlayActive: overlayActive,
        );

        // 1. Unfocused composer ignores paste events.
        expect(fakePasteboard.canHandleNow, isFalse);
        fakePasteboard.emitImages([
          PasteboardImage(bytes: _validPngBytes, mimeType: 'image/png'),
        ]);
        await tester.pump();
        expect(env.controller.stagedImages, isEmpty);

        // 2. Focused composer accepts paste events.
        await _focusComposer(tester);
        expect(fakePasteboard.canHandleNow, isTrue);

        // 3. Active ModalOverlayShell blocks paste events.
        overlayActive.value = true;
        await tester.pumpAndSettle();
        expect(fakePasteboard.canHandleNow, isFalse);
        fakePasteboard.emitImages([
          PasteboardImage(bytes: _validPngBytes, mimeType: 'image/png'),
        ]);
        await tester.pump();
        expect(env.controller.stagedImages, isEmpty);

        // Dismiss overlay and re-focus.
        overlayActive.value = false;
        await tester.pumpAndSettle();
        await _focusComposer(tester);
        expect(fakePasteboard.canHandleNow, isTrue);

        // 4. Modal dialog route blocks paste events.
        final navigator = Navigator.of(
          tester.element(find.byType(WorkbenchComposer)),
        );
        unawaited(
          showDialog<void>(
            context: navigator.context,
            builder: (_) => const AlertDialog(title: Text('Blocking Dialog')),
          ),
        );
        await tester.pumpAndSettle();
        expect(fakePasteboard.canHandleNow, isFalse);
        fakePasteboard.emitImages([
          PasteboardImage(bytes: _validPngBytes, mimeType: 'image/png'),
        ]);
        await tester.pump();
        expect(env.controller.stagedImages, isEmpty);

        navigator.pop();
        await tester.pumpAndSettle();

        // 5. Sending state blocks paste events.
        final sendingPasteboard = _FakePasteboardImagesPort();
        final sendingEnv = await mountPasteComposer(
          tester,
          pasteboardImages: sendingPasteboard,
          isWebOverride: true,
          sendingOverride: true,
        );
        expect(sendingPasteboard.canHandleNow, isFalse);
        sendingPasteboard.emitImages([
          PasteboardImage(bytes: _validPngBytes, mimeType: 'image/png'),
        ]);
        await tester.pump();
        expect(sendingEnv.controller.stagedImages, isEmpty);
      },
    );

    testWidgets(
      'preserves macOS MethodChannel paste behavior when not on Web',
      (tester) async {
        var readImagesCalls = 0;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(NativePasteboardImages.channel, (
              call,
            ) async {
              if (call.method == 'readImages') {
                readImagesCalls++;
                return <dynamic>[
                  <String, dynamic>{
                    'bytes': _validPngBytes,
                    'mimeType': 'image/png',
                  },
                ];
              }
              return null;
            });
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(NativePasteboardImages.channel, null);
        });

        final env = await mountPasteComposer(tester, isWebOverride: false);
        await _focusComposer(tester);

        await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
        await tester.pumpAndSettle();

        expect(readImagesCalls, 1);
        expect(env.controller.stagedImages.length, 1);
        expect(env.controller.stagedImages.first.mimeType, 'image/png');
        // On desktop, Cmd+V is claimed by the composer and does not bubble.
        expect(
          env.parentSeenKeys.where((k) => k == LogicalKeyboardKey.keyV),
          isEmpty,
        );
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    test('resolvePastedFileImageMimeType filters unsupported image/* and falls back to file.type/name', () {
      // Supported explicit item types (including parameters and jpg alias).
      expect(
        resolvePastedFileImageMimeType(
          itemType: 'image/png',
          fileType: '',
          fileName: '',
        ),
        'image/png',
      );
      expect(
        resolvePastedFileImageMimeType(
          itemType: 'image/jpg; charset=binary',
          fileType: '',
          fileName: '',
        ),
        'image/jpeg',
      );

      // Unsupported image/* types (e.g. macOS TIFF alongside text/plain, SVG, HEIC)
      // must return null so Web paste does not call preventDefault().
      expect(
        resolvePastedFileImageMimeType(
          itemType: 'image/tiff',
          fileType: 'image/tiff',
          fileName: 'clip.png',
        ),
        isNull,
      );
      expect(
        resolvePastedFileImageMimeType(
          itemType: 'image/svg+xml',
          fileType: 'image/svg+xml',
          fileName: 'icon.svg',
        ),
        isNull,
      );
      expect(
        resolvePastedFileImageMimeType(
          itemType: 'image/heic',
          fileType: 'image/heic',
          fileName: 'photo.heic',
        ),
        isNull,
      );

      // Empty item.type falls back to file.type, then file.name extension.
      expect(
        resolvePastedFileImageMimeType(
          itemType: '',
          fileType: 'image/webp',
          fileName: '',
        ),
        'image/webp',
      );
      expect(
        resolvePastedFileImageMimeType(
          itemType: '',
          fileType: '',
          fileName: 'screenshot.JPEG',
        ),
        'image/jpeg',
      );
      expect(
        resolvePastedFileImageMimeType(
          itemType: 'application/octet-stream',
          fileType: 'image/gif',
          fileName: '',
        ),
        'image/gif',
      );
      expect(
        resolvePastedFileImageMimeType(
          itemType: 'application/octet-stream',
          fileType: 'application/octet-stream',
          fileName: 'capture.png',
        ),
        'image/png',
      );
      expect(
        resolvePastedFileImageMimeType(
          itemType: 'application/pdf',
          fileType: 'application/pdf',
          fileName: 'doc.pdf',
        ),
        isNull,
      );
    });

    testWidgets(
      'passes maxImageBytes and surfaces tooLarge and unreadable Web paste errors',
      (tester) async {
        final fakePasteboard = _FakePasteboardImagesPort();
        final env = await mountPasteComposer(
          tester,
          pasteboardImages: fakePasteboard,
          isWebOverride: true,
        );

        expect(
          fakePasteboard.lastMaxImageBytes,
          4 << 20, // maxStagedImageBytes
        );

        await _focusComposer(tester);

        // 1. Oversized blob rejected before arrayBuffer() (tooLarge: true, empty bytes).
        fakePasteboard.emitImages([
          PasteboardImage(
            bytes: Uint8List(0),
            mimeType: 'image/png',
            name: 'huge.png',
            tooLarge: true,
          ),
        ]);
        await tester.pumpAndSettle();

        expect(env.controller.stagedImages, isEmpty);
        expect(find.textContaining('不超过 4 MiB'), findsOneWidget);

        // 2. Unreadable / 0-byte blob surfaces unreadable error instead of silent drop.
        fakePasteboard.emitImages([
          PasteboardImage(
            bytes: Uint8List(0),
            mimeType: 'image/png',
            name: 'broken.png',
            unreadable: true,
          ),
        ]);
        await tester.pumpAndSettle();

        expect(env.controller.stagedImages, isEmpty);
        expect(find.textContaining('无法读取所选图片文件'), findsOneWidget);
      },
    );

    testWidgets(
      'cancels in-flight async Web paste when session switches before read completes',
      (tester) async {
        final fakePasteboard = _FakePasteboardImagesPort();
        final env = await mountPasteComposer(
          tester,
          pasteboardImages: fakePasteboard,
          isWebOverride: true,
        );

        await _focusComposer(tester);
        expect(env.controller.currentSessionId, 'router');
        expect(fakePasteboard.listenCalls, 1);
        expect(fakePasteboard.cancelCalls, 0);

        // 1. Normal session switch (notify: true) cancels old listener & aborts delivery.
        final completerA = Completer<List<PasteboardImage>>();
        final pasteFutureA = fakePasteboard.emitAsyncPaste(completerA.future);

        env.controller.switchSession('ticket-99');
        await tester.pump();
        expect(fakePasteboard.cancelCalls, 1);
        expect(fakePasteboard.listenCalls, 2);

        completerA.complete([
          PasteboardImage(bytes: _validPngBytes, mimeType: 'image/png'),
        ]);
        await pasteFutureA;
        await tester.pumpAndSettle();

        expect(env.controller.stagedImagesFor('router'), isEmpty);
        expect(env.controller.stagedImagesFor('ticket-99'), isEmpty);

        // 2. Silent session switch (notify: false) still aborts via synchronous session guard.
        final completerB = Completer<List<PasteboardImage>>();
        final pasteFutureB = fakePasteboard.emitAsyncPaste(completerB.future);

        env.controller.switchSession('ticket-100', notify: false);
        completerB.complete([
          PasteboardImage(bytes: _validPngBytes, mimeType: 'image/png'),
        ]);
        await pasteFutureB;
        await tester.pumpAndSettle();

        expect(env.controller.stagedImagesFor('ticket-99'), isEmpty);
        expect(env.controller.stagedImagesFor('ticket-100'), isEmpty);
      },
    );
  });
}

class _FakePasteboardImagesPort implements PasteboardImagesPort {
  int readImagesCalls = 0;
  int listenCalls = 0;
  int cancelCalls = 0;
  int? lastMaxImageBytes;
  PasteImagesCallback? _onImages;
  bool Function()? _shouldHandle;
  PasteAcceptedCallback? _onPasteAccepted;
  bool _currentCancelled = false;

  bool get canHandleNow => _shouldHandle?.call() ?? true;

  void emitImages(List<PasteboardImage> images) {
    _onImages?.call(images);
  }

  /// Simulates an asynchronous Web DOM paste read (such as `arrayBuffer()`),
  /// invoking `shouldHandle` and `onPasteAccepted` synchronously before
  /// awaiting [future].
  Future<void> emitAsyncPaste(Future<List<PasteboardImage>> future) async {
    if (_currentCancelled) return;
    if (_shouldHandle != null && !_shouldHandle!()) return;
    final onImages = _onImages;
    final canDeliver = _onPasteAccepted?.call();
    final capturedListenCall = listenCalls;
    final images = await future;
    if (_currentCancelled || listenCalls != capturedListenCall) return;
    if (canDeliver != null && !canDeliver()) return;
    if (images.isNotEmpty) {
      onImages?.call(images);
    }
  }

  @override
  bool get isSupported => true;

  @override
  Future<List<PasteboardImage>> readImages() async {
    readImagesCalls++;
    return const [];
  }

  @override
  VoidCallback listenForPasteImages(
    PasteImagesCallback onImages, {
    bool Function()? shouldHandle,
    PasteAcceptedCallback? onPasteAccepted,
    int? maxImageBytes = defaultMaxPickedImageBytes,
  }) {
    listenCalls++;
    lastMaxImageBytes = maxImageBytes;
    _onImages = onImages;
    _shouldHandle = shouldHandle;
    _onPasteAccepted = onPasteAccepted;
    _currentCancelled = false;
    var cancelled = false;
    return () {
      if (cancelled) return;
      cancelled = true;
      _currentCancelled = true;
      cancelCalls++;
      _onImages = null;
      _shouldHandle = null;
      _onPasteAccepted = null;
    };
  }
}

class _DelayedDropItemFile extends DropItemFile {
  final Future<Uint8List> _bytesFuture;

  _DelayedDropItemFile(this._bytesFuture, {required super.name, super.mimeType})
    : super('/tmp/$name');

  @override
  Future<int> length() async => _validPngBytes.length;

  @override
  Future<Uint8List> readAsBytes() => _bytesFuture;
}
