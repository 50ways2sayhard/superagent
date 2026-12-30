import 'package:material_ui/material_ui.dart';

import 'governance_unsaved_guard.dart';

/// Outcome produced by [GovernanceDetailSaveTracker.handleUpdate].
enum GovernanceSaveUpdateOutcome { none, reload, failed }

/// Tracks in-flight save mutations for governance detail views with scoped
/// nonces, concurrent mutation filtering, rename/create target tracking, clean
/// external reload, and standalone widget-test fallback.
class GovernanceDetailSaveTracker {
  final String expectedAction;
  final bool allowNullTargetId;
  final bool reloadWhenClean;

  bool _isPending = false;
  String? _pendingTargetId;
  int? _startSuccessNonce;
  int? _startErrorNonce;

  GovernanceDetailSaveTracker({
    required this.expectedAction,
    this.allowNullTargetId = false,
    this.reloadWhenClean = false,
  });

  bool get isPending => _isPending;
  String? get pendingTargetId => _pendingTargetId;

  void beginSave({
    required String targetId,
    int? successNonce,
    int? errorNonce,
  }) {
    _isPending = true;
    _pendingTargetId = targetId;
    _startSuccessNonce = successNonce;
    _startErrorNonce = errorNonce;
  }

  void reset() {
    _isPending = false;
    _pendingTargetId = null;
    _startSuccessNonce = null;
    _startErrorNonce = null;
  }

  bool _matches(String? action, String? targetId) {
    if (action != expectedAction) return false;
    if (_pendingTargetId == null) return true;
    if (targetId == null) return allowNullTargetId;
    return targetId == _pendingTargetId;
  }

  GovernanceSaveUpdateOutcome handleUpdate({
    int? oldSaveSuccessNonce,
    int? saveSuccessNonce,
    int? saveErrorNonce,
    String? lastSaveAction,
    String? lastSaveTargetId,
    bool isDirty = false,
    bool fallbackPayloadChanged = false,
    bool wasBusy = false,
    bool isBusy = false,
    String? previousSaveError,
    String? saveError,
  }) {
    if (!_isPending) {
      if (reloadWhenClean &&
          !isDirty &&
          saveSuccessNonce != null &&
          oldSaveSuccessNonce != null &&
          saveSuccessNonce > oldSaveSuccessNonce &&
          lastSaveAction == expectedAction) {
        return GovernanceSaveUpdateOutcome.reload;
      }
      return GovernanceSaveUpdateOutcome.none;
    }

    if (saveSuccessNonce != null || saveErrorNonce != null) {
      if (_startSuccessNonce != null &&
          saveSuccessNonce != null &&
          saveSuccessNonce > _startSuccessNonce!) {
        if (_matches(lastSaveAction, lastSaveTargetId)) {
          reset();
          return GovernanceSaveUpdateOutcome.reload;
        }
        _startSuccessNonce = saveSuccessNonce;
        return GovernanceSaveUpdateOutcome.none;
      }
      if (_startErrorNonce != null &&
          saveErrorNonce != null &&
          saveErrorNonce > _startErrorNonce!) {
        if (_matches(lastSaveAction, lastSaveTargetId)) {
          reset();
          return GovernanceSaveUpdateOutcome.failed;
        }
        _startErrorNonce = saveErrorNonce;
      }
      return GovernanceSaveUpdateOutcome.none;
    }

    if (fallbackPayloadChanged) {
      reset();
      return GovernanceSaveUpdateOutcome.reload;
    }
    if (!isBusy &&
        saveError != null &&
        (wasBusy || previousSaveError != saveError)) {
      reset();
      return GovernanceSaveUpdateOutcome.failed;
    }
    return GovernanceSaveUpdateOutcome.none;
  }
}

/// Manages [GovernanceEditorGuardScope] registration and guarded back
/// navigation with re-entrancy protection for governance detail views.
class GovernanceDetailDirtyGuard {
  final GovernanceDirtyChecker isDirty;
  final String leaveTitle;
  final String leaveDescription;
  final String backTitle;
  final String backDescription;

  GovernanceEditorDirtyRegistry? _registry;
  bool _confirmingDiscard = false;

  GovernanceDetailDirtyGuard({
    required this.isDirty,
    required this.leaveTitle,
    required this.leaveDescription,
    String? backTitle,
    required this.backDescription,
  }) : backTitle = backTitle ?? leaveTitle;

  bool get isRegistered => _registry != null;

  void attach(BuildContext context) {
    final next = GovernanceEditorGuardScope.maybeOf(context);
    if (identical(_registry, next)) return;
    _registry?.unregister(isDirty);
    _registry = next;
    _registry?.register(
      isDirty,
      title: leaveTitle,
      description: leaveDescription,
    );
  }

  void dispose() {
    _registry?.unregister(isDirty);
    _registry = null;
  }

  Future<bool> confirmBack(BuildContext context) async {
    if (!isDirty()) return true;
    final registry = _registry;
    if (registry != null) {
      return registry.confirmDiscardIfDirty(
        context,
        title: backTitle,
        description: backDescription,
      );
    }
    if (_confirmingDiscard) return false;
    _confirmingDiscard = true;
    try {
      return await confirmDiscardGovernanceChanges(
        context,
        title: backTitle,
        description: backDescription,
      );
    } finally {
      _confirmingDiscard = false;
    }
  }

  Future<void> handleBack(
    BuildContext context, {
    required VoidCallback onBack,
  }) async {
    final discard = await confirmBack(context);
    if (!discard || !context.mounted) return;
    onBack();
  }
}
