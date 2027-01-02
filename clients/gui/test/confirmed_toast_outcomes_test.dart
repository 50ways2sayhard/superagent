import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/storage/connection_storage.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/core/widgets/action_feedback.dart';
import 'package:superagent_gui/core/widgets/live_status_region.dart';
import 'package:superagent_gui/core/widgets/markdown_message_body.dart';
import 'package:superagent_gui/features/connect/state/connection_bloc.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/stages/cron_stage.dart';
import 'package:superagent_gui/features/main_session/state/main_session_bloc.dart';
import 'package:superagent_gui/features/plans/state/plans_bloc.dart';
import 'package:superagent_gui/features/plans/ui/plan_hooks_panel.dart';
import 'package:superagent_gui/features/shell/state/shell_layout_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_board_cubit.dart';
import 'package:superagent_gui/features/tickets/state/ticket_detail_bloc.dart';
import 'package:superagent_gui/features/tickets/ui/board/board_stage.dart';
import 'package:superagent_gui/features/tickets/ui/detail/right_panel_task_detail.dart';
import 'package:superagent_gui/features/tickets/ui/inspector/ticket_inspector_pane.dart';
import 'package:superagent_gui/features/tickets/ui/shared/ticket_actions.dart';

import 'support/fake_transport.dart';

import 'package:superagent_ui/superagent_ui.dart';

class _ControlledOutcomeTransport extends FakeTransport {
  Future<void> Function(String ticketId, {String? reason})? onCloseTicket;
  Future<void> Function(String ticketId, {String? reason})? onArchiveTicket;
  Future<void> Function(String ticketId)? onUnarchiveTicket;
  Future<List<CronJobView>> Function(CronJobView job, {String? renameFrom})?
  onSaveCronJob;
  Future<List<CronJobView>> Function(String job)? onDeleteCronJob;
  Future<({String triggerId, String job})> Function(String job)?
  onRunCronJobNow;
  Future<void> Function({
    required String targetKind,
    required String targetId,
    int? snoozedUntil,
  })?
  onSetSnooze;
  Future<TicketSummary?> Function(String ticketId)? onStartTicket;
  Future<HookRunLogView> Function(String runId, {int? tailBytes})? onHookRunLog;

  @override
  Future<void> closeTicket({required String ticketId, String? reason}) {
    final handler = onCloseTicket;
    if (handler != null) {
      calls.add('tickets/close:$ticketId');
      return handler(ticketId, reason: reason);
    }
    return super.closeTicket(ticketId: ticketId, reason: reason);
  }

  @override
  Future<void> archiveTicket({required String ticketId, String? reason}) {
    final handler = onArchiveTicket;
    if (handler != null) {
      calls.add('tickets/archive:$ticketId');
      return handler(ticketId, reason: reason);
    }
    return super.archiveTicket(ticketId: ticketId, reason: reason);
  }

  @override
  Future<void> unarchiveTicket({required String ticketId}) {
    final handler = onUnarchiveTicket;
    if (handler != null) {
      calls.add('tickets/unarchive:$ticketId');
      return handler(ticketId);
    }
    return super.unarchiveTicket(ticketId: ticketId);
  }

  @override
  Future<List<CronJobView>> saveCronJob(CronJobView job, {String? renameFrom}) {
    final handler = onSaveCronJob;
    if (handler != null) {
      calls.add('cron/save:${job.job}');
      return handler(job, renameFrom: renameFrom);
    }
    return super.saveCronJob(job, renameFrom: renameFrom);
  }

  @override
  Future<List<CronJobView>> deleteCronJob(String job) {
    final handler = onDeleteCronJob;
    if (handler != null) {
      calls.add('cron/delete:$job');
      return handler(job);
    }
    return super.deleteCronJob(job);
  }

  @override
  Future<({String triggerId, String job})> runCronJobNow(String job) {
    final handler = onRunCronJobNow;
    if (handler != null) {
      calls.add('cron/run-now:$job');
      return handler(job);
    }
    return super.runCronJobNow(job);
  }

  @override
  Future<void> setSnooze({
    required String targetKind,
    required String targetId,
    int? snoozedUntil,
  }) {
    final handler = onSetSnooze;
    if (handler != null) {
      calls.add('snooze:$targetKind:$targetId');
      return handler(
        targetKind: targetKind,
        targetId: targetId,
        snoozedUntil: snoozedUntil,
      );
    }
    return super.setSnooze(
      targetKind: targetKind,
      targetId: targetId,
      snoozedUntil: snoozedUntil,
    );
  }

  @override
  Future<TicketSummary?> startTicket(String ticketId) {
    final handler = onStartTicket;
    if (handler != null) {
      calls.add('tickets/start:$ticketId');
      return handler(ticketId);
    }
    return super.startTicket(ticketId);
  }

  @override
  Future<HookRunLogView> hookRunLog(String runId, {int? tailBytes}) {
    final handler = onHookRunLog;
    if (handler != null) {
      calls.add('hooks/run-log:$runId');
      return handler(runId, tailBytes: tailBytes);
    }
    return super.hookRunLog(runId, tailBytes: tailBytes);
  }
}

