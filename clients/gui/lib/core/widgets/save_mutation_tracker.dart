/// Outcome produced by [SaveMutationTracker.evaluate].
enum SaveMutationOutcome {
  /// No matching terminal transition occurred (or the tracker is idle).
  none,

  /// The tracked save succeeded and awaiting state has been cleared.
  succeeded,

  /// The tracked save failed with a non-null error; [SaveMutationTracker.scopedError]
  /// now holds the error message and awaiting state has been cleared.
  failed,

  /// The backing state reset or regressed mid-save; awaiting state has been
  /// cleared without reporting success or error.
  reset,
}

/// Pure-Dart state machine that gates in-flight authoring saves using paired
/// success/error nonces, action/target filtering, scoped error tracking, and
/// disconnect/reset recovery.
class SaveMutationTracker {
  bool _isAwaiting = false;
  int? _saveStartNonce;
  int? _saveErrorStartNonce;
  String? _expectedAction;
  String? _expectedTargetId;
  bool _startedLoaded = false;
  String? _scopedError;

  /// Whether a save mutation initiated by this tracker is currently in flight.
  bool get isAwaiting => _isAwaiting;

  /// The error message scoped to the most recent failed mutation tracked by
  /// this instance, or `null` if none / cleared.
  String? get scopedError => _scopedError;

  /// Begins tracking a new save mutation.
  ///
  /// Returns `false` (rejecting re-entrant submits) if this tracker is already
  /// awaiting a save or if [isBusy] is `true`. Otherwise snapshots the current
  /// [saveSuccessNonce] and [saveErrorNonce], stores [expectedAction],
  /// [expectedTargetId], and [startedLoaded], clears any previous
  /// [scopedError], and returns `true`.
  bool beginSave({
    required int saveSuccessNonce,
    required int saveErrorNonce,
    bool isBusy = false,
    String? expectedAction,
    String? expectedTargetId,
    bool startedLoaded = false,
  }) {
    if (_isAwaiting || isBusy) {
      return false;
    }
    _isAwaiting = true;
    _saveStartNonce = saveSuccessNonce;
    _saveErrorStartNonce = saveErrorNonce;
    _expectedAction = expectedAction;
    _expectedTargetId = expectedTargetId;
    _startedLoaded = startedLoaded;
    _scopedError = null;
    return true;
  }

  /// Clears [scopedError] when the backing BLoC clears its error field
  /// (`saveError == null`).
  ///
  /// Returns `true` if [scopedError] transitioned from non-null to `null`.
  bool clearScopedErrorIfCleared(String? saveError) {
    if (_scopedError != null && saveError == null) {
      _scopedError = null;
      return true;
    }
    return false;
  }

  /// Evaluates a new BLoC state snapshot against the currently tracked save.
  ///
  /// Uses strict `>` comparisons on [saveSuccessNonce] and [saveErrorNonce].
  /// When [isReset] is `true`, either nonce drops below its recorded start
  /// value, or [startedLoaded] was `true` and [hasLoaded] becomes `false`,
  /// clears awaiting state and returns [SaveMutationOutcome.reset].
  ///
  /// When a nonce advances for an unrelated [lastSaveAction] or
  /// [lastSaveTargetId] (or an error nonce advances with `saveError == null`),
  /// advances the internal cursor and keeps awaiting.
  SaveMutationOutcome evaluate({
    required int saveSuccessNonce,
    required int saveErrorNonce,
    String? lastSaveAction,
    String? lastSaveTargetId,
    String? saveError,
    bool isReset = false,
    bool? hasLoaded,
  }) {
    if (_scopedError != null && saveError == null) {
      _scopedError = null;
    }
    if (!_isAwaiting) {
      return SaveMutationOutcome.none;
    }

    final startSuccess = _saveStartNonce;
    final startError = _saveErrorStartNonce;
    final wasReset =
        isReset ||
        (startSuccess != null && saveSuccessNonce < startSuccess) ||
        (startError != null && saveErrorNonce < startError) ||
        (_startedLoaded && hasLoaded == false);
    if (wasReset) {
      _clearAwaiting();
      return SaveMutationOutcome.reset;
    }

    final successAdvanced =
        startSuccess != null && saveSuccessNonce > startSuccess;
    final errorAdvanced = startError != null && saveErrorNonce > startError;

    if (successAdvanced) {
      if (_matchesExpectedMutation(lastSaveAction, lastSaveTargetId)) {
        _clearAwaiting();
        return SaveMutationOutcome.succeeded;
      }
      _saveStartNonce = saveSuccessNonce;
    }

    if (errorAdvanced) {
      if (_matchesExpectedMutation(lastSaveAction, lastSaveTargetId) &&
          saveError != null) {
        _clearAwaiting(scopedError: saveError);
        return SaveMutationOutcome.failed;
      }
      _saveErrorStartNonce = saveErrorNonce;
    }

    return SaveMutationOutcome.none;
  }

  bool _matchesExpectedMutation(
    String? lastSaveAction,
    String? lastSaveTargetId,
  ) {
    if (_expectedAction != null && lastSaveAction != _expectedAction) {
      return false;
    }
    if (_expectedTargetId != null && lastSaveTargetId != _expectedTargetId) {
      return false;
    }
    return true;
  }

  void _clearAwaiting({String? scopedError}) {
    _isAwaiting = false;
    _saveStartNonce = null;
    _saveErrorStartNonce = null;
    _expectedAction = null;
    _expectedTargetId = null;
    _startedLoaded = false;
    _scopedError = scopedError;
  }
}
