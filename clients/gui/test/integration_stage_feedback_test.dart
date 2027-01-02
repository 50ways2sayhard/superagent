import 'package:flutter_test/flutter_test.dart';
import 'package:superagent_gui/core/models/hub_models.dart';
import 'package:superagent_gui/core/state/async_data_slice.dart';
import 'package:superagent_gui/features/governance/state/governance_bloc.dart';
import 'package:superagent_gui/features/governance/ui/integrations/integration_stage_feedback.dart';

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

  group('IntegrationStageFeedbackTracker.isIntegrationAction', () {
    test('matches save, delete, and sync integration actions only', () {
      expect(
        IntegrationStageFeedbackTracker.isIntegrationAction('integration.save'),
        isTrue,
      );
      expect(
        IntegrationStageFeedbackTracker.isIntegrationAction(
          'integration.delete',
        ),
        isTrue,
      );
      expect(
        IntegrationStageFeedbackTracker.isIntegrationAction('integration.sync'),
        isTrue,
      );
      expect(
        IntegrationStageFeedbackTracker.isIntegrationAction('role.save'),
        isFalse,
      );
      expect(
        IntegrationStageFeedbackTracker.isIntegrationAction(null),
        isFalse,
      );
    });
  });

  group('IntegrationStageFeedbackTracker.isScopedError', () {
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
        IntegrationStageFeedbackTracker.isScopedError(mcpErr, isMcp),
        isTrue,
      );
      expect(
        IntegrationStageFeedbackTracker.isScopedError(mcpErr, isPlugin),
        isFalse,
      );
      expect(
        IntegrationStageFeedbackTracker.isScopedError(pluginErr, isPlugin),
        isTrue,
      );
      expect(
        IntegrationStageFeedbackTracker.isScopedError(pluginErr, isMcp),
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
        IntegrationStageFeedbackTracker.isScopedError(globalSyncErr, isMcp),
        isTrue,
      );
      expect(
        IntegrationStageFeedbackTracker.isScopedError(globalSyncErr, isPlugin),
        isTrue,
      );
      expect(
        IntegrationStageFeedbackTracker.isScopedError(unknownTargetErr, isMcp),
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
        IntegrationStageFeedbackTracker.isScopedError(nonIntegrationErr, isMcp),
        isFalse,
      );
      expect(
        IntegrationStageFeedbackTracker.isScopedError(noError, isMcp),
        isFalse,
      );
    });
  });

  group('IntegrationStageFeedbackTracker.reconcile', () {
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
      final tracker = IntegrationStageFeedbackTracker.fromState(initial);

      final toasts = tracker.reconcile(
        initial,
        matchesScope: isMcp,
        disableAllToast: '已停用全部 MCP 服务',
      );
      expect(toasts, isEmpty);
    });

    test(
      'counts down disable-all saves across single and multi-step deltas',
      () {
        final tracker = IntegrationStageFeedbackTracker(saveSuccessNonce: 10);
        tracker.trackDisableAll(3);

        // Non-save actions do not decrement the counter.
        expect(
          tracker.reconcile(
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
          tracker.reconcile(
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
          tracker.reconcile(
            const GovernanceState(
              saveSuccessNonce: 14,
              lastSaveAction: 'integration.save',
            ),
            matchesScope: isMcp,
            disableAllToast: '已停用全部 MCP 服务',
          ),
          const [IntegrationStageToast.info('已停用全部 MCP 服务')],
        );

        // Subsequent save does not re-emit the disable-all toast.
        expect(
          tracker.reconcile(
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
        final tracker = IntegrationStageFeedbackTracker();
        var saveCallbackCount = 0;
        tracker.trackPendingAction('integration.save', '已保存设置');

        final toasts = tracker.reconcile(
          const GovernanceState(
            saveSuccessNonce: 1,
            lastSaveAction: 'integration.save',
          ),
          matchesScope: isPlugin,
          disableAllToast: '已停用全部插件',
          onPendingSaveSuccess: () => saveCallbackCount += 1,
        );

        expect(toasts, const [IntegrationStageToast.info('已保存设置')]);
        expect(saveCallbackCount, 1);

        // Repeating or advancing nonce again does not re-emit.
        expect(
          tracker.reconcile(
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
      final tracker = IntegrationStageFeedbackTracker(syncSuccessNonce: 1);
      tracker.trackPendingAction('integration.sync', '已同步 MCP 工具');

      expect(
        tracker.reconcile(
          const GovernanceState(integrationSyncSuccessNonce: 2),
          matchesScope: isMcp,
          disableAllToast: '已停用全部 MCP 服务',
        ),
        const [IntegrationStageToast.info('已同步 MCP 工具')],
      );

      // Next sync nonce without pending action emits nothing.
      expect(
        tracker.reconcile(
          const GovernanceState(integrationSyncSuccessNonce: 3),
          matchesScope: isMcp,
          disableAllToast: '已停用全部 MCP 服务',
        ),
        isEmpty,
      );
    });

    test('scoped error emits error toast and resets pending action and disable-all count', () {
      final tracker = IntegrationStageFeedbackTracker();
      tracker.trackPendingAction('integration.save', '已保存设置');
      tracker.trackDisableAll(2);

      final errorToasts = tracker.reconcile(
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
      expect(errorToasts, const [IntegrationStageToast.error('保存失败')]);

      // Subsequent saveSuccessNonce should not emit stale pending/disable-all toasts.
      expect(
        tracker.reconcile(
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
      final tracker = IntegrationStageFeedbackTracker();
      tracker.trackPendingAction('integration.save', '已保存设置');

      // Plugin error arrives while MCP stage has a pending save.
      expect(
        tracker.reconcile(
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
        tracker.reconcile(
          const GovernanceState(
            integrationsSlice: integrationsSlice,
            saveErrorNonce: 1,
            saveSuccessNonce: 1,
            lastSaveAction: 'integration.save',
          ),
          matchesScope: isMcp,
          disableAllToast: '已停用全部 MCP 服务',
        ),
        const [IntegrationStageToast.info('已保存设置')],
      );
    });
  });
}