void _expectErrorToast(WidgetTester tester, String expectedTextSubstring) {
  final toastFinder = find.byKey(const Key('shell.actionToast'));
  expect(toastFinder, findsOneWidget);
  expect(
    find.descendant(
      of: toastFinder,
      matching: find.byIcon(LucideIcons.triangleAlert),
    ),
    findsOneWidget,
  );
  expect(
    find.descendant(
      of: toastFinder,
      matching: find.byIcon(LucideIcons.circleCheck),
    ),
    findsNothing,
  );
  final liveFinder = find.descendant(
    of: toastFinder,
    matching: find.byType(LiveStatusRegion),
  );
  expect(liveFinder, findsOneWidget);
  final live = tester.widget<LiveStatusRegion>(liveFinder);
  expect(live.kind, LiveStatusKind.alert);
  expect(live.label, contains(expectedTextSubstring));
}

void _expectInfoToast(WidgetTester tester, String expectedTextSubstring) {
  final toastFinder = find.byKey(const Key('shell.actionToast'));
  expect(toastFinder, findsOneWidget);
  expect(
    find.descendant(
      of: toastFinder,
      matching: find.byIcon(LucideIcons.circleCheck),
    ),
    findsOneWidget,
  );
  expect(
    find.descendant(
      of: toastFinder,
      matching: find.byIcon(LucideIcons.triangleAlert),
    ),
    findsNothing,
  );
  final liveFinder = find.descendant(
    of: toastFinder,
    matching: find.byType(LiveStatusRegion),
  );
  expect(liveFinder, findsOneWidget);
  final live = tester.widget<LiveStatusRegion>(liveFinder);
  expect(live.kind, LiveStatusKind.status);
  expect(live.label, contains(expectedTextSubstring));
}

Widget _wrapWithToastApp(
  Widget child, {
  Stopwatch Function()? stopwatchFactory,
}) {
  return MaterialApp(
    theme: ThemeData(extensions: const [AppVisualTokens.light]),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: ActionToastHost(
        stopwatchFactory: stopwatchFactory,
        child: Scaffold(body: child),
      ),
    ),
  );
}

