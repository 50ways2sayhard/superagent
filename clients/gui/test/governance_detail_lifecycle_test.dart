import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:superagent_gui/core/platform/system_fonts.dart';
import 'package:superagent_gui/core/theme/app_visual_tokens.dart';
import 'package:superagent_gui/features/governance/ui/shared/governance_detail_lifecycle.dart';
import 'package:superagent_gui/features/governance/ui/shared/governance_unsaved_guard.dart';
import 'package:superagent_ui/superagent_ui.dart';

Widget _wrapForui(Widget child) {
  return MaterialApp(
    theme: ThemeData.light().copyWith(
      extensions: const [AppVisualTokens.light],
    ),
    home: AppTheme(
      data: systemCjkLightDesktopTheme,
      child: Scaffold(body: child),
    ),
  );
}

class _DirtyGuardTestHarness extends StatefulWidget {
  final bool isDirty;
  final VoidCallback onBack;
  final ValueChanged<GovernanceDetailDirtyGuard>? onGuardCreated;

  const _DirtyGuardTestHarness({
    required this.isDirty,
    required this.onBack,
    this.onGuardCreated,
  });

  @override
  State<_DirtyGuardTestHarness> createState() => _DirtyGuardTestHarnessState();
}

class _DirtyGuardTestHarnessState extends State<_DirtyGuardTestHarness> {
  late final GovernanceDetailDirtyGuard _guard = GovernanceDetailDirtyGuard(
    isDirty: () => widget.isDirty,
    leaveTitle: '放弃未保存的设置？',
    leaveDescription: '离开后将丢失。',
    backTitle: '放弃未保存的设置？',
    backDescription: '返回后将丢失。',
  );

  @override
  void initState() {
    super.initState();
    widget.onGuardCreated?.call(_guard);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _guard.attach(context);
  }

  @override
  void dispose() {
    _guard.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SaButton.custom(
      key: const Key('test.backButton'),
      onPressed: () => _guard.handleBack(context, onBack: widget.onBack),
      child: const Text('Back'),
    );
  }
}

