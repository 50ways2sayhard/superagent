/// Build identity of this GUI, injected at compile time by `npm run gui:build:*`
/// (`--dart-define=SA_COMMIT=$(git rev-parse HEAD)`). Empty under `flutter run`,
/// where there is no build to identify.
const String kGuiCommit = String.fromEnvironment('SA_COMMIT');

/// Whether the checkout this GUI was built from had uncommitted tracked changes
/// (`--dart-define=SA_DIRTY=clean|dirty`).
const bool kGuiDirty = String.fromEnvironment('SA_DIRTY') == 'dirty';
