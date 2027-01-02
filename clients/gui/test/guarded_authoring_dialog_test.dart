import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/guarded_authoring_dialog.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/shared/governance_unsaved_guard.dart';
import 'package:superagent_gui/features/insights/state/insights_bloc.dart';
import 'package:superagent_gui/features/insights/ui/memory_editor_dialog.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_hooks_panel.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/board/board_create_task_dialog.dart';
import 'package:superagent_gui/features/git_diff/ui/git_pr_action_bar.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

class _GuardedDialogTestTransport extends FakeTransport {
  Completer<MemoryEntryView>? nextSaveMemory;
  Completer<AskResult>? nextInstruct;

  @override
  Future<MemoryEntryView> saveMemory({
    int? id,
    String? horizon,
    required String scopeKind,
    String? scopeId,
    String? trust,
    required String key,
    required String abstractText,
    String? content,
  }) async {
    final pending = nextSaveMemory;
    if (pending != null) {
      calls.add('memories/save:$scopeKind:$key');
      nextSaveMemory = null;
      return pending.future;
    }
    return super.saveMemory(
      id: id,
      horizon: horizon,
      scopeKind: scopeKind,
      scopeId: scopeId,
      trust: trust,
      key: key,
      abstractText: abstractText,
      content: content,
    );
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
    final pending = nextInstruct;
    if (pending != null) {
      calls.add('instruct:$text${scope != null ? "@$scope" : ""}');
      nextInstruct = null;
      return pending.future;
    }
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

Widget _wrapForui(Widget child) {
  return MaterialApp(
    theme: ThemeData.dark().copyWith(extensions: const [AppVisualTokens.dark]),
    home: AppTheme(
      data: systemCjkDarkDesktopTheme,
      child: ActionToastHost(child: Scaffold(body: child)),
    ),
  );
}

void _setDesktopViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

PlanDetailView _samplePlan() => const PlanDetailView(
  id: 42,
  slug: 'guarded-dialog-plan',
  title: 'Guarded Dialog Plan',
  status: PlanStatus.executing,
  createdAt: 1700000000000,
  updatedAt: 1700000000000,
);

void main() {
  group('GuardedDialogShell & confirmDiscardUnsavedChanges', () {
    testWidgets(
      'blocks backdrop dismissal, closes clean immediately, prompts when dirty, locks while busy, and prevents re-entrant confirm dialogs',
      (tester) async {
        _setDesktopViewport(tester);

        var dirty = false;
        var busy = false;
        String? lastResult = 'unset';
        late GuardedDialogController capturedGuard;

        await tester.pumpWidget(
          _wrapForui(
            Builder(
              builder: (ctx) => Center(
                child: SaButton.custom(
                  key: const Key('open.guarded'),
                  onPressed: () async {
                    lastResult = await showGuardedAuthoringDialog<String>(
                      ctx,
                      dialogKey: const Key('test.guardedDialog'),
                      title: '测试弹窗',
                      cancelResult: 'cancelled',
                      isDirty: () => dirty,
                      isBusy: () => busy,
                      builder: (dialogCtx, guard) {
                        capturedGuard = guard;
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SizedBox(height: 12),
                            const Text('表单内容'),
                            const SizedBox(height: 12),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                SaButton.custom(
                                  key: const Key('test.cancel'),
                                  variant: SaButtonVariant.outline,
                                  onPressed: guard.requestClose,
                                  child: const Text('取消'),
                                ),
                              ],
                            ),
                          ],
                        );
                      },
                    );
                  },
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        );

        // 1) Open clean dialog: no unsaved badge; backdrop tap does nothing.
        await tester.tap(find.byKey(const Key('open.guarded')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('test.guardedDialog')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsNothing,
        );

        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('test.guardedDialog')), findsOneWidget);

        // 2) Clean close via Escape returns cancelResult with no confirm dialog.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.byKey(const Key('test.guardedDialog')), findsNothing);
        expect(lastResult, 'cancelled');

        // 3) Reopen and mark dirty -> unsaved badge appears.
        lastResult = 'unset';
        await tester.tap(find.byKey(const Key('open.guarded')));
        await tester.pumpAndSettle();
        dirty = true;
        capturedGuard.notifyChanged();
        await tester.pump();
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsOneWidget,
        );
        expect(find.text('未保存'), findsOneWidget);

        // 4) While busy, Escape, Cancel, and header close button are ignored.
        busy = true;
        capturedGuard.notifyChanged();
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.byKey(const Key('test.guardedDialog')), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.guardedDialog.closeButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.byKey(const Key('test.guardedDialog')), findsOneWidget);

        await tester.tap(find.byKey(const Key('test.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.byKey(const Key('test.guardedDialog')), findsOneWidget);

        // 5) Unlock busy -> header close opens confirm dialog with standard copy.
        busy = false;
        capturedGuard.notifyChanged();
        await tester.pump();

        await tester.tap(
          find.byKey(const Key('shell.guardedDialog.closeButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.text(kDefaultDiscardUnsavedTitle), findsOneWidget);
        expect(find.text(kDefaultDiscardUnsavedDescription), findsOneWidget);
        expect(find.text(kDefaultDiscardUnsavedCancelLabel), findsOneWidget);
        expect(find.text(kDefaultDiscardUnsavedConfirmLabel), findsOneWidget);

        // Re-entrant guard: calling requestClose again does not stack another dialog.
        capturedGuard.requestClose();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);

        // 6) Keep editing preserves dialog.
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(find.byKey(const Key('test.guardedDialog')), findsOneWidget);

        // 7) Escape -> Confirm discard closes dialog and returns cancelResult.
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('test.guardedDialog')), findsNothing);
        expect(lastResult, 'cancelled');
      },
    );

    testWidgets(
      'confirmDiscardGovernanceChanges delegates to confirmDiscardUnsavedChanges with shared copy',
      (tester) async {
        _setDesktopViewport(tester);
        bool? result;

        await tester.pumpWidget(
          _wrapForui(
            Builder(
              builder: (ctx) => Center(
                child: SaButton.custom(
                  key: const Key('open.govConfirm'),
                  onPressed: () async {
                    result = await confirmDiscardGovernanceChanges(ctx);
                  },
                  child: const Text('触发'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('open.govConfirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.text(kDefaultDiscardUnsavedTitle), findsOneWidget);
        expect(find.text(kDefaultDiscardUnsavedDescription), findsOneWidget);
        expect(find.text(kDefaultDiscardUnsavedCancelLabel), findsOneWidget);
        expect(find.text(kDefaultDiscardUnsavedConfirmLabel), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(result, isTrue);
      },
    );
  });

  group('showMemoryEditorDialog guard', () {
    testWidgets(
      'blocks backdrop, closes clean immediately, prompts when dirty, and locks close while saving',
      (tester) async {
        _setDesktopViewport(tester);

        final fake = _GuardedDialogTestTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final insights = InsightsBloc(connection: conn);
        addTearDown(() {
          insights.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: insights),
            ],
            child: _wrapForui(
              Builder(
                builder: (ctx) => Center(
                  child: SaButton.custom(
                    key: const Key('open.memoryEditor'),
                    onPressed: () => showMemoryEditorDialog(
                      ctx,
                      projects: const [],
                      roles: const [],
                      profiles: const [],
                    ),
                    child: const Text('新建记忆'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Open clean -> backdrop ignored, no unsaved badge, Escape closes immediately.
        await tester.tap(find.byKey(const Key('open.memoryEditor')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsNothing,
        );

        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsNothing,
        );
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);

        // 2) Open and edit -> unsaved badge appears; Escape prompts; keep editing preserves draft.
        await tester.tap(find.byKey(const Key('open.memoryEditor')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.memories.keyField')),
          'git.push_policy',
        );
        await tester.enterText(
          find.byKey(const Key('shell.memories.abstractField')),
          '禁止直接 force push',
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );
        expect(find.text('git.push_policy'), findsOneWidget);

        // 3) Start an in-flight save -> Escape, Cancel, and header close are blocked.
        final saveCompleter = Completer<MemoryEntryView>();
        fake.nextSaveMemory = saveCompleter;

        await tester.tap(find.byKey(const Key('shell.memories.saveButton')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(insights.state.isSaving, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.guardedDialog.closeButton')),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );

        // 4) Save fails -> stays open with error & draft, and unlocks guarded close.
        saveCompleter.completeError(
          const SuperAgentApiException(500, 'save failed'),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.memories.formError')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.memories.cancelButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.memories.editorDialog')),
          findsNothing,
        );
      },
    );
  });

  group('showBoardCreateTaskDialog guard', () {
    testWidgets(
      'blocks backdrop, closes clean immediately, prompts when dirty, and locks close while submitting',
      (tester) async {
        _setDesktopViewport(tester);

        final fake = _GuardedDialogTestTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        addTearDown(() {
          mainSession.close();
          detail.close();
          board.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: mainSession),
            ],
            child: _wrapForui(
              Builder(
                builder: (ctx) => Center(
                  child: SaButton.custom(
                    key: const Key('open.createTask'),
                    onPressed: () => showBoardCreateTaskDialog(
                      ctx,
                      gov: const GovernanceState(),
                      existingTickets: const [],
                    ),
                    child: const Text('新建任务入口'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Open clean -> backdrop ignored, Escape closes immediately.
        await tester.tap(find.byKey(const Key('open.createTask')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.create.submitButton')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsNothing,
        );

        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.create.submitButton')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.create.submitButton')),
          findsNothing,
        );
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);

        // 2) Open, enter prompt -> unsaved badge visible, Cancel prompts, Keep Editing retains text.
        await tester.tap(find.byKey(const Key('open.createTask')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.board.create.promptField')),
          '补充单元测试并验证保存中拦截',
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.board.create.cancelButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.text('补充单元测试并验证保存中拦截'), findsOneWidget);

        // 3) Submit in flight -> Escape and header close button are blocked.
        final submitCompleter = Completer<AskResult>();
        fake.nextInstruct = submitCompleter;

        await tester.tap(
          find.byKey(const Key('shell.board.create.submitButton')),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.text('创建中…'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.board.create.submitButton')),
          findsOneWidget,
        );

        await tester.tap(
          find.byKey(const Key('shell.guardedDialog.closeButton')),
        );
        await tester.pump(const Duration(milliseconds: 50));
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(
          find.byKey(const Key('shell.board.create.submitButton')),
          findsOneWidget,
        );

        // 4) Complete submit -> dialog closes automatically.
        submitCompleter.complete(
          const AskResult(
            disposition: 'created',
            triggerId: 'trig-900',
            ticketId: 'T-900',
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.board.create.submitButton')),
          findsNothing,
        );
      },
    );
  });

  group('showCommitAndPushDialog & showCreatePrDialog guards', () {
    testWidgets(
      'showCommitAndPushDialog blocks backdrop, closes clean immediately, and prompts when dirty',
      (tester) async {
        _setDesktopViewport(tester);
        CommitAndPushInput? result;
        var completed = false;

        await tester.pumpWidget(
          _wrapForui(
            Builder(
              builder: (ctx) => Center(
                child: SaButton.custom(
                  key: const Key('open.commit'),
                  onPressed: () async {
                    completed = false;
                    result = await showCommitAndPushDialog(
                      ctx,
                      branch: 'feat/guarded-shell',
                      uncommittedCount: 3,
                    );
                    completed = true;
                  },
                  child: const Text('打开提交弹窗'),
                ),
              ),
            ),
          ),
        );

        // Clean close.
        await tester.tap(find.byKey(const Key('open.commit')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.gitDiff.commitMessageField')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsNothing,
        );

        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.gitDiff.commitMessageField')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(completed, isTrue);
        expect(result, isNull);
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);

        // Dirty draft -> keep editing -> discard returns null.
        await tester.tap(find.byKey(const Key('open.commit')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.commitMessageField')),
          'feat: extract guarded dialog shell',
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.text('feat: extract guarded dialog shell'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.guardedDialog.closeButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(completed, isTrue);
        expect(result, isNull);
      },
    );

    testWidgets(
      'showCreatePrDialog treats pre-filled title and defaultBaseRef as clean and prompts only after edits',
      (tester) async {
        _setDesktopViewport(tester);
        CreatePrInput? result;
        var completed = false;

        await tester.pumpWidget(
          _wrapForui(
            Builder(
              builder: (ctx) => Center(
                child: SaButton.custom(
                  key: const Key('open.createPr'),
                  onPressed: () async {
                    completed = false;
                    result = await showCreatePrDialog(
                      ctx,
                      branch: 'feat/guarded-shell',
                      defaultBaseRef: 'master',
                    );
                    completed = true;
                  },
                  child: const Text('打开 PR 弹窗'),
                ),
              ),
            ),
          ),
        );

        // 1) Pre-filled title & baseRef must be considered clean (no unsaved badge).
        await tester.tap(find.byKey(const Key('open.createPr')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.gitDiff.prTitleField')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsNothing,
        );

        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.gitDiff.prTitleField')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(completed, isTrue);
        expect(result, isNull);
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);

        // 2) Editing PR description marks dirty; Escape prompts; revert clears badge.
        await tester.tap(find.byKey(const Key('open.createPr')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('shell.gitDiff.prBodyField')),
          'Adds GuardedDialogShell across all six dialogs.',
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(
          find.text('Adds GuardedDialogShell across all six dialogs.'),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(completed, isTrue);
        expect(result, isNull);
      },
    );
  });

  group('PlanHooksPanel dialogs guards', () {
    testWidgets(
      '_addCustomHook treats default cwd=project as clean, blocks backdrop, prompts when dirty, and disposes controllers cleanly',
      (tester) async {
        _setDesktopViewport(tester);

        final fake = _GuardedDialogTestTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final plans = PlansBloc(connection: conn);
        addTearDown(() {
          plans.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: plans),
            ],
            child: _wrapForui(PlanHooksPanel(plan: _samplePlan())),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Open clean -> default cwd='project' is clean, no unsaved badge, backdrop ignored, Escape closes.
        await tester.tap(find.byKey(const Key('plans.hooks.addButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.hooks.addId')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsNothing,
        );

        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.hooks.addId')), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.hooks.addId')), findsNothing);
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);

        // 2) Edit cwd away from default -> dirty -> Escape prompts -> keep editing -> discard closes cleanly.
        await tester.tap(find.byKey(const Key('plans.hooks.addButton')));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('plans.hooks.addCwd')),
          'subproject',
        );
        await tester.pump();
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.text('subproject'), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.guardedDialog.closeButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.hooks.addId')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '_addTarget treats default kind=workspace as clean, blocks backdrop, prompts when dirty, and disposes controllers cleanly',
      (tester) async {
        _setDesktopViewport(tester);

        final fake = _GuardedDialogTestTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final plans = PlansBloc(connection: conn);
        addTearDown(() {
          plans.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'admin-token',
          ),
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: plans),
            ],
            child: _wrapForui(PlanHooksPanel(plan: _samplePlan())),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Open clean -> no unsaved badge, backdrop ignored, Escape closes.
        await tester.tap(find.byKey(const Key('plans.targets.addButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.targets.addKey')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsNothing,
        );

        await tester.tapAt(const Offset(10, 10));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.targets.addKey')), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.targets.addKey')), findsNothing);
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);

        // 2) Toggle kind -> dirty -> Escape prompts -> keep editing -> discard closes cleanly.
        await tester.tap(find.byKey(const Key('plans.targets.addButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('plans.targets.addKind.temp')));
        await tester.pumpAndSettle();
        expect(
          find.byKey(const Key('shell.guardedDialog.unsavedBadge')),
          findsOneWidget,
        );

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.targets.addKey')), findsOneWidget);

        await tester.tap(
          find.byKey(const Key('shell.guardedDialog.closeButton')),
        );
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('plans.targets.addKey')), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
