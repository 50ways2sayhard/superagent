import 'package:material_ui/material_ui.dart';

import '../../../../core/widgets/action_feedback.dart';

/// Default confirmation copy for discarding unsaved edits in governance editors.
const String kDefaultGovernanceDiscardTitle = '放弃未保存的修改？';
const String kDefaultGovernanceDiscardDescription = '当前有尚未保存的更改，离开或关闭后将丢失。';
const String kDefaultGovernanceDiscardConfirmLabel = '放弃修改';
const String kDefaultGovernanceDiscardCancelLabel = '继续编辑';

/// Opens a consistent destructive confirmation dialog before discarding unsaved
/// edits in any governance inline editor or modal dialog.
///
/// Reuses [showConfirmActionDialog] so all governance editors share the same
/// dialog chrome, button keys, and destructive visual treatment.
Future<bool> confirmDiscardGovernanceChanges(
  BuildContext context, {
  String title = kDefaultGovernanceDiscardTitle,
  String description = kDefaultGovernanceDiscardDescription,
  String confirmLabel = kDefaultGovernanceDiscardConfirmLabel,
  String cancelLabel = kDefaultGovernanceDiscardCancelLabel,
}) {
  return showConfirmActionDialog(
    context,
    title: title,
    description: description,
    confirmLabel: confirmLabel,
    cancelLabel: cancelLabel,
    destructive: true,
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
/// `showGovernanceEditorDialog`.
class GovernanceEditorDirtyRegistry {
  final List<_RegisteredDirtyGuard> _guards = [];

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
}

/// Exposes a [GovernanceEditorDirtyRegistry] to forms hosted inside
/// `showGovernanceEditorDialog` so Cancel, Close, and system back / Escape
/// dismissal share a single discard-confirmation flow.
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

  @override
  bool updateShouldNotify(covariant GovernanceEditorGuardScope oldWidget) =>
      !identical(registry, oldWidget.registry);
}
