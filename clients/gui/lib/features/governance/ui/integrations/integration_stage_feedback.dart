import 'package:flutter/widgets.dart';

import '../../../../core/models/hub_models.dart';
import '../../../../core/widgets/action_feedback.dart';
import '../../state/governance_bloc.dart';

/// Toast severity emitted by [IntegrationStageFeedbackTracker.reconcile].
enum IntegrationStageToastKind { info, error }

/// Value object describing a toast notification produced during reconciliation.
class IntegrationStageToast {
  final IntegrationStageToastKind kind;
  final String message;

  const IntegrationStageToast.info(this.message)
    : kind = IntegrationStageToastKind.info;

  const IntegrationStageToast.error(this.message)
    : kind = IntegrationStageToastKind.error;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is IntegrationStageToast &&
          kind == other.kind &&
          message == other.message;

  @override
  int get hashCode => Object.hash(kind, message);

  @override
  String toString() => 'IntegrationStageToast($kind, $message)';
}

/// Pure-Dart state helper tracking governance save/sync/error nonces, pending
/// toast messages, and disable-all countdowns for integration stages.
class IntegrationStageFeedbackTracker {
  String? _pendingToastMessage;
  String? _pendingAction;
  int _pendingDisableAllRemaining = 0;
  int _lastSeenSaveSuccessNonce;
  int _lastSeenSyncSuccessNonce;
  int _lastSeenSaveErrorNonce;

  IntegrationStageFeedbackTracker({
    int saveSuccessNonce = 0,
    int syncSuccessNonce = 0,
    int saveErrorNonce = 0,
  }) : _lastSeenSaveSuccessNonce = saveSuccessNonce,
       _lastSeenSyncSuccessNonce = syncSuccessNonce,
       _lastSeenSaveErrorNonce = saveErrorNonce;

  factory IntegrationStageFeedbackTracker.fromState(GovernanceState gov) {
    return IntegrationStageFeedbackTracker(
      saveSuccessNonce: gov.saveSuccessNonce,
      syncSuccessNonce: gov.integrationSyncSuccessNonce,
      saveErrorNonce: gov.saveErrorNonce,
    );
  }

  /// Records a pending integration action and the info toast to show once its
  /// corresponding governance nonce advances.
  void trackPendingAction(String action, String toastMessage) {
    _pendingAction = action;
    _pendingToastMessage = toastMessage;
  }

  /// Records the number of enabled integrations being disabled in a batch.
  void trackDisableAll(int count) {
    if (count > 0) {
      _pendingDisableAllRemaining = count;
    }
  }

  /// Returns whether [action] belongs to an integration mutation/sync flow.
  static bool isIntegrationAction(String? action) =>
      action == 'integration.save' ||
      action == 'integration.import' ||
      action == 'integration.delete' ||
      action == 'integration.sync';

  /// Returns whether [gov.saveError] is an integration error scoped to items
  /// matching [matchesScope]. Errors without a matching target item default to
  /// in-scope so global sync/delete failures are still surfaced.
  static bool isScopedError(
    GovernanceState gov,
    bool Function(IntegrationView item) matchesScope,
  ) {
    if (gov.saveError == null || !isIntegrationAction(gov.lastSaveAction)) {
      return false;
    }
    final targetId = gov.lastSaveTargetId;
    if (targetId != null) {
      for (final item in gov.integrations) {
        if (item.id == targetId) {
          return matchesScope(item);
        }
      }
    }
    return true;
  }

  /// Advances nonce cursors against [next] and returns any toasts that should
  /// be dispatched in exact order.
  List<IntegrationStageToast> reconcile(
    GovernanceState next, {
    required bool Function(IntegrationView item) matchesScope,
    required String disableAllToast,
    VoidCallback? onPendingSaveSuccess,
  }) {
    final toasts = <IntegrationStageToast>[];

    if (next.saveErrorNonce != _lastSeenSaveErrorNonce) {
      _lastSeenSaveErrorNonce = next.saveErrorNonce;
      if (isScopedError(next, matchesScope)) {
        _pendingAction = null;
        _pendingToastMessage = null;
        _pendingDisableAllRemaining = 0;
        toasts.add(IntegrationStageToast.error(next.saveError!));
      }
    }

    if (next.saveSuccessNonce != _lastSeenSaveSuccessNonce) {
      final delta = next.saveSuccessNonce - _lastSeenSaveSuccessNonce;
      _lastSeenSaveSuccessNonce = next.saveSuccessNonce;
      final action = next.lastSaveAction;
      if (_pendingDisableAllRemaining > 0 && action == 'integration.save') {
        final step = delta > 0 ? delta : 1;
        _pendingDisableAllRemaining = (_pendingDisableAllRemaining - step)
            .clamp(0, 1 << 30);
        if (_pendingDisableAllRemaining == 0) {
          toasts.add(IntegrationStageToast.info(disableAllToast));
        }
      } else if (_pendingAction != null && action == _pendingAction) {
        final msg = _pendingToastMessage;
        _pendingAction = null;
        _pendingToastMessage = null;
        onPendingSaveSuccess?.call();
        if (msg != null) {
          toasts.add(IntegrationStageToast.info(msg));
        }
      }
    }

    if (next.integrationSyncSuccessNonce != _lastSeenSyncSuccessNonce) {
      _lastSeenSyncSuccessNonce = next.integrationSyncSuccessNonce;
      if (_pendingAction == 'integration.sync') {
        final msg = _pendingToastMessage;
        _pendingAction = null;
        _pendingToastMessage = null;
        if (msg != null) {
          toasts.add(IntegrationStageToast.info(msg));
        }
      }
    }

    return toasts;
  }
}

/// Dispatches [toasts] via [ActionToastScope] in post-frame callbacks so stage
/// rebuilds never trigger toast overlay mutations synchronously during build.
void dispatchIntegrationStageToasts(
  BuildContext context,
  List<IntegrationStageToast> toasts, {
  required bool Function() isMounted,
}) {
  for (final toast in toasts) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isMounted()) return;
      final scope = ActionToastScope.maybeOf(context);
      switch (toast.kind) {
        case IntegrationStageToastKind.error:
          scope?.showError(toast.message);
        case IntegrationStageToastKind.info:
          scope?.showInfo(toast.message);
      }
    });
  }
}
