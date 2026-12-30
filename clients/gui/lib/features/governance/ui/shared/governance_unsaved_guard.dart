import 'package:material_ui/material_ui.dart';

import '../../../../core/widgets/guarded_authoring_dialog.dart';

/// Default confirmation copy for discarding unsaved edits in governance editors.
const String kDefaultGovernanceDiscardTitle = kDefaultDiscardUnsavedTitle;
const String kDefaultGovernanceDiscardDescription =
    kDefaultDiscardUnsavedDescription;
const String kDefaultGovernanceDiscardConfirmLabel =
    kDefaultDiscardUnsavedConfirmLabel;
const String kDefaultGovernanceDiscardCancelLabel =
    kDefaultDiscardUnsavedCancelLabel;

/// Opens a consistent destructive confirmation dialog before discarding unsaved
/// edits in any governance inline editor or modal dialog.
///
/// Delegates to [confirmDiscardUnsavedChanges] so Governance and non-Governance
/// modals share one copy source, dialog chrome, button keys, and destructive
/// visual treatment.
Future<bool> confirmDiscardGovernanceChanges(
  BuildContext context, {
  String title = kDefaultGovernanceDiscardTitle,
  String description = kDefaultGovernanceDiscardDescription,
  String confirmLabel = kDefaultGovernanceDiscardConfirmLabel,
  String cancelLabel = kDefaultGovernanceDiscardCancelLabel,
}) {
  return confirmDiscardUnsavedChanges(
    context,
    title: title,
    description: description,
    confirmLabel: confirmLabel,
    cancelLabel: cancelLabel,
  );
}

typedef GovernanceDirtyChecker = bool Function();

class _RegisteredDirtyGuard {
  final GovernanceDirtyChecker isDirty;
  final String title;
  final String description;

  const _RegisteredDirtyGuard({
    required this.isDirty,
    required this.title,
    required this.description,
  });
}

/// Tracks the active dirty-state checker for a form hosted inside
/// `showGovernanceEditorDialog` or an inline governance stage.
class GovernanceEditorDirtyRegistry {
  final List<_RegisteredDirtyGuard> _guards = [];
  bool _confirmingDiscard = false;

  void register(
    GovernanceDirtyChecker checker, {
    String title = kDefaultGovernanceDiscardTitle,
    String description = kDefaultGovernanceDiscardDescription,
  }) {
    _guards.removeWhere((g) => g.isDirty == checker);
    _guards.add(
      _RegisteredDirtyGuard(
        isDirty: checker,
        title: title,
        description: description,
      ),
    );
  }

  void unregister(GovernanceDirtyChecker checker) {
    _guards.removeWhere((g) => g.isDirty == checker);
  }

  bool get isDirty => _guards.any((g) => g.isDirty());

  ({String title, String description}) get activePromptCopy {
    for (final g in _guards.reversed) {
      if (g.isDirty()) {
        return (title: g.title, description: g.description);
      }
    }
    return (
      title: kDefaultGovernanceDiscardTitle,
      description: kDefaultGovernanceDiscardDescription,
    );
  }

  /// Prompts the user to discard unsaved edits if any registered guard is
  /// dirty. Returns `true` when navigation/dismissal may proceed, or `false`
  /// when cancelled or another confirmation prompt is already active.
  Future<bool> confirmDiscardIfDirty(
    BuildContext context, {
    String? title,
    String? description,
  }) async {
    if (_confirmingDiscard) return false;
    if (!isDirty) return true;
    _confirmingDiscard = true;
    final copy = activePromptCopy;
    try {
      return await confirmDiscardGovernanceChanges(
        context,
        title: title ?? copy.title,
        description: description ?? copy.description,
      );
    } finally {
      _confirmingDiscard = false;
    }
  }
}

/// Exposes a [GovernanceEditorDirtyRegistry] to forms hosted inside
/// `showGovernanceEditorDialog` or inline stages so dismissal and navigation
/// share a single discard-confirmation flow.
class GovernanceEditorGuardScope extends InheritedWidget {
  final GovernanceEditorDirtyRegistry registry;

  const GovernanceEditorGuardScope({
    super.key,
    required this.registry,
    required super.child,
  });

  static GovernanceEditorDirtyRegistry? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<GovernanceEditorGuardScope>()
      ?.registry;

  static GovernanceEditorDirtyRegistry? readOf(BuildContext context) => context
      .getInheritedWidgetOfExactType<GovernanceEditorGuardScope>()
      ?.registry;

  @override
  bool updateShouldNotify(covariant GovernanceEditorGuardScope oldWidget) =>
      !identical(registry, oldWidget.registry);
}

/// Provides a [GovernanceEditorGuardScope] if no ancestor scope is already
/// mounted, allowing both full-shell (`LobeShellView`) and standalone
/// (`SettingsStage`) hosts to guard inline editor navigation.
class GovernanceEditorGuardHost extends StatefulWidget {
  final Widget child;

  const GovernanceEditorGuardHost({super.key, required this.child});

  @override
  State<GovernanceEditorGuardHost> createState() =>
      _GovernanceEditorGuardHostState();
}

class _GovernanceEditorGuardHostState extends State<GovernanceEditorGuardHost> {
  final GovernanceEditorDirtyRegistry _ownedRegistry =
      GovernanceEditorDirtyRegistry();

  @override
  Widget build(BuildContext context) {
    final existing = GovernanceEditorGuardScope.maybeOf(context);
    if (existing != null) {
      return widget.child;
    }
    return GovernanceEditorGuardScope(
      registry: _ownedRegistry,
      child: widget.child,
    );
  }
}

/// Checks the nearest [GovernanceEditorGuardScope] before running a navigation
/// action that could unmount an inline governance editor.
Future<bool> confirmDiscardBeforeGovernanceNavigation(
  BuildContext context,
) async {
  final registry = GovernanceEditorGuardScope.readOf(context);
  if (registry == null) return true;
  return registry.confirmDiscardIfDirty(context);
}
