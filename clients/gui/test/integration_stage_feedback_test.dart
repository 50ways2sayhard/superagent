import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/state/async_data_slice.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/shared/governance_stage_feedback.dart';

void main() {
  const mcpItem = IntegrationView(
    id: 'mcp-gitlab',
    kind: 'mcp',
    name: 'GitLab MCP',
  );
  const pluginItem = IntegrationView(
    id: 'plugin-telegram',
    kind: 'telegram',
    name: 'Telegram',
  );
  const integrations = [mcpItem, pluginItem];
  const integrationsSlice = AsyncDataSlice(data: integrations, hasLoaded: true);

  bool isMcp(IntegrationView item) => item.isMcp;
  bool isPlugin(IntegrationView item) => !item.isMcp;

  group('GovernanceStageFeedbackTracker.isIntegrationAction', () {
    test('matches save, import, delete, and sync integration actions only', () {
      expect(
        GovernanceStageFeedbackTracker.isIntegrationAction('integration.save'),
        isTrue,
      );
      expect(
        GovernanceStageFeedbackTracker.isIntegrationAction(
          'integration.import',
        ),
        isTrue,
      );
      expect(
        GovernanceStageFeedbackTracker.isIntegrationAction(
          'integration.delete',
        ),
        isTrue,
      );
      expect(
        GovernanceStageFeedbackTracker.isIntegrationAction('integration.sync'),
        isTrue,
      );
      expect(
        GovernanceStageFeedbackTracker.isIntegrationAction('role.save'),
        isFalse,
      );
      expect(GovernanceStageFeedbackTracker.isIntegrationAction(null), isFalse);
    });
  });

  group('GovernanceStageFeedbackTracker.isCronAction & isCronError', () {
    test('matches cron and runtime watch/wakeup actions only', () {
      expect(GovernanceStageFeedbackTracker.isCronAction('cron.save'), isTrue);
      expect(
        GovernanceStageFeedbackTracker.isCronAction('cron.delete'),
        isTrue,
      );
      expect(GovernanceStageFeedbackTracker.isCronAction('cron.run'), isTrue);
      expect(
        GovernanceStageFeedbackTracker.isCronAction('watch.cancel'),
        isTrue,
      );
      expect(
        GovernanceStageFeedbackTracker.isCronAction('wakeup.cancel'),
        isTrue,
      );
      expect(
        GovernanceStageFeedbackTracker.isCronAction('integration.save'),
        isFalse,
      );
      expect(GovernanceStageFeedbackTracker.isCronAction(null), isFalse);
    });

    test('isCronError requires non-null saveError and cron action', () {
      expect(
        GovernanceStageFeedbackTracker.isCronError(
          const GovernanceState(
            saveError: 'cron failed',
            lastSaveAction: 'cron.save',
          ),
        ),
        isTrue,
      );
      expect(
        GovernanceStageFeedbackTracker.isCronError(
          const GovernanceState(lastSaveAction: 'cron.save'),
        ),
        isFalse,
      );
      expect(
        GovernanceStageFeedbackTracker.isCronError(
          const GovernanceState(
            saveError: 'mcp failed',
            lastSaveAction: 'integration.save',
          ),
        ),
        isFalse,
      );
    });
  });

  group('GovernanceStageFeedbackTracker.isScopedIntegrationError', () {
    test('scopes targeted errors to matching MCP or plugin stage', () {
      const mcpErr = GovernanceState(
        integrationsSlice: integrationsSlice,
        saveError: 'mcp failed',
        lastSaveAction: 'integration.save',
        lastSaveTargetId: 'mcp-gitlab',
      );
      const pluginErr = GovernanceState(
        integrationsSlice: integrationsSlice,
        saveError: 'plugin failed',
        lastSaveAction: 'integration.save',
        lastSaveTargetId: 'plugin-telegram',
      );

      expect(
        GovernanceStageFeedbackTracker.isScopedIntegrationError(mcpErr, isMcp),
        isTrue,
      );
      expect(
        GovernanceStageFeedbackTracker.isScopedIntegrationError(
          mcpErr,
          isPlugin,
        ),
        isFalse,
      );
      expect(
        GovernanceStageFeedbackTracker.isScopedIntegrationError(
          pluginErr,
          isPlugin,
        ),
        isTrue,
      );
      expect(
        GovernanceStageFeedbackTracker.isScopedIntegrationError(
          pluginErr,
          isMcp,
        ),
        isFalse,
      );
    });

    test('treats global or unknown-target integration errors as in-scope', () {
      const globalSyncErr = GovernanceState(
        integrationsSlice: integrationsSlice,
        saveError: 'sync failed',
        lastSaveAction: 'integration.sync',
      );
      const unknownTargetErr = GovernanceState(
        integrationsSlice: integrationsSlice,
        saveError: 'deleted item failed',
        lastSaveAction: 'integration.delete',
        lastSaveTargetId: 'missing-id',
      );

      expect(
        GovernanceStageFeedbackTracker.isScopedIntegrationError(
          globalSyncErr,
          isMcp,
        ),
        isTrue,
      );
      expect(
        GovernanceStageFeedbackTracker.isScopedIntegrationError(
          globalSyncErr,
          isPlugin,
        ),
        isTrue,
      );
      expect(
        GovernanceStageFeedbackTracker.isScopedIntegrationError(
          unknownTargetErr,
          isMcp,
        ),
        isTrue,
      );
    });

    test('ignores non-integration errors or null saveError', () {
      const nonIntegrationErr = GovernanceState(
        integrationsSlice: integrationsSlice,
        saveError: 'role save failed',
        lastSaveAction: 'role.save',
        lastSaveTargetId: 'mcp-gitlab',
      );
      const noError = GovernanceState(
        integrationsSlice: integrationsSlice,
        lastSaveAction: 'integration.save',
        lastSaveTargetId: 'mcp-gitlab',
      );

      expect(
        GovernanceStageFeedbackTracker.isScopedIntegrationError(
          nonIntegrationErr,
          isMcp,
        ),
        isFalse,
      );
      expect(
        GovernanceStageFeedbackTracker.isScopedIntegrationError(noError, isMcp),
        isFalse,
      );
    });
  });

  group('GovernanceStageFeedbackTracker.reconcileIntegration', () {
    test('seeds initial nonces without emitting stale toasts', () {
      const initial = GovernanceState(
        integrationsSlice: integrationsSlice,
        saveSuccessNonce: 5,
        integrationSyncSuccessNonce: 3,
        saveErrorNonce: 2,
        saveError: 'old error',
        lastSaveAction: 'integration.save',
        lastSaveTargetId: 'mcp-gitlab',
      );
      final tracker = GovernanceStageFeedbackTracker.fromState(initial);

      final toasts = tracker.reconcileIntegration(
        initial,
        matchesScope: isMcp,
        disableAllToast: '已停用全部 MCP 服务',
      );
      expect(toasts, isEmpty);
    });

    test(
      'counts down disable-all saves across single and multi-step deltas',
      () {
        final tracker = GovernanceStageFeedbackTracker(saveSuccessNonce: 10);
        tracker.trackDisableAll(3);

        // Non-save actions do not decrement the counter.
        expect(
          tracker.reconcileIntegration(
            const GovernanceState(
              saveSuccessNonce: 11,
              lastSaveAction: 'integration.delete',
            ),
            matchesScope: isMcp,
            disableAllToast: '已停用全部 MCP 服务',
          ),
          isEmpty,
        );

        // First save decrements by 1 (remaining: 2).
        expect(
          tracker.reconcileIntegration(
            const GovernanceState(
              saveSuccessNonce: 12,
              lastSaveAction: 'integration.save',
            ),
            matchesScope: isMcp,
            disableAllToast: '已停用全部 MCP 服务',
          ),
          isEmpty,
        );

        // Batch delta of 2 finishes the countdown (remaining: 0).
        expect(
          tracker.reconcileIntegration(
            const GovernanceState(
              saveSuccessNonce: 14,
              lastSaveAction: 'integration.save',
            ),
            matchesScope: isMcp,
            disableAllToast: '已停用全部 MCP 服务',
          ),
          const [GovernanceStageToast.info('已停用全部 MCP 服务')],
        );

        // Subsequent save does not re-emit the disable-all toast.
        expect(
          tracker.reconcileIntegration(
            const GovernanceState(
              saveSuccessNonce: 15,
              lastSaveAction: 'integration.save',
            ),
            matchesScope: isMcp,
            disableAllToast: '已停用全部 MCP 服务',
          ),
          isEmpty,
        );
      },
    );

    test(
      'emits pending save toast and invokes onPendingSaveSuccess callback',
      () {
        final tracker = GovernanceStageFeedbackTracker();
        var saveCallbackCount = 0;
        tracker.trackPendingAction('integration.save', '已保存设置');

        final toasts = tracker.reconcileIntegration(
          const GovernanceState(
            saveSuccessNonce: 1,
            lastSaveAction: 'integration.save',
          ),
          matchesScope: isPlugin,
          disableAllToast: '已停用全部插件',
          onPendingSaveSuccess: () => saveCallbackCount += 1,
        );

        expect(toasts, const [GovernanceStageToast.info('已保存设置')]);
        expect(saveCallbackCount, 1);

        // Repeating or advancing nonce again does not re-emit.
        expect(
          tracker.reconcileIntegration(
            const GovernanceState(
              saveSuccessNonce: 2,
              lastSaveAction: 'integration.save',
            ),
            matchesScope: isPlugin,
            disableAllToast: '已停用全部插件',
            onPendingSaveSuccess: () => saveCallbackCount += 1,
          ),
          isEmpty,
        );
        expect(saveCallbackCount, 1);
      },
    );

    test('emits sync toast when integrationSyncSuccessNonce advances', () {
      final tracker = GovernanceStageFeedbackTracker(syncSuccessNonce: 1);
      tracker.trackPendingAction('integration.sync', '已同步 MCP 工具');

      expect(
        tracker.reconcileIntegration(
          const GovernanceState(integrationSyncSuccessNonce: 2),
          matchesScope: isMcp,
          disableAllToast: '已停用全部 MCP 服务',
        ),
        const [GovernanceStageToast.info('已同步 MCP 工具')],
      );

      // Next sync nonce without pending action emits nothing.
      expect(
        tracker.reconcileIntegration(
          const GovernanceState(integrationSyncSuccessNonce: 3),
          matchesScope: isMcp,
          disableAllToast: '已停用全部 MCP 服务',
        ),
        isEmpty,
      );
    });

    test('scoped error emits error toast and resets pending action and disable-all count', () {
      final tracker = GovernanceStageFeedbackTracker();
      tracker.trackPendingAction('integration.save', '已保存设置');
      tracker.trackDisableAll(2);

      final errorToasts = tracker.reconcileIntegration(
        const GovernanceState(
          integrationsSlice: integrationsSlice,
          saveErrorNonce: 1,
          saveError: '保存失败',
          lastSaveAction: 'integration.save',
          lastSaveTargetId: 'mcp-gitlab',
        ),
        matchesScope: isMcp,
        disableAllToast: '已停用全部 MCP 服务',
      );
      expect(errorToasts, const [GovernanceStageToast.error('保存失败')]);

      // Subsequent saveSuccessNonce should not emit stale pending/disable-all toasts.
      expect(
        tracker.reconcileIntegration(
          const GovernanceState(
            integrationsSlice: integrationsSlice,
            saveErrorNonce: 1,
            saveSuccessNonce: 2,
            lastSaveAction: 'integration.save',
          ),
          matchesScope: isMcp,
          disableAllToast: '已停用全部 MCP 服务',
        ),
        isEmpty,
      );
    });

    test('out-of-scope error does not emit toast or reset pending state', () {
      final tracker = GovernanceStageFeedbackTracker();
      tracker.trackPendingAction('integration.save', '已保存设置');

      // Plugin error arrives while MCP stage has a pending save.
      expect(
        tracker.reconcileIntegration(
          const GovernanceState(
            integrationsSlice: integrationsSlice,
            saveErrorNonce: 1,
            saveError: '插件保存失败',
            lastSaveAction: 'integration.save',
            lastSaveTargetId: 'plugin-telegram',
          ),
          matchesScope: isMcp,
          disableAllToast: '已停用全部 MCP 服务',
        ),
        isEmpty,
      );

      // Pending MCP save still completes normally.
      expect(
        tracker.reconcileIntegration(
          const GovernanceState(
            integrationsSlice: integrationsSlice,
            saveErrorNonce: 1,
            saveSuccessNonce: 1,
            lastSaveAction: 'integration.save',
          ),
          matchesScope: isMcp,
          disableAllToast: '已停用全部 MCP 服务',
        ),
        const [GovernanceStageToast.info('已保存设置')],
      );
    });
  });

  group('GovernanceStageFeedbackTracker.reconcileCron', () {
    test('seeds initial nonces without emitting stale cron toasts', () {
      const initial = GovernanceState(
        saveSuccessNonce: 4,
        saveErrorNonce: 2,
        saveError: 'stale cron error',
        lastSaveAction: 'cron.save',
        lastSaveTargetId: 'nightly',
      );
      final tracker = GovernanceStageFeedbackTracker.fromState(initial);

      expect(tracker.reconcileCron(initial), isEmpty);
    });

    test(
      'emits action-driven cron toasts and invokes save/delete callbacks',
      () {
        final tracker = GovernanceStageFeedbackTracker();
        var saveCount = 0;
        var deleteCount = 0;

        expect(
          tracker.reconcileCron(
            const GovernanceState(
              saveSuccessNonce: 1,
              lastSaveAction: 'cron.save',
              lastSaveTargetId: 'daily-digest',
            ),
            onCronSaveSuccess: () => saveCount += 1,
          ),
          const [GovernanceStageToast.info('已保存定时任务：daily-digest')],
        );
        expect(saveCount, 1);

        expect(
          tracker.reconcileCron(
            const GovernanceState(
              saveSuccessNonce: 2,
              lastSaveAction: 'cron.save',
            ),
            onCronSaveSuccess: () => saveCount += 1,
          ),
          const [GovernanceStageToast.info('已保存定时任务')],
        );
        expect(saveCount, 2);

        expect(
          tracker.reconcileCron(
            const GovernanceState(
              saveSuccessNonce: 3,
              lastSaveAction: 'cron.delete',
              lastSaveTargetId: 'daily-digest',
            ),
            onCronDeleteSuccess: () => deleteCount += 1,
          ),
          const [GovernanceStageToast.info('已删除定时任务：daily-digest')],
        );
        expect(deleteCount, 1);

        expect(
          tracker.reconcileCron(
            const GovernanceState(
              saveSuccessNonce: 4,
              lastSaveAction: 'cron.run',
              lastSaveTargetId: 'daily-digest',
            ),
          ),
          const [GovernanceStageToast.info('已触发定时任务：daily-digest')],
        );

        expect(
          tracker.reconcileCron(
            const GovernanceState(
              saveSuccessNonce: 5,
              lastSaveAction: 'watch.cancel',
            ),
          ),
          const [GovernanceStageToast.info('已取消外部监听')],
        );

        expect(
          tracker.reconcileCron(
            const GovernanceState(
              saveSuccessNonce: 6,
              lastSaveAction: 'wakeup.cancel',
            ),
          ),
          const [GovernanceStageToast.info('已取消定时复查')],
        );

        // Non-cron actions are ignored.
        expect(
          tracker.reconcileCron(
            const GovernanceState(
              saveSuccessNonce: 7,
              lastSaveAction: 'integration.save',
            ),
          ),
          isEmpty,
        );
      },
    );

    test('clamps cron disable-all countdown and resets on cron.save error', () {
      final tracker = GovernanceStageFeedbackTracker(saveSuccessNonce: 5);
      tracker.trackDisableAll(3);
      var saveCallbackCount = 0;

      // Single save decrements remaining from 3 to 2 without firing single-save toast.
      expect(
        tracker.reconcileCron(
          const GovernanceState(
            saveSuccessNonce: 6,
            lastSaveAction: 'cron.save',
            lastSaveTargetId: 'job-1',
          ),
          onCronSaveSuccess: () => saveCallbackCount += 1,
        ),
        isEmpty,
      );
      expect(saveCallbackCount, 0);

      // Oversized delta clamps remaining to 0 and emits one summary toast.
      expect(
        tracker.reconcileCron(
          const GovernanceState(
            saveSuccessNonce: 10,
            lastSaveAction: 'cron.save',
            lastSaveTargetId: 'job-2',
          ),
          onCronSaveSuccess: () => saveCallbackCount += 1,
        ),
        const [GovernanceStageToast.info('已停用全部定时任务')],
      );
      expect(saveCallbackCount, 0);

      // Error during a new disable-all resets countdown and invokes onCronSaveError.
      tracker.trackDisableAll(2);
      var errorCallbackCount = 0;
      expect(
        tracker.reconcileCron(
          const GovernanceState(
            saveSuccessNonce: 10,
            saveErrorNonce: 1,
            saveError: 'cron save failed',
            lastSaveAction: 'cron.save',
          ),
          onCronSaveError: () => errorCallbackCount += 1,
        ),
        const [GovernanceStageToast.error('cron save failed')],
      );
      expect(errorCallbackCount, 1);

      // Next save resumes normal single-save toast instead of disable-all summary.
      expect(
        tracker.reconcileCron(
          const GovernanceState(
            saveSuccessNonce: 11,
            saveErrorNonce: 1,
            lastSaveAction: 'cron.save',
            lastSaveTargetId: 'job-3',
          ),
          onCronSaveSuccess: () => saveCallbackCount += 1,
        ),
        const [GovernanceStageToast.info('已保存定时任务：job-3')],
      );
      expect(saveCallbackCount, 1);
    });

    test(
      'ignores non-cron errors and skips onCronSaveError for cron.delete',
      () {
        final tracker = GovernanceStageFeedbackTracker();
        var errorCallbackCount = 0;

        expect(
          tracker.reconcileCron(
            const GovernanceState(
              saveErrorNonce: 1,
              saveError: 'role failed',
              lastSaveAction: 'role.save',
            ),
            onCronSaveError: () => errorCallbackCount += 1,
          ),
          isEmpty,
        );
        expect(errorCallbackCount, 0);

        expect(
          tracker.reconcileCron(
            const GovernanceState(
              saveErrorNonce: 2,
              saveError: 'delete failed',
              lastSaveAction: 'cron.delete',
            ),
            onCronSaveError: () => errorCallbackCount += 1,
          ),
          const [GovernanceStageToast.error('delete failed')],
        );
        expect(errorCallbackCount, 0);
      },
    );
  });
}