void main() {
  group('TicketDetailBloc confirmed lifecycle outcome nonces', () {
    test('close, archive, and unarchive emit distinct monotonic success and error outcome nonces and stay monotonic across reset', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = _ControlledOutcomeTransport();
      var failClose = false;
      var failArchive = false;
      var failUnarchive = false;

      fake.onCloseTicket = (id, {reason}) async {
        if (failClose) {
          throw const SuperAgentApiException(500, 'close rejected');
        }
      };
      fake.onArchiveTicket = (id, {reason}) async {
        if (failArchive) {
          throw const SuperAgentApiException(500, 'archive rejected');
        }
      };
      fake.onUnarchiveTicket = (id) async {
        if (failUnarchive) {
          throw const SuperAgentApiException(500, 'unarchive rejected');
        }
      };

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

      expect(detail.state.actionOutcomeNonce, 0);
      expect(detail.state.lastActionOutcome, isNull);

      // 1) Close succeeds -> nonce 1
      detail.add(const TicketCloseRequested(ticketId: 'T-101'));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(detail.state.actionOutcomeNonce, 1);
      expect(
        detail.state.lastActionOutcome,
        const TicketActionOutcome.success(
          kind: TicketActionKind.close,
          ticketId: 'T-101',
        ),
      );

      // 2) Close fails -> nonce 2
      failClose = true;
      detail.add(const TicketCloseRequested(ticketId: 'T-101'));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(detail.state.actionOutcomeNonce, 2);
      expect(detail.state.lastActionOutcome?.succeeded, isFalse);
      expect(detail.state.lastActionOutcome?.kind, TicketActionKind.close);
      expect(
        detail.state.lastActionOutcome?.errorMessage,
        contains('close rejected'),
      );

      // 3) Archive succeeds -> nonce 3
      detail.add(const TicketArchiveRequested(ticketId: 'T-101'));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(detail.state.actionOutcomeNonce, 3);
      expect(
        detail.state.lastActionOutcome,
        const TicketActionOutcome.success(
          kind: TicketActionKind.archive,
          ticketId: 'T-101',
        ),
      );

      // 4) Archive fails -> nonce 4
      failArchive = true;
      detail.add(const TicketArchiveRequested(ticketId: 'T-101'));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(detail.state.actionOutcomeNonce, 4);
      expect(detail.state.lastActionOutcome?.succeeded, isFalse);
      expect(detail.state.lastActionOutcome?.kind, TicketActionKind.archive);
      expect(
        detail.state.lastActionOutcome?.errorMessage,
        contains('archive rejected'),
      );

      // 5) Unarchive succeeds -> nonce 5
      detail.add(const TicketUnarchiveRequested(ticketId: 'T-101'));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(detail.state.actionOutcomeNonce, 5);
      expect(
        detail.state.lastActionOutcome,
        const TicketActionOutcome.success(
          kind: TicketActionKind.unarchive,
          ticketId: 'T-101',
        ),
      );

      // 6) Unarchive fails -> nonce 6
      failUnarchive = true;
      detail.add(const TicketUnarchiveRequested(ticketId: 'T-101'));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(detail.state.actionOutcomeNonce, 6);
      expect(detail.state.lastActionOutcome?.succeeded, isFalse);
      expect(detail.state.lastActionOutcome?.kind, TicketActionKind.unarchive);
      expect(
        detail.state.lastActionOutcome?.errorMessage,
        contains('unarchive rejected'),
      );

      // 7) Disconnect reset keeps nonce monotonic and clears stale outcome.
      conn.add(const ConnectionDisconnected());
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(detail.state.actionOutcomeNonce, 6);
      expect(detail.state.lastActionOutcome, isNull);
    });
  });

  group('closeTicketWithGuard & archiveTicketWithUndo confirmed toasts', () {
    testWidgets(
      'withholds toast while in-flight, shows error toast on rejection, and shows confirmed info/undo toasts on success',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledOutcomeTransport();
        Completer<void>? closeCompleter;
        Completer<void>? archiveCompleter;
        Completer<void>? unarchiveCompleter;

        fake.onCloseTicket = (id, {reason}) => closeCompleter!.future;
        fake.onArchiveTicket = (id, {reason}) => archiveCompleter!.future;
        fake.onUnarchiveTicket = (id) => unarchiveCompleter!.future;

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
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        final idleTicket = TicketSummary(
          id: 'T-101',
          shortName: 'Fix login bug',
          title: 'Fix login bug',
          phase: TicketPhase.personAnswer,
          createdAt: 1000,
          updatedAt: 2000,
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
            ],
            child: _wrapWithToastApp(
              TicketActionOutcomeListener(
                child: Builder(
                  builder: (context) => Column(
                    children: [
                      SaButton.custom(
                        key: const Key('test.closeTicket'),
                        onPressed: () => closeTicketWithGuard(
                          context,
                          ticket: idleTicket,
                          ticketId: idleTicket.id,
                        ),
                        child: const Text('Close'),
                      ),
                      SaButton.custom(
                        key: const Key('test.archiveTicket'),
                        onPressed: () => archiveTicketWithUndo(
                          context,
                          ticketId: idleTicket.id,
                        ),
                        child: const Text('Archive'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        // 1) Close in-flight -> NO toast yet.
        closeCompleter = Completer<void>();
        await tester.tap(find.byKey(const Key('test.closeTicket')));
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // Close fails -> error toast, no success toast.
        closeCompleter.completeError(
          const SuperAgentApiException(500, 'Hub 拒绝关闭'),
        );
        await tester.pumpAndSettle();
        _expectErrorToast(tester, 'Hub 拒绝关闭');
        expect(find.textContaining('已结束工单'), findsNothing);

        // 2) Archive in-flight -> NO undo toast yet.
        await tester.tap(find.byKey(const Key('shell.actionToast.dismiss')));
        await tester.pump();
        archiveCompleter = Completer<void>();
        await tester.tap(find.byKey(const Key('test.archiveTicket')));
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // Archive fails -> error toast, no undo toast.
        archiveCompleter.completeError(
          const SuperAgentApiException(500, 'Hub 拒绝归档'),
        );
        await tester.pumpAndSettle();
        _expectErrorToast(tester, 'Hub 拒绝归档');
        expect(find.textContaining('已归档工单'), findsNothing);
        expect(find.byKey(const Key('shell.actionToast.undo')), findsNothing);

        // 3) Archive succeeds -> Undo toast appears, clicking Undo triggers unarchive.
        archiveCompleter = Completer<void>();
        await tester.tap(find.byKey(const Key('test.archiveTicket')));
        await tester.pump();
        archiveCompleter.complete();
        await tester.pumpAndSettle();
        _expectInfoToast(tester, '已归档工单 T-101');
        expect(find.byKey(const Key('shell.actionToast.undo')), findsOneWidget);

        unarchiveCompleter = Completer<void>();
        await tester.tap(find.byKey(const Key('shell.actionToast.undo')));
        await tester.pump();
        unarchiveCompleter.complete();
        await tester.pumpAndSettle();
        _expectInfoToast(tester, '已取消归档工单 T-101');
      },
    );

    testWidgets(
      'requires destructive confirmation before closing or archiving pending-approval tickets, while normal personReview proceeds immediately',
      (tester) async {
        final fake = _ControlledOutcomeTransport();
        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);

        addTearDown(() {
          detail.close();
          board.close();
          conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        const pendingApproval = TicketSummary(
          id: 'T-pa-1',
          shortName: 'Gateway rate limit',
          title: 'Gateway rate limit',
          phase: TicketPhase.personReview,
          statusReason: 'pending_approval',
        );
        const normalReview = TicketSummary(
          id: 'T-nr-1',
          shortName: 'Refactor auth',
          title: 'Refactor auth',
          phase: TicketPhase.personReview,
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
            ],
            child: _wrapWithToastApp(
              TicketActionOutcomeListener(
                child: Builder(
                  builder: (context) => Column(
                    children: [
                      SaButton.custom(
                        key: const Key('test.closePending'),
                        onPressed: () => closeTicketWithGuard(
                          context,
                          ticket: pendingApproval,
                          ticketId: pendingApproval.id,
                          reason: 'closed',
                        ),
                        child: const Text('Close Pending'),
                      ),
                      SaButton.custom(
                        key: const Key('test.archivePending'),
                        onPressed: () => archiveTicketWithUndo(
                          context,
                          ticket: pendingApproval,
                          ticketId: pendingApproval.id,
                          reason: 'closed',
                        ),
                        child: const Text('Archive Pending'),
                      ),
                      SaButton.custom(
                        key: const Key('test.closeNormal'),
                        onPressed: () => closeTicketWithGuard(
                          context,
                          ticket: normalReview,
                          ticketId: normalReview.id,
                          reason: 'approved',
                        ),
                        child: const Text('Close Normal'),
                      ),
                      SaButton.custom(
                        key: const Key('test.archiveNormal'),
                        onPressed: () => archiveTicketWithUndo(
                          context,
                          ticket: normalReview,
                          ticketId: normalReview.id,
                          reason: 'approved',
                        ),
                        child: const Text('Archive Normal'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );

        // 1) Closing pending-approval ticket opens destructive confirm dialog.
        await tester.tap(find.byKey(const Key('test.closePending')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.text('确定直接结束待审批工单？'), findsOneWidget);
        expect(find.textContaining('直接结束不会审批或执行该提案'), findsOneWidget);
        final closeConfirmBtn = tester.widget<SaButton>(
          find.byKey(const Key('shell.confirmDialog.confirm')),
        );
        expect(closeConfirmBtn.variant, SaButtonVariant.destructive);

        // Cancelling does not dispatch close.
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(fake.calls, isNot(contains('close:T-pa-1')));

        // Confirming dispatches close.
        await tester.tap(find.byKey(const Key('test.closePending')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('close:T-pa-1'));

        // 2) Archiving pending-approval ticket opens destructive confirm dialog.
        await tester.tap(find.byKey(const Key('test.archivePending')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.text('确定直接归档待审批工单？'), findsOneWidget);
        expect(find.textContaining('归档不会审批或执行该提案'), findsOneWidget);
        final archiveConfirmBtn = tester.widget<SaButton>(
          find.byKey(const Key('shell.confirmDialog.confirm')),
        );
        expect(archiveConfirmBtn.variant, SaButtonVariant.destructive);

        // Cancelling does not dispatch archive.
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(fake.calls, isNot(contains('archive:T-pa-1')));

        // Confirming dispatches archive.
        await tester.tap(find.byKey(const Key('test.archivePending')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('archive:T-pa-1'));

        // 3) Normal personReview ticket closes & archives without a dialog.
        await tester.tap(find.byKey(const Key('test.closeNormal')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(fake.calls, contains('close:T-nr-1'));

        await tester.tap(find.byKey(const Key('test.archiveNormal')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(fake.calls, contains('archive:T-nr-1'));
      },
    );
  });

  group('GovernanceBloc & CronStage confirmed feedback and safe rename', () {
    test('GovernanceBloc sets lastSaveTargetId on cron.save, cron.delete, and cron.run outcomes', () async {
      SharedPreferences.setMockInitialValues({});
      final storage = ConnectionStorage(await SharedPreferences.getInstance());
      final fake = _ControlledOutcomeTransport();
      var failSave = false;
      var failDelete = false;
      var failRun = false;

      fake.onSaveCronJob = (job, {renameFrom}) async {
        if (failSave) throw const SuperAgentApiException(500, 'save boom');
        return [job];
      };
      fake.onDeleteCronJob = (job) async {
        if (failDelete) {
          throw const SuperAgentApiException(500, 'delete boom');
        }
        return const [];
      };
      fake.onRunCronJobNow = (job) async {
        if (failRun) throw const SuperAgentApiException(500, 'run boom');
        return (triggerId: 'trig-1', job: job);
      };

      final conn = ConnectionBloc(
        clientFactory: ({required baseUrl, required token}) => fake,
        storage: storage,
      );
      final gov = GovernanceBloc(connection: conn);
      addTearDown(() async {
        await gov.close();
        await conn.close();
      });

      conn.add(
        const ConnectionRequested(
          hubUrl: 'http://127.0.0.1:7788',
          token: 'tok-alice',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 25));

      const job = CronJobView(
        job: 'nightly-audit',
        enabled: true,
        at: ['09:00'],
        prompt: 'Run audit',
      );

      gov.add(const GovernanceCronJobSaved(job: job));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(gov.state.lastSaveAction, 'cron.save');
      expect(gov.state.lastSaveTargetId, 'nightly-audit');

      failSave = true;
      gov.add(const GovernanceCronJobSaved(job: job));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(gov.state.lastSaveAction, 'cron.save');
      expect(gov.state.lastSaveTargetId, 'nightly-audit');

      gov.add(const GovernanceCronJobRunNow('nightly-audit'));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(gov.state.lastSaveAction, 'cron.run');
      expect(gov.state.lastSaveTargetId, 'nightly-audit');

      failRun = true;
      gov.add(const GovernanceCronJobRunNow('nightly-audit'));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(gov.state.lastSaveAction, 'cron.run');
      expect(gov.state.lastSaveTargetId, 'nightly-audit');

      gov.add(const GovernanceCronJobDeleted('nightly-audit'));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(gov.state.lastSaveAction, 'cron.delete');
      expect(gov.state.lastSaveTargetId, 'nightly-audit');

      failDelete = true;
      gov.add(const GovernanceCronJobDeleted('nightly-audit'));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(gov.state.lastSaveAction, 'cron.delete');
      expect(gov.state.lastSaveTargetId, 'nightly-audit');
    });

    testWidgets(
      'CronStage Run Now waits for saveSuccessNonce/saveErrorNonce and never emits premature toasts',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledOutcomeTransport()
          ..currentCronJobs = const [
            CronJobView(
              job: 'daily-digest',
              enabled: true,
              at: ['09:00'],
              prompt: 'Summarize PRs',
            ),
          ];
        Completer<({String triggerId, String job})>? runCompleter;
        fake.onRunCronJobNow = (job) => runCompleter!.future;

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final gov = GovernanceBloc(connection: conn);
        final scrollCtrl = ScrollController();

        addTearDown(() async {
          scrollCtrl.dispose();
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapWithToastApp(
              BlocBuilder<GovernanceBloc, GovernanceState>(
                builder: (context, govState) => CronStage(
                  conn: conn.state,
                  gov: govState,
                  scrollController: scrollCtrl,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) Tap list Run Now -> confirm dialog -> no toast while in-flight.
        runCompleter = Completer<({String triggerId, String job})>();
        await tester.tap(
          find.byKey(const Key('shell.cron.runNow.daily-digest')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // Complete with error -> error toast renders.
        runCompleter.completeError(
          const SuperAgentApiException(500, 'Cron 触发失败'),
        );
        await tester.pumpAndSettle();
        _expectErrorToast(tester, 'Cron 触发失败');

        // 2) Open detail view and tap editor Run Now -> confirm dialog -> no toast while in-flight.
        await tester.tap(find.byKey(const Key('shell.actionToast.dismiss')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('shell.cron.item.daily-digest')));
        await tester.pumpAndSettle();
        runCompleter = Completer<({String triggerId, String job})>();
        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.editorRunNow')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.editorRunNow')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // Complete with success -> confirmed info toast renders.
        runCompleter.complete((triggerId: 'trig-9', job: 'daily-digest'));
        await tester.pumpAndSettle();
        _expectInfoToast(tester, '已触发定时任务：daily-digest');
      },
    );

    testWidgets(
      'CronStage preserves _selectedJobName on failed rename so Delete and Run Now still target the existing job',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledOutcomeTransport()
          ..currentCronJobs = const [
            CronJobView(
              job: 'daily-digest',
              enabled: true,
              at: ['09:00'],
              prompt: 'Summarize PRs',
            ),
          ];
        var rejectSave = true;
        fake.onSaveCronJob = (job, {renameFrom}) async {
          if (rejectSave) {
            throw const SuperAgentApiException(409, '任务名已存在');
          }
          fake.currentCronJobs = [job];
          return fake.currentCronJobs;
        };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final gov = GovernanceBloc(connection: conn);
        final scrollCtrl = ScrollController();

        addTearDown(() async {
          scrollCtrl.dispose();
          await gov.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        await tester.binding.setSurfaceSize(const Size(1280, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: gov),
            ],
            child: _wrapWithToastApp(
              BlocBuilder<GovernanceBloc, GovernanceState>(
                builder: (context, govState) => CronStage(
                  conn: conn.state,
                  gov: govState,
                  scrollController: scrollCtrl,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Enter detail view for daily-digest.
        await tester.tap(find.byKey(const Key('shell.cron.item.daily-digest')));
        await tester.pumpAndSettle();

        // Attempt to rename daily-digest -> renamed-digest, which fails.
        await tester.enterText(
          find.byKey(const Key('shell.cron.nameField')),
          'renamed-digest',
        );
        await tester.pump();
        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.saveButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.saveButton')));
        await tester.pumpAndSettle();

        _expectErrorToast(tester, '任务名已存在');
        expect(find.text('编辑定时任务 · daily-digest'), findsOneWidget);

        // Subsequent Run Now from editor must still target daily-digest.
        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.editorRunNow')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.editorRunNow')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(fake.calls, contains('cron/run-now:daily-digest'));
        expect(fake.calls, isNot(contains('cron/run-now:renamed-digest')));

        // Subsequent Delete from editor must still target daily-digest.
        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.deleteButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.deleteButton')));
        await tester.pumpAndSettle();
        expect(find.text('删除定时任务「daily-digest」？'), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();

        // Now allow rename to succeed -> _selectedJobName updates to renamed-digest.
        rejectSave = false;
        await tester.ensureVisible(
          find.byKey(const Key('shell.cron.saveButton')),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.cron.saveButton')));
        await tester.pumpAndSettle();
        _expectInfoToast(tester, '已保存定时任务：renamed-digest');
        expect(find.text('编辑定时任务 · renamed-digest'), findsOneWidget);
      },
    );
  });

  group('Work failure handlers render ActionToastSeverity.error', () {
    testWidgets(
      'BoardStage snooze and backlog start failures show alert error toasts',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledOutcomeTransport()
          ..currentTickets = [
            TicketSummary(
              id: 'T-person',
              shortName: 'Needs person',
              title: 'Needs person',
              phase: TicketPhase.personAnswer,
              createdAt: 1000,
              updatedAt: 2000,
            ),
            TicketSummary(
              id: 'T-backlog',
              shortName: 'Backlog task',
              title: 'Backlog task',
              phase: TicketPhase.idle,
              statusReason: 'backlog',
              createdAt: 1000,
              updatedAt: 2000,
            ),
          ];
        fake.onSetSnooze =
            ({required targetKind, required targetId, snoozedUntil}) async {
              throw const SuperAgentApiException(500, 'snooze endpoint down');
            };
        fake.onStartTicket = (ticketId) async {
          throw const SuperAgentApiException(500, 'start backlog failed');
        };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final gov = GovernanceBloc(connection: conn);
        final plans = PlansBloc(connection: conn);
        final layout = ShellLayoutCubit(storage: storage);
        final scrollCtrl = ScrollController();

        addTearDown(() async {
          scrollCtrl.dispose();
          await layout.close();
          await plans.close();
          await gov.close();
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
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 40)),
        );
        await tester.runAsync(
          () => board.refresh(conn.currentSession.repositories!.tickets),
        );
        await tester.pump();
        expect(board.state.tickets, hasLength(2));

        await tester.binding.setSurfaceSize(const Size(1440, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: plans),
              BlocProvider.value(value: layout),
            ],
            child: _wrapWithToastApp(
              BlocBuilder<TicketBoardCubit, TicketBoardState>(
                builder: (context, boardState) => BoardStage(
                  board: boardState,
                  gov: gov.state,
                  scrollController: scrollCtrl,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Trigger snooze 4h failure on T-person.
        await tester.tap(
          find.byKey(const Key('shell.ticketTile.snoozeTrigger.T-person')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.ticketTile.snooze.4h.T-person')),
        );
        await tester.pumpAndSettle();
        _expectErrorToast(tester, 'snooze endpoint down');

        // Dismiss and trigger backlog start failure on T-backlog.
        await tester.tap(find.byKey(const Key('shell.actionToast.dismiss')));
        await tester.pump();
        final startBtn = find.byKey(const Key('shell.board.start.T-backlog'));
        await tester.ensureVisible(startBtn);
        await tester.tap(startBtn);
        await tester.pumpAndSettle();
        _expectErrorToast(tester, 'start backlog failed');
      },
    );

    testWidgets(
      'TicketInspectorPane PR link launch failure and snooze failure show alert error toasts',
      (tester) async {
        const urlChannel = MethodChannel('plugins.flutter.io/url_launcher');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(urlChannel, (call) async => false);
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(urlChannel, null);
        });

        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledOutcomeTransport();
        fake.onSetSnooze =
            ({required targetKind, required targetId, snoozedUntil}) async {
              throw const SuperAgentApiException(500, 'inspector snooze boom');
            };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final gov = GovernanceBloc(connection: conn);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );
        final layout = ShellLayoutCubit(storage: storage);

        addTearDown(() async {
          await layout.close();
          await mainSession.close();
          await gov.close();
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
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        final selected = TicketSummary(
          id: 'T-pr',
          shortName: 'PR ticket',
          title: 'PR ticket',
          phase: TicketPhase.personAnswer,
          createdAt: 1000,
          updatedAt: 2000,
          follows: const [
            FollowedLink(
              url: 'https://github.com/org/repo/pull/42',
              closed: false,
            ),
          ],
        );

        await tester.binding.setSurfaceSize(const Size(1200, 900));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: mainSession),
              BlocProvider.value(value: layout),
            ],
            child: _wrapWithToastApp(
              TicketInspectorPane(
                inspectorTab: layout.state.inspectorTab,
                monoFontFamily: layout.state.monoFontFamily,
                monoFontSize: layout.state.monoFontSize,
                gov: gov.state,
                detail: TicketDetailState(
                  openTicketId: selected.id,
                  ticket: selected,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1) PR link launch fails -> error toast.
        await tester.tap(find.byKey(const Key('shell.rightPanel.prLink.0')));
        await tester.pumpAndSettle();
        _expectErrorToast(
          tester,
          '无法打开外部链接：https://github.com/org/repo/pull/42',
        );

        // 2) Snooze fails -> error toast.
        await tester.tap(find.byKey(const Key('shell.actionToast.dismiss')));
        await tester.pump();
        await tester.tap(
          find.byKey(const Key('shell.ticketInspector.snoozeTrigger.T-pr')),
        );
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('shell.ticketInspector.snooze.4h.T-pr')),
        );
        await tester.pumpAndSettle();
        _expectErrorToast(tester, 'inspector snooze boom');
      },
    );

    testWidgets(
      'RightPanelTaskDetail backlog start failure shows alert error toast',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledOutcomeTransport();
        fake.onStartTicket = (ticketId) async {
          throw const SuperAgentApiException(500, 'detail backlog start boom');
        };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final board = TicketBoardCubit(connection: conn);
        final detail = TicketDetailBloc(connection: conn, board: board);
        final gov = GovernanceBloc(connection: conn);
        final mainSession = MainSessionBloc(
          connection: conn,
          board: board,
          detail: detail,
        );

        addTearDown(() async {
          await mainSession.close();
          await gov.close();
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
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        final ticket = TicketSummary(
          id: 'T-bg-1',
          shortName: 'Queued task',
          title: 'Queued task',
          phase: TicketPhase.idle,
          statusReason: 'backlog',
          createdAt: 1000,
          updatedAt: 2000,
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: board),
              BlocProvider.value(value: detail),
              BlocProvider.value(value: gov),
              BlocProvider.value(value: mainSession),
            ],
            child: _wrapWithToastApp(
              RightPanelTaskDetail(
                ticket: ticket,
                detail: TicketDetailState(
                  openTicketId: ticket.id,
                  ticket: ticket,
                ),
                session: mainSession.state,
                gov: gov.state,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.byKey(const Key('shell.rightPanel.start.T-bg-1')),
        );
        await tester.pumpAndSettle();
        _expectErrorToast(tester, 'detail backlog start boom');
      },
    );

    testWidgets(
      'PlanHooksPanel hook log read failure shows alert error toast',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final storage = ConnectionStorage(
          await SharedPreferences.getInstance(),
        );
        final fake = _ControlledOutcomeTransport();
        fake.onHookRunLog = (runId, {tailBytes}) async {
          throw const SuperAgentApiException(500, 'hook log unavailable');
        };

        final conn = ConnectionBloc(
          clientFactory: ({required baseUrl, required token}) => fake,
          storage: storage,
        );
        final plans = PlansBloc(connection: conn);

        addTearDown(() async {
          await plans.close();
          await conn.close();
        });

        conn.add(
          const ConnectionRequested(
            hubUrl: 'http://127.0.0.1:7788',
            token: 'tok-alice',
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        const plan = PlanDetailView(
          id: 7,
          slug: 'p-7',
          title: 'Release Plan',
          status: PlanStatus.executing,
          createdAt: 1000,
          updatedAt: 2000,
          hookRuns: [
            HookRunView(
              id: 'run-42',
              hookId: 'verify-hook',
              hookName: 'Verify Hook',
              sourceScope: 'plan',
              event: 'plan.completed',
              entityId: 'plan:7',
              command: 'echo verify',
              cwd: 'project',
              status: 'failed',
              logPath: '/tmp/hook.log',
              startedAt: 1000,
            ),
          ],
        );

        await tester.pumpWidget(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: conn),
              BlocProvider.value(value: plans),
            ],
            child: _wrapWithToastApp(const PlanHooksPanel(plan: plan)),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('日志'));
        await tester.pumpAndSettle();
        _expectErrorToast(tester, 'hook log unavailable');
      },
    );

    testWidgets(
      'MarkdownMessageBody external link failure shows alert error toast',
      (tester) async {
        const urlChannel = MethodChannel('plugins.flutter.io/url_launcher');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(urlChannel, (call) async => false);
        addTearDown(() {
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(urlChannel, null);
        });

        await tester.pumpWidget(
          _wrapWithToastApp(
            const Padding(
              padding: EdgeInsets.all(16),
              child: MarkdownMessageBody(
                data: 'See [Release Docs](https://example.com/release)',
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(
          find.textContaining('Release Docs', findRichText: true),
        );
        await tester.pumpAndSettle();
        _expectErrorToast(tester, '无法打开链接：https://example.com/release');
      },
    );
  });

  group('ActionToastHost persistence, pause on hover/focus, and Escape dismissal', () {
    testWidgets(
      'showUndo stays persistent past 6 seconds until action, dismiss tap, Escape, or replacement',
      (tester) async {
        late ActionToastController toastCtrl;
        var undoCount = 0;

        await tester.pumpWidget(
          _wrapWithToastApp(
            Builder(
              builder: (context) {
                toastCtrl = ActionToastScope.of(context);
                return const SizedBox.expand();
              },
            ),
          ),
        );

        // 1) Action activation dismisses after persisting past 6s.
        toastCtrl.showUndo(message: '已归档工单 T-1', onUndo: () => undoCount++);
        await tester.pump();
        await tester.pump(const Duration(seconds: 10));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.actionToast.undo')));
        await tester.pump();
        expect(undoCount, 1);
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // 2) Dismiss button closes persistent undo toast.
        toastCtrl.showUndo(message: '已归档工单 T-2', onUndo: () {});
        await tester.pump();
        await tester.pump(const Duration(seconds: 10));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.tap(find.byKey(const Key('shell.actionToast.dismiss')));
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // 3) Escape dismisses when focus is inside the toast.
        toastCtrl.showUndo(message: '已归档工单 T-3', onUndo: () {});
        await tester.pump();
        await tester.pump(const Duration(seconds: 10));
        final dismissFocus = Focus.of(
          tester.element(find.byKey(const Key('shell.actionToast.dismiss'))),
        );
        dismissFocus.requestFocus();
        await tester.pump();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // 4) Replacement swaps persistent undo toast cleanly.
        toastCtrl.showUndo(message: '已归档工单 T-4', onUndo: () {});
        await tester.pump();
        await tester.pump(const Duration(seconds: 10));
        expect(find.text('已归档工单 T-4'), findsOneWidget);
        toastCtrl.showInfo('已替换为信息提示');
        await tester.pump();
        expect(find.text('已归档工单 T-4'), findsNothing);
        expect(find.text('已替换为信息提示'), findsOneWidget);
        await tester.pump(const Duration(seconds: 4));
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);
      },
    );

    testWidgets(
      'showError with onRetry stays persistent past 6 seconds while non-actionable showError still auto-dismisses after 6 seconds',
      (tester) async {
        late ActionToastController toastCtrl;
        var retried = false;

        await tester.pumpWidget(
          _wrapWithToastApp(
            Builder(
              builder: (context) {
                toastCtrl = ActionToastScope.of(context);
                return const SizedBox.expand();
              },
            ),
          ),
        );

        // Retryable error toast stays visible past 6s until retry is activated.
        toastCtrl.showError('同步失败，请重试', onRetry: () => retried = true);
        await tester.pump();
        await tester.pump(const Duration(seconds: 12));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        expect(
          find.byKey(const Key('shell.actionToast.retry')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('shell.actionToast.retry')));
        await tester.pump();
        expect(retried, isTrue);
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // Retryable error toast with explicit duration respects that duration.
        toastCtrl.showError(
          '限时重试失败',
          onRetry: () {},
          duration: const Duration(seconds: 3),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // Non-actionable error toast defaults to 6s auto-dismiss.
        toastCtrl.showError('一般错误提示');
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);
      },
    );

    testWidgets(
      'timed toasts pause on pointer hover, resume with remaining time on exit, and defer timer on replacement while hovered',
      (tester) async {
        late ActionToastController toastCtrl;

        await tester.pumpWidget(
          _wrapWithToastApp(
            Builder(
              builder: (context) {
                toastCtrl = ActionToastScope.of(context);
                return const SizedBox.expand();
              },
            ),
            stopwatchFactory: tester.binding.clock.stopwatch,
          ),
        );

        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);

        toastCtrl.showInfo('已保存配置');
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);

        // Let 2 seconds of the 4-second info timeout elapse.
        await tester.pump(const Duration(seconds: 2));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);

        // Hover over toast -> pauses countdown indefinitely.
        final toastCenter = tester.getCenter(
          find.byKey(const Key('shell.actionToast')),
        );
        await mouse.moveTo(toastCenter);
        await tester.pump();
        await tester.pump(const Duration(seconds: 10));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);

        // Replacing the toast while pointer remains hovered does not start the new timer until exit.
        toastCtrl.showInfo('新的定时提示', duration: const Duration(seconds: 3));
        await tester.pump();
        expect(find.text('新的定时提示'), findsOneWidget);
        await tester.pump(const Duration(seconds: 10));
        expect(find.text('新的定时提示'), findsOneWidget);

        // Moving pointer away resumes the full 3s countdown.
        await mouse.moveTo(Offset.zero);
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        expect(find.text('新的定时提示'), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // Verify partial remaining time resumes accurately after hover exit.
        toastCtrl.showInfo('部分剩余时间提示');
        await tester.pump();
        await tester.pump(const Duration(seconds: 2));
        await mouse.moveTo(
          tester.getCenter(find.byKey(const Key('shell.actionToast'))),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 8));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await mouse.moveTo(Offset.zero);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);
      },
    );

    testWidgets(
      'timed toasts pause on keyboard focus, resume on blur, scope Escape to toast focus, and cancel timers cleanly on dispose',
      (tester) async {
        late ActionToastController toastCtrl;
        final outsideFocus = FocusNode();
        addTearDown(outsideFocus.dispose);

        await tester.pumpWidget(
          _wrapWithToastApp(
            Builder(
              builder: (context) {
                toastCtrl = ActionToastScope.of(context);
                return TextField(focusNode: outsideFocus);
              },
            ),
            stopwatchFactory: tester.binding.clock.stopwatch,
          ),
        );

        outsideFocus.requestFocus();
        await tester.pump();
        expect(outsideFocus.hasFocus, isTrue);

        // Show timed undo toast -> must NOT steal focus.
        toastCtrl.showUndo(
          message: '限时撤销提示',
          onUndo: () {},
          duration: const Duration(seconds: 4),
        );
        await tester.pump();
        expect(outsideFocus.hasFocus, isTrue);

        // Pressing Escape while focus is outside the toast must NOT dismiss it.
        await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);

        // Advance 2s, then focus the toast's undo button -> timer pauses.
        await tester.pump(const Duration(seconds: 2));
        final undoFocus = Focus.of(
          tester.element(find.byKey(const Key('shell.actionToast.undo'))),
        );
        undoFocus.requestFocus();
        await tester.pump();
        await tester.pump(const Duration(seconds: 10));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);

        // Also hover while focused; leaving hover alone must keep timer paused while still focused.
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: Offset.zero);
        addTearDown(mouse.removePointer);
        await mouse.moveTo(
          tester.getCenter(find.byKey(const Key('shell.actionToast'))),
        );
        await tester.pump();
        await mouse.moveTo(Offset.zero);
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);

        // Move focus back outside -> resumes remaining 2s countdown.
        outsideFocus.requestFocus();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.pump(const Duration(seconds: 1));
        expect(find.byKey(const Key('shell.actionToast')), findsNothing);

        // Dispose while a timed toast is active cancels pending timers cleanly.
        toastCtrl.showInfo('待销毁提示');
        await tester.pump();
        expect(find.byKey(const Key('shell.actionToast')), findsOneWidget);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  });
}
