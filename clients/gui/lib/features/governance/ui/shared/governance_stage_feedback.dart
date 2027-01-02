import 'package:flutter/widgets.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../state/governance_bloc.dart';

/// Toast severity emitted by [GovernanceStageFeedbackTracker.reconcile].
enum GovernanceStageToastKind { info, error }

/// Value object describing a toast notification produced during reconciliation.
class GovernanceStageToast {
  final GovernanceStageToastKind kind;
  final String message;

  const GovernanceStageToast.info(this.message)
    : kind = GovernanceStageToastKind.info;

  const GovernanceStageToast.error(this.message)
    : kind = GovernanceStageToastKind.error;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is GovernanceStageToast &&
          kind == other.kind &&
          message == other.message;

  @override
  int get hashCode => Object.hash(kind, message);

  @override
  String toString() => 'GovernanceStageToast($kind, $message)';
}

/// Pure-Dart state helper tracking governance save/sync/error nonces, pending
/// toast messages, action-driven toast resolution, and disable-all countdowns.
class GovernanceStageFeedbackTracker {
  String? _pendingToastMessage;
  String? _pendingAction;
  int _pendingDisableAllRemaining = 0;
  int _lastSeenSaveSuccessNonce;
  int _lastSeenSyncSuccessNonce;
  int _lastSeenSaveErrorNonce;

  GovernanceStageFeedbackTracker({
    int saveSuccessNonce = 0,
    int syncSuccessNonce = 0,
    int saveErrorNonce = 0,
  }) : _lastSeenSaveSuccessNonce = saveSuccessNonce,
       _lastSeenSyncSuccessNonce = syncSuccessNonce,
       _lastSeenSaveErrorNonce = saveErrorNonce;

  factory GovernanceStageFeedbackTracker.fromState(GovernanceState gov) =>
      GovernanceStageFeedbackTracker(
        saveSuccessNonce: gov.saveSuccessNonce,
        syncSuccessNonce: gov.integrationSyncSuccessNonce,
        saveErrorNonce: gov.saveErrorNonce,
      );

  void trackPendingAction(String action, String toastMessage) {
    _pendingAction = action;
    _pendingToastMessage = toastMessage;
  }

  void trackDisableAll(int count) {
    if (count > 0) _pendingDisableAllRemaining = count;
  }

  static bool isCronAction(String? action) =>
      action == 'cron.save' ||
      action == 'cron.delete' ||
      action == 'cron.run' ||
      action == 'watch.cancel' ||
      action == 'wakeup.cancel';

  static bool isCronError(GovernanceState gov) =>
      gov.saveError != null && isCronAction(gov.lastSaveAction);

  static bool isIntegrationAction(String? action) =>
      action == 'integration.save' ||
      action == 'integration.import' ||
      action == 'integration.delete' ||
      action == 'integration.sync';

  static bool isScopedIntegrationError(
    GovernanceState gov,
    bool Function(IntegrationView item) matchesScope,
  ) {
    if (gov.saveError == null || !isIntegrationAction(gov.lastSaveAction)) {
      return false;
    }
    final targetId = gov.lastSaveTargetId;
    if (targetId != null) {
      for (final item in gov.integrations) {
        if (item.id == targetId) return matchesScope(item);
      }
    }
    return true;
  }

  bool _consumeDisableAllStep(int delta) {
    final step = delta > 0 ? delta : 1;
    _pendingDisableAllRemaining = (_pendingDisableAllRemaining - step).clamp(
      0,
      1 << 30,
    );
    return _pendingDisableAllRemaining == 0;
  }