void main() {
  group('GovernanceDetailSaveTracker', () {
    test('reloads and clears pending on matching scoped success nonce', () {
      final tracker = GovernanceDetailSaveTracker(
        expectedAction: 'integration.save',
      );
      tracker.beginSave(targetId: 'mcp-1', successNonce: 2, errorNonce: 0);
      expect(tracker.isPending, isTrue);

      final outcome = tracker.handleUpdate(
        saveSuccessNonce: 3,
        saveErrorNonce: 0,
        lastSaveAction: 'integration.save',
        lastSaveTargetId: 'mcp-1',
      );

      expect(outcome, GovernanceSaveUpdateOutcome.reload);
      expect(tracker.isPending, isFalse);
      expect(tracker.pendingTargetId, isNull);
    });

    test('ignores unrelated concurrent success mutations and reloads on matching completion', () {
      final tracker = GovernanceDetailSaveTracker(
        expectedAction: 'integration.save',
      );
      tracker.beginSave(targetId: 'mcp-1', successNonce: 1, errorNonce: 0);

      // Background reload with no nonce advancement must be ignored.
      expect(
        tracker.handleUpdate(
          saveSuccessNonce: 1,
          saveErrorNonce: 0,
          fallbackPayloadChanged: true,
        ),
        GovernanceSaveUpdateOutcome.none,
      );
      expect(tracker.isPending, isTrue);

      // Unrelated action advances successNonce.
      expect(
        tracker.handleUpdate(
          saveSuccessNonce: 2,
          saveErrorNonce: 0,
          lastSaveAction: 'cron.run',
          lastSaveTargetId: 'daily-standup',
        ),
        GovernanceSaveUpdateOutcome.none,
      );
      expect(tracker.isPending, isTrue);

      // Unrelated target with same action advances successNonce.
      expect(
        tracker.handleUpdate(
          saveSuccessNonce: 3,
          saveErrorNonce: 0,
          lastSaveAction: 'integration.save',
          lastSaveTargetId: 'mcp-other',
        ),
        GovernanceSaveUpdateOutcome.none,
      );
      expect(tracker.isPending, isTrue);

      // Matching save finally succeeds.
      expect(
        tracker.handleUpdate(
          saveSuccessNonce: 4,
          saveErrorNonce: 0,
          lastSaveAction: 'integration.save',
          lastSaveTargetId: 'mcp-1',
        ),
        GovernanceSaveUpdateOutcome.reload,
      );
      expect(tracker.isPending, isFalse);
    });

    test('ignores unrelated errors and clears pending on repeated matching offline failures', () {
      final tracker = GovernanceDetailSaveTracker(
        expectedAction: 'integration.save',
      );
      tracker.beginSave(targetId: 'plugin-1', successNonce: 0, errorNonce: 0);

      // Unrelated error advances errorNonce without clearing pending.
      expect(
        tracker.handleUpdate(
          saveSuccessNonce: 0,
          saveErrorNonce: 1,
          lastSaveAction: 'integration.save',
          lastSaveTargetId: 'plugin-other',
          saveError: 'other error',
        ),
        GovernanceSaveUpdateOutcome.none,
      );
      expect(tracker.isPending, isTrue);

      // Matching offline failure clears pending and preserves edits.
      expect(
        tracker.handleUpdate(
          saveSuccessNonce: 0,
          saveErrorNonce: 2,
          lastSaveAction: 'integration.save',
          lastSaveTargetId: 'plugin-1',
          saveError: '尚未连接 Hub',
        ),
        GovernanceSaveUpdateOutcome.failed,
      );
      expect(tracker.isPending, isFalse);

      // Repeated offline save with identical error string also clears cleanly.
      tracker.beginSave(targetId: 'plugin-1', successNonce: 0, errorNonce: 2);
      expect(
        tracker.handleUpdate(
          saveSuccessNonce: 0,
          saveErrorNonce: 3,
          lastSaveAction: 'integration.save',
          lastSaveTargetId: 'plugin-1',
          previousSaveError: '尚未连接 Hub',
          saveError: '尚未连接 Hub',
        ),
        GovernanceSaveUpdateOutcome.failed,
      );
      expect(tracker.isPending, isFalse);

      // Later success nonce does NOT reload because pending was cleared.
      expect(
        tracker.handleUpdate(
          saveSuccessNonce: 1,
          saveErrorNonce: 3,
          lastSaveAction: 'integration.save',
          lastSaveTargetId: 'plugin-1',
        ),
        GovernanceSaveUpdateOutcome.none,
      );
    });

    test('tracks rename/create targetId and supports clean external reload for cron', () {
      final tracker = GovernanceDetailSaveTracker(
        expectedAction: 'cron.save',
        allowNullTargetId: true,
        reloadWhenClean: true,
      );

      // Clean external cron.save reloads when form is not dirty.
      expect(
        tracker.handleUpdate(
          oldSaveSuccessNonce: 0,
          saveSuccessNonce: 1,
          saveErrorNonce: 0,
          lastSaveAction: 'cron.save',
          lastSaveTargetId: 'daily-standup',
          isDirty: false,
        ),
        GovernanceSaveUpdateOutcome.reload,
      );

      // External cron.save does NOT reload when form is dirty.
      expect(
        tracker.handleUpdate(
          oldSaveSuccessNonce: 1,
          saveSuccessNonce: 2,
          saveErrorNonce: 0,
          lastSaveAction: 'cron.save',
          lastSaveTargetId: 'weekly-report',
          isDirty: true,
        ),
        GovernanceSaveUpdateOutcome.none,
      );

      // Rename save tracks the new job name as pending target.
      tracker.beginSave(
        targetId: 'renamed-job',
        successNonce: 2,
        errorNonce: 0,
      );
      expect(
        tracker.handleUpdate(
          oldSaveSuccessNonce: 2,
          saveSuccessNonce: 3,
          saveErrorNonce: 0,
          lastSaveAction: 'cron.save',
          lastSaveTargetId: 'other-job',
          isDirty: true,
        ),
        GovernanceSaveUpdateOutcome.none,
      );
      expect(tracker.isPending, isTrue);

      expect(
        tracker.handleUpdate(
          oldSaveSuccessNonce: 3,
          saveSuccessNonce: 4,
          saveErrorNonce: 0,
          lastSaveAction: 'cron.save',
          lastSaveTargetId: 'renamed-job',
          isDirty: true,
        ),
        GovernanceSaveUpdateOutcome.reload,
      );
      expect(tracker.isPending, isFalse);
    });

    test('reset prevents stale save completion from reloading new entity', () {
      final tracker = GovernanceDetailSaveTracker(expectedAction: 'cron.save');
      tracker.beginSave(targetId: 'job-a', successNonce: 1, errorNonce: 0);
      tracker.reset();

      expect(tracker.isPending, isFalse);
      expect(
        tracker.handleUpdate(
          oldSaveSuccessNonce: 1,
          saveSuccessNonce: 2,
          saveErrorNonce: 0,
          lastSaveAction: 'cron.save',
          lastSaveTargetId: 'job-a',
          isDirty: true,
        ),
        GovernanceSaveUpdateOutcome.none,
      );
    });

    test('standalone widget-test fallback works when nonces are omitted', () {
      final tracker = GovernanceDetailSaveTracker(
        expectedAction: 'integration.save',
      );
      tracker.beginSave(targetId: 'mcp-1');

      expect(
        tracker.handleUpdate(fallbackPayloadChanged: true),
        GovernanceSaveUpdateOutcome.reload,
      );
      expect(tracker.isPending, isFalse);

      // Standalone error clears pending without reloading.
      tracker.beginSave(targetId: 'mcp-1');
      expect(
        tracker.handleUpdate(
          fallbackPayloadChanged: false,
          wasBusy: true,
          isBusy: false,
          previousSaveError: null,
          saveError: 'save failed',
        ),
        GovernanceSaveUpdateOutcome.failed,
      );
      expect(tracker.isPending, isFalse);
    });
  });

  group('GovernanceDetailDirtyGuard', () {
    testWidgets(
      'registers in GovernanceEditorGuardScope, updates on dispose, and guards dirty back',
      (tester) async {
        final registry = GovernanceEditorDirtyRegistry();
        var backCalls = 0;
        GovernanceDetailDirtyGuard? guard;

        await tester.pumpWidget(
          _wrapForui(
            GovernanceEditorGuardScope(
              registry: registry,
              child: _DirtyGuardTestHarness(
                isDirty: true,
                onBack: () => backCalls += 1,
                onGuardCreated: (g) => guard = g,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(guard?.isRegistered, isTrue);
        expect(registry.isDirty, isTrue);
        expect(registry.activePromptCopy.title, '放弃未保存的设置？');
        expect(registry.activePromptCopy.description, '离开后将丢失。');

        // Tap Back -> prompts with backDescription.
        await tester.tap(find.byKey(const Key('test.backButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);
        expect(find.text('返回后将丢失。'), findsOneWidget);
        expect(backCalls, 0);

        // Cancel -> stays.
        await tester.tap(find.byKey(const Key('shell.confirmDialog.cancel')));
        await tester.pumpAndSettle();
        expect(backCalls, 0);

        // Tap Back again -> confirm -> calls onBack.
        await tester.tap(find.byKey(const Key('test.backButton')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(backCalls, 1);

        // Unmount unregisters from registry.
        await tester.pumpWidget(
          _wrapForui(
            GovernanceEditorGuardScope(
              registry: registry,
              child: const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(registry.isDirty, isFalse);
      },
    );

    testWidgets(
      'navigates immediately when clean and protects against re-entrant standalone prompts',
      (tester) async {
        var backCalls = 0;
        GovernanceDetailDirtyGuard? guard;

        await tester.pumpWidget(
          _wrapForui(
            _DirtyGuardTestHarness(
              isDirty: false,
              onBack: () => backCalls += 1,
              onGuardCreated: (g) => guard = g,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(guard?.isRegistered, isFalse);
        await tester.tap(find.byKey(const Key('test.backButton')));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('shell.confirmDialog')), findsNothing);
        expect(backCalls, 1);

        // Switch to dirty standalone mode and trigger two concurrent confirmBack calls.
        await tester.pumpWidget(
          _wrapForui(
            _DirtyGuardTestHarness(
              isDirty: true,
              onBack: () => backCalls += 1,
              onGuardCreated: (g) => guard = g,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final ctx = tester.element(find.byKey(const Key('test.backButton')));
        final first = guard!.confirmBack(ctx);
        final second = guard!.confirmBack(ctx);
        await tester.pumpAndSettle();

        // Second call is rejected immediately due to re-entrancy protection.
        expect(await second, isFalse);
        expect(find.byKey(const Key('shell.confirmDialog')), findsOneWidget);

        await tester.tap(find.byKey(const Key('shell.confirmDialog.confirm')));
        await tester.pumpAndSettle();
        expect(await first, isTrue);
      },
    );
  });
}
