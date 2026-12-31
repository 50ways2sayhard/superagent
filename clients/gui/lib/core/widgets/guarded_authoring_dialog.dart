import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'action_feedback.dart';
import 'app_icon_button.dart';
import 'layout_primitives.dart';
import 'semantic_heading.dart';
import 'app_dialog.dart';

/// Default confirmation copy for discarding unsaved edits across all guarded
/// authoring dialogs and inline governance editors.
const String kDefaultDiscardUnsavedTitle = '放弃未保存的修改？';
const String kDefaultDiscardUnsavedDescription = '当前有尚未保存的更改，离开或关闭后将丢失。';
const String kDefaultDiscardUnsavedConfirmLabel = '放弃修改';
const String kDefaultDiscardUnsavedCancelLabel = '继续编辑';

/// Opens a consistent destructive confirmation dialog before discarding unsaved
/// edits in any modal authoring dialog or inline editor.
///
/// Reuses [showConfirmActionDialog] so all discard confirmations share the same
/// dialog chrome, button keys (`shell.confirmDialog`,
/// `shell.confirmDialog.cancel`, `shell.confirmDialog.confirm`), and destructive
/// styling.
Future<bool> confirmDiscardUnsavedChanges(
  BuildContext context, {
  String title = kDefaultDiscardUnsavedTitle,
  String description = kDefaultDiscardUnsavedDescription,
  String confirmLabel = kDefaultDiscardUnsavedConfirmLabel,
  String cancelLabel = kDefaultDiscardUnsavedCancelLabel,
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

/// Coordinates dirty/busy state and guarded close requests between a hosted
/// authoring form and its enclosing [GuardedDialogShell].
class GuardedDialogController extends ChangeNotifier {
  bool _isDirty;
  bool _isBusy;
  VoidCallback? _onRequestClose;

  GuardedDialogController({bool initialDirty = false, bool initialBusy = false})
    : _isDirty = initialDirty,
      _isBusy = initialBusy;

  bool get isDirty => _isDirty;
  bool get isBusy => _isBusy;

  /// Updates the dirty and/or busy flags and notifies listeners only when a
  /// value changes.
  void update({bool? isDirty, bool? isBusy}) {
    final nextDirty = isDirty ?? _isDirty;
    final nextBusy = isBusy ?? _isBusy;
    if (nextDirty == _isDirty && nextBusy == _isBusy) return;
    _isDirty = nextDirty;
    _isBusy = nextBusy;
    notifyListeners();
  }

  void setDirty(bool value) => update(isDirty: value);

  void setBusy(bool value) => update(isBusy: value);

  /// Forces the enclosing [GuardedDialogShell] to re-evaluate external
  /// `isDirty` / `isBusy` callbacks and repaint its header state.
  void notifyChanged() => notifyListeners();

  /// Requests dismissal through the enclosing [GuardedDialogShell]'s guard
  /// (ignoring dismissal while busy and prompting when dirty).
  void requestClose() => _onRequestClose?.call();

  void _attach(VoidCallback callback) {
    _onRequestClose = callback;
  }

  void _detach(VoidCallback callback) {
    if (_onRequestClose == callback) {
      _onRequestClose = null;
    }
  }
}

/// Opens a guarded modal authoring dialog using [showAppDialog] with
/// `barrierDismissible: false`, responsive viewport constraints, Escape /
/// system-back dismissal interception, active-save close locking, and unsaved
/// draft confirmation.
Future<T?> showGuardedAuthoringDialog<T>(
  BuildContext context, {
  double minWidth = 360,
  double maxWidth = 560,
  double? maxHeight,
  Key? dialogKey,
  String? title,
  Key? closeButtonKey,
  Key? unsavedBadgeKey,
  EdgeInsetsGeometry padding = const EdgeInsets.fromLTRB(22, 20, 22, 18),
  double? contentMaxHeight,
  bool Function()? isDirty,
  bool Function()? isBusy,
  GuardedDialogController? controller,
  Listenable? guardListenable,
  T? cancelResult,
  String discardTitle = kDefaultDiscardUnsavedTitle,
  String discardDescription = kDefaultDiscardUnsavedDescription,
  String discardConfirmLabel = kDefaultDiscardUnsavedConfirmLabel,
  String discardCancelLabel = kDefaultDiscardUnsavedCancelLabel,
  Widget Function(BuildContext dialogContext, Widget child)? dialogWrapper,
  void Function(BuildContext dialogContext)? onRouteCreated,
  required Widget Function(
    BuildContext dialogContext,
    GuardedDialogController guard,
  )
  builder,
}) {
  return showAppDialog<T>(
    context: context,
    barrierDismissible: false,
    builder: (dialogCtx) {
      onRouteCreated?.call(dialogCtx);
      final dialog = SaDialog.custom(
        interceptEscape: false,
        constraints: responsiveDialogConstraints(
          dialogCtx,
          minWidth: minWidth,
          maxWidth: maxWidth,
          maxHeight: maxHeight,
        ),
        child: GuardedDialogShell<T>(
          dialogKey: dialogKey,
          title: title,
          closeButtonKey: closeButtonKey,
          unsavedBadgeKey: unsavedBadgeKey,
          padding: padding,
          maxHeight: contentMaxHeight,
          isDirty: isDirty,
          isBusy: isBusy,
          controller: controller,
          listenable: guardListenable,
          cancelResult: cancelResult,
          discardTitle: discardTitle,
          discardDescription: discardDescription,
          discardConfirmLabel: discardConfirmLabel,
          discardCancelLabel: discardCancelLabel,
          builder: builder,
        ),
      );
      if (dialogWrapper != null) {
        return dialogWrapper(dialogCtx, dialog);
      }
      return dialog;
    },
  );
}

/// Shared modal authoring shell that enforces:
/// - `Actions` handling [DismissIntent] (Escape key)
/// - `FocusScope(autofocus: true)` so Escape routes reliably inside the dialog
/// - `PopScope(canPop: false)` intercepting system back / pop attempts
/// - Active-save close lock while [isBusy] is true
/// - Re-entrant discard confirmation lock when [isDirty] is true
/// - Optional standardized header with title, amber `未保存` badge when dirty,
///   and top-right close button routed through the guarded close flow.
class GuardedDialogShell<T> extends StatefulWidget {
  final Key? dialogKey;
  final String? title;
  final Key? closeButtonKey;
  final Key? unsavedBadgeKey;
  final EdgeInsetsGeometry padding;
  final double? maxHeight;
  final bool Function()? isDirty;
  final bool Function()? isBusy;
  final GuardedDialogController? controller;
  final Listenable? listenable;
  final T? cancelResult;
  final String discardTitle;
  final String discardDescription;
  final String discardConfirmLabel;
  final String discardCancelLabel;
  final Widget Function(BuildContext context, GuardedDialogController guard)
  builder;

  const GuardedDialogShell({
    super.key,
    this.dialogKey,
    this.title,
    this.closeButtonKey,
    this.unsavedBadgeKey,
    this.padding = const EdgeInsets.fromLTRB(22, 20, 22, 18),
    this.maxHeight,
    this.isDirty,
    this.isBusy,
    this.controller,
    this.listenable,
    this.cancelResult,
    this.discardTitle = kDefaultDiscardUnsavedTitle,
    this.discardDescription = kDefaultDiscardUnsavedDescription,
    this.discardConfirmLabel = kDefaultDiscardUnsavedConfirmLabel,
    this.discardCancelLabel = kDefaultDiscardUnsavedCancelLabel,
    required this.builder,
  });

  @override
  State<GuardedDialogShell<T>> createState() => _GuardedDialogShellState<T>();
}

class _GuardedDialogShellState<T> extends State<GuardedDialogShell<T>> {
  GuardedDialogController? _ownedController;
  bool _confirmingDiscard = false;

  GuardedDialogController get _controller =>
      widget.controller ?? (_ownedController ??= GuardedDialogController());

  bool get _effectiveIsDirty =>
      (widget.isDirty?.call() ?? false) || _controller.isDirty;

  bool get _effectiveIsBusy =>
      (widget.isBusy?.call() ?? false) || _controller.isBusy;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onGuardChanged);
    _controller._attach(_handleCloseRequested);
    widget.listenable?.addListener(_onGuardChanged);
  }

  @override
  void didUpdateWidget(covariant GuardedDialogShell<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      final oldCtrl = oldWidget.controller ?? _ownedController;
      oldCtrl?.removeListener(_onGuardChanged);
      oldCtrl?._detach(_handleCloseRequested);
      if (widget.controller != null) {
        _ownedController?.dispose();
        _ownedController = null;
      }
      _controller.addListener(_onGuardChanged);
      _controller._attach(_handleCloseRequested);
    }
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable?.removeListener(_onGuardChanged);
      widget.listenable?.addListener(_onGuardChanged);
    }
  }

  @override
  void dispose() {
    widget.listenable?.removeListener(_onGuardChanged);
    _controller.removeListener(_onGuardChanged);
    _controller._detach(_handleCloseRequested);
    _ownedController?.dispose();
    super.dispose();
  }

  void _onGuardChanged() {
    if (!mounted) return;
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.idle ||
        phase == SchedulerPhase.transientCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      setState(() {});
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
  }

  void _handleCloseRequested() {
    _requestClose();
  }

  Future<void> _requestClose() async {
    if (!mounted || _confirmingDiscard || _effectiveIsBusy) {
      return;
    }
    if (_effectiveIsDirty) {
      _confirmingDiscard = true;
      bool discard = false;
      try {
        discard = await confirmDiscardUnsavedChanges(
          context,
          title: widget.discardTitle,
          description: widget.discardDescription,
          confirmLabel: widget.discardConfirmLabel,
          cancelLabel: widget.discardCancelLabel,
        );
      } finally {
        _confirmingDiscard = false;
      }
      if (!discard || !mounted || _effectiveIsBusy) {
        return;
      }
    }
    Navigator.of(context).pop<T>(widget.cancelResult);
  }

  Widget _buildHeader(BuildContext context, bool isDirty, bool isBusy) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      padding: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: tokens.hairline)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: SemanticHeading(
                    level: 2,
                    child: Text(
                      widget.title!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.body.md.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                if (isDirty) ...[
                  const SizedBox(width: 8),
                  Container(
                    key:
                        widget.unsavedBadgeKey ??
                        const Key('shell.guardedDialog.unsavedBadge'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: tokens.statusWarningSurface,
                      borderRadius: BorderRadius.circular(
                        AppVisualTokens.radiusFull,
                      ),
                      border: Border.all(color: tokens.statusWarningBorder),
                    ),
                    child: Text(
                      '未保存',
                      style: theme.typography.body.xs.copyWith(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: tokens.statusWarning,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          AppIconButton(
            key:
                widget.closeButtonKey ??
                const Key('shell.guardedDialog.closeButton'),
            semanticLabel: '关闭',
            variant: SaButtonVariant.ghost,
            size: SaButtonSize.xs,
            onPress: isBusy ? null : _handleCloseRequested,
            child: const Icon(LucideIcons.x, size: 15),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDirty = _effectiveIsDirty;
    final isBusy = _effectiveIsBusy;
    final resolvedMaxHeight = responsiveDialogMaxHeight(
      context,
      maxHeight: widget.maxHeight ?? 760,
      viewportFraction: 0.88,
      reservedHeight: widget.padding.vertical,
    );

    final body = widget.builder(context, _controller);
    final Widget content = widget.title != null
        ? Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(context, isDirty, isBusy),
              Flexible(child: body),
            ],
          )
        : body;

    Widget wrapped = Padding(
      padding: widget.padding,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: resolvedMaxHeight),
        child: content,
      ),
    );

    if (widget.dialogKey != null) {
      wrapped = KeyedSubtree(key: widget.dialogKey, child: wrapped);
    }

    final trimmedTitle = widget.title?.trim();
    return Semantics(
      role: SemanticsRole.dialog,
      container: true,
      explicitChildNodes: true,
      scopesRoute: true,
      namesRoute: trimmedTitle != null && trimmedTitle.isNotEmpty,
      label: trimmedTitle != null && trimmedTitle.isNotEmpty
          ? trimmedTitle
          : null,
      child: Actions(
        actions: <Type, Action<Intent>>{
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              _requestClose();
              return null;
            },
          ),
        },
        child: FocusScope(
          autofocus: true,
          child: PopScope<Object?>(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) return;
              _requestClose();
            },
            child: wrapped,
          ),
        ),
      ),
    );
  }
}