  List<GovernanceStageToast> reconcile(
    GovernanceState next, {
    required bool Function(GovernanceState state) isScopedError,
    required String disableAllAction,
    required String disableAllToast,
    bool resetPendingOnScopedError = true,
    void Function(GovernanceState state)? onScopedError,
    VoidCallback? onPendingSaveSuccess,
    String? Function(GovernanceState state)? onActionSuccess,
    String? syncPendingAction,
  }) {
    final toasts = <GovernanceStageToast>[];

    if (next.saveErrorNonce != _lastSeenSaveErrorNonce) {
      _lastSeenSaveErrorNonce = next.saveErrorNonce;
      if (isScopedError(next)) {
        if (resetPendingOnScopedError) {
          _pendingAction = null;
          _pendingToastMessage = null;
          _pendingDisableAllRemaining = 0;
        }
        onScopedError?.call(next);
        final error = next.saveError;
        if (error != null) toasts.add(GovernanceStageToast.error(error));
      }
    }

    if (next.saveSuccessNonce != _lastSeenSaveSuccessNonce) {
      final delta = next.saveSuccessNonce - _lastSeenSaveSuccessNonce;
      _lastSeenSaveSuccessNonce = next.saveSuccessNonce;
      final action = next.lastSaveAction;
      if (_pendingDisableAllRemaining > 0 && action == disableAllAction) {
        if (_consumeDisableAllStep(delta)) {
          toasts.add(GovernanceStageToast.info(disableAllToast));
        }
      } else if (_pendingAction != null && action == _pendingAction) {
        final msg = _pendingToastMessage;
        _pendingAction = null;
        _pendingToastMessage = null;
        onPendingSaveSuccess?.call();
        if (msg != null) toasts.add(GovernanceStageToast.info(msg));
      } else if (onActionSuccess != null) {
        final msg = onActionSuccess(next);
        if (msg != null) toasts.add(GovernanceStageToast.info(msg));
      }
    }

    if (next.integrationSyncSuccessNonce != _lastSeenSyncSuccessNonce) {
      _lastSeenSyncSuccessNonce = next.integrationSyncSuccessNonce;
      if (syncPendingAction != null && _pendingAction == syncPendingAction) {
        final msg = _pendingToastMessage;
        _pendingAction = null;
        _pendingToastMessage = null;
        if (msg != null) toasts.add(GovernanceStageToast.info(msg));
      }
    }

    return toasts;
  }

  List<GovernanceStageToast> reconcileCron(
    GovernanceState next, {
    VoidCallback? onCronSaveSuccess,
    VoidCallback? onCronSaveError,
    VoidCallback? onCronDeleteSuccess,
  }) => reconcile(
    next,
    isScopedError: (state) => isCronAction(state.lastSaveAction),
    disableAllAction: 'cron.save',
    disableAllToast: '已停用全部定时任务',
    resetPendingOnScopedError: false,
    onScopedError: (state) {
      if (state.lastSaveAction == 'cron.save') {
        _pendingDisableAllRemaining = 0;
        onCronSaveError?.call();
      }
    },
    onActionSuccess: (state) {
      final target = state.lastSaveTargetId;
      final suffix = target != null && target.isNotEmpty ? '：$target' : '';
      return switch (state.lastSaveAction) {
        'cron.save' => () {
          onCronSaveSuccess?.call();
          return '已保存定时任务$suffix';
        }(),
        'cron.delete' => () {
          onCronDeleteSuccess?.call();
          return '已删除定时任务$suffix';
        }(),
        'cron.run' => '已触发定时任务$suffix',
        'watch.cancel' => '已取消外部监听',
        'wakeup.cancel' => '已取消定时复查',
        _ => null,
      };
    },
  );

  List<GovernanceStageToast> reconcileIntegration(
    GovernanceState next, {
    required bool Function(IntegrationView item) matchesScope,
    required String disableAllToast,
    VoidCallback? onPendingSaveSuccess,
  }) => reconcile(
    next,
    isScopedError: (state) => isScopedIntegrationError(state, matchesScope),
    disableAllAction: 'integration.save',
    disableAllToast: disableAllToast,
    onPendingSaveSuccess: onPendingSaveSuccess,
    syncPendingAction: 'integration.sync',
  );
}

/// Dispatches [toasts] via [ActionToastScope] in post-frame callbacks.
void dispatchGovernanceStageToasts(
  BuildContext context,
  List<GovernanceStageToast> toasts, {
  required bool Function() isMounted,
}) {
  for (final toast in toasts) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted()) return;
      final scope = ActionToastScope.maybeOf(context);
      switch (toast.kind) {
        case GovernanceStageToastKind.error:
          scope?.showError(toast.message);
        case GovernanceStageToastKind.info:
          scope?.showInfo(toast.message);
      }
    });
  }
}
