import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'app_dialog.dart';
import 'app_icon_button.dart';
import 'layout_primitives.dart';
import 'live_status_region.dart';

/// Opens a SuperAgent confirmation modal for destructive or high-impact actions.
/// Returns `true` only when the user explicitly clicks the confirm button.
Future<bool> showConfirmActionDialog(
  BuildContext context, {
  required String title,
  required String description,
  required String confirmLabel,
  String cancelLabel = '取消',
  bool destructive = false,
  Key? confirmButtonKey,
}) async {
  final result = await showAppDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) {
      final t = SaTheme.of(dialogContext);
      return KeyedSubtree(
        key: const Key('shell.confirmDialog'),
        child: SaDialog(
          title: title,
          description: description,
          confirmLabel: confirmLabel,
          cancelLabel: cancelLabel,
          destructive: destructive,
          icon: SaIcon(
            destructive ? SaIconKind.warning : SaIconKind.help,
            size: 18,
            color: destructive ? t.error : t.primary,
          ),
          cancelKey: const Key('shell.confirmDialog.cancel'),
          confirmKey:
              confirmButtonKey ?? const Key('shell.confirmDialog.confirm'),
          constraints: responsiveDialogConstraints(
            dialogContext,
            minWidth: 320,
            maxWidth: 460,
            maxHeight: 520,
          ),
          onCancel: () => Navigator.of(dialogContext).pop(false),
          onConfirm: () => Navigator.of(dialogContext).pop(true),
          onClose: () => Navigator.of(dialogContext).pop(false),
        ),
      );
    },
  );
  return result == true;
}

/// Visual severity of an [ActionToastHost] notification.
enum ActionToastSeverity {
  /// Confirmation or advisory status (`LucideIcons.circleCheck`, `LiveStatusKind.status`).
  info,

  /// Failure or error alert (`LucideIcons.triangleAlert`, `LiveStatusKind.alert`).
  error,
}

class _ActiveToast {
  final int id;
  final String message;
  final ActionToastSeverity severity;
  final String? actionLabel;
  final VoidCallback? onAction;

  const _ActiveToast({
    required this.id,
    required this.message,
    this.severity = ActionToastSeverity.info,
    this.actionLabel,
    this.onAction,
  });
}

/// Controller exposed via [ActionToastScope] so any shell widget can surface
/// reversible action toasts (with 5s auto-dismiss), lightweight confirmations,
/// or destructive error alerts.
class ActionToastController {
  final VoidCallback Function({
    required String message,
    ActionToastSeverity severity,
    String? actionLabel,
    VoidCallback? onAction,
    Duration duration,
  })
  _show;

  const ActionToastController._(this._show);

  /// Shows a reversible toast with an undo action and returns a targeted
  /// dismiss handle that closes only this toast instance if it is still active.
  VoidCallback showUndo({
    required String message,
    String undoLabel = '撤销',
    required VoidCallback onUndo,
    Duration duration = const Duration(seconds: 5),
  }) {
    return _show(
      message: message,
      severity: ActionToastSeverity.info,
      actionLabel: undoLabel,
      onAction: onUndo,
      duration: duration,
    );
  }

  void showInfo(
    String message, {
    Duration duration = const Duration(seconds: 4),
  }) {
    _show(
      message: message,
      severity: ActionToastSeverity.info,
      duration: duration,
    );
  }

  void showError(
    String message, {
    String retryLabel = '重试',
    VoidCallback? onRetry,
    Duration duration = const Duration(seconds: 6),
  }) {
    _show(
      message: message,
      severity: ActionToastSeverity.error,
      actionLabel: onRetry != null ? retryLabel : null,
      onAction: onRetry,
      duration: duration,
    );
  }
}

class ActionToastScope extends InheritedWidget {
  final ActionToastController controller;

  const ActionToastScope({
    super.key,
    required this.controller,
    required super.child,
  });

  static ActionToastController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ActionToastScope>()
      ?.controller;

  static ActionToastController of(BuildContext context) {
    final ctrl = maybeOf(context);
    assert(ctrl != null, 'ActionToastScope not found in widget tree');
    return ctrl!;
  }

  @override
  bool updateShouldNotify(covariant ActionToastScope oldWidget) => false;
}

/// Hosts reversible/info toasts floating cleanly at bottom-center within the
/// active stage bounds and guarantees any pending auto-dismiss timer is
/// cancelled on dispose (test-safe).
class ActionToastHost extends StatefulWidget {
  final Widget child;

  /// Extra bottom clearance (e.g. above [_CompactBottomNav] on compact
  /// viewports or above an active center-stage composer).
  final double bottomInset;

  /// Extra leading-edge horizontal clearance (e.g. [LeftSidebarPane] width)
  /// so toasts center over the center stage in both LTR and RTL layouts.
  final double startInset;

  /// Extra trailing-edge horizontal clearance (e.g. docked [RightDockPane]
  /// width) so toasts center over the center stage and stay clear of
  /// right-dock controls.
  final double endInset;

  const ActionToastHost({
    super.key,
    required this.child,
    this.bottomInset = 0,
    this.startInset = 0,
    this.endInset = 0,
  });

  @override
  State<ActionToastHost> createState() => _ActionToastHostState();
}

class _ActionToastHostState extends State<ActionToastHost> {
  late final ActionToastController _controller = ActionToastController._(
    _enqueueToast,
  );
  _ActiveToast? _toast;
  Timer? _dismissTimer;
  int _nextId = 0;

  @override
  void dispose() {
    _dismissTimer?.cancel();
    _dismissTimer = null;
    super.dispose();
  }

  VoidCallback _enqueueToast({
    required String message,
    ActionToastSeverity severity = ActionToastSeverity.info,
    String? actionLabel,
    VoidCallback? onAction,
    Duration duration = const Duration(seconds: 5),
  }) {
    if (!mounted) return () {};
    _dismissTimer?.cancel();
    final id = ++_nextId;
    setState(() {
      _toast = _ActiveToast(
        id: id,
        message: message,
        severity: severity,
        actionLabel: actionLabel,
        onAction: onAction,
      );
    });
    _dismissTimer = Timer(duration, () {
      if (!mounted || _toast?.id != id) return;
      setState(() => _toast = null);
    });
    return () => _dismissById(id);
  }

  void _dismissById(int id) {
    if (!mounted || _toast?.id != id) return;
    _dismissTimer?.cancel();
    _dismissTimer = null;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.idle) {
      setState(() => _toast = null);
    } else {
      _toast = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    }
  }

  void _dismiss() {
    _dismissTimer?.cancel();
    _dismissTimer = null;
    if (_toast == null) return;
    setState(() => _toast = null);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final theme = context.theme;
    final tokens = context.visualTokens;
    final toast = _toast;
    final isError = toast?.severity == ActionToastSeverity.error;
    final outerRadius = BorderRadius.circular(SaTokens.radiusDefault);
    final innerRadius = BorderRadius.circular(SaTokens.radiusDefault);
    return ActionToastScope(
      controller: _controller,
      child: Stack(
        children: [
          widget.child,
          if (toast != null)
            PositionedDirectional(
              bottom:
                  16 +
                  math.max(0.0, widget.bottomInset) +
                  MediaQuery.viewPaddingOf(context).bottom,
              start: 16 + math.max(0.0, widget.startInset),
              end: 16 + math.max(0.0, widget.endInset),
              child: Align(
                alignment: Alignment.bottomCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  // live-region-static
                  child: Container(
                    key: const Key('shell.actionToast'),
                    decoration: BoxDecoration(
                      color: isError ? tokens.dangerSurface : t.overlayBg,
                      borderRadius: outerRadius,
                      boxShadow: t.overlayShadow,
                    ),
                    foregroundDecoration: BoxDecoration(
                      borderRadius: outerRadius,
                      border: Border.all(
                        color: isError ? tokens.alertBorder : t.overlayBorder,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: innerRadius,
                      child: _buildToastContent(
                        theme: theme,
                        tokens: tokens,
                        toast: toast,
                        isError: isError,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildToastContent({
    required AppThemeData theme,
    required AppVisualTokens tokens,
    required _ActiveToast toast,
    required bool isError,
  }) {
    final accentColor = isError ? tokens.dangerText : theme.colors.primary;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isError ? LucideIcons.triangleAlert : LucideIcons.circleCheck,
            size: 16,
            color: accentColor,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: LiveStatusRegion(
              label: toast.message,
              kind: isError ? LiveStatusKind.alert : LiveStatusKind.status,
              child: Text(
                toast.message,
                style: theme.typography.body.xs.copyWith(
                  fontWeight: FontWeight.w500,
                  color: isError ? tokens.dangerText : null,
                ),
              ),
            ),
          ),
          if (toast.actionLabel != null && toast.onAction != null) ...[
            const SizedBox(width: 10),
            SaButton.custom(
              key: isError
                  ? const Key('shell.actionToast.retry')
                  : const Key('shell.actionToast.undo'),
              variant: isError
                  ? SaButtonVariant.outline
                  : SaButtonVariant.secondary,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: () {
                final callback = toast.onAction;
                _dismiss();
                callback?.call();
              },
              child: Text(toast.actionLabel!),
            ),
          ],
          const SizedBox(width: 4),
          AppIconButton(
            key: const Key('shell.actionToast.dismiss'),
            semanticLabel: '关闭提示',
            variant: SaButtonVariant.ghost,
            size: SaButtonSize.xs,
            onPress: _dismiss,
            child: Icon(
              LucideIcons.x,
              size: 13,
              color: isError ? tokens.dangerText : null,
            ),
          ),
        ],
      ),
    );
  }
}

/// Full-width inline danger banner for surfacing failed mutations directly
/// inside detail views or management stages, with optional Retry and Dismiss
/// controls. Uses [AppVisualTokens] for light/dark theme consistency and
/// announces only the message text via [LiveStatusRegion] with
/// [LiveStatusKind.alert].
class InlineErrorBanner extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  final String retryLabel;
  final bool retryDisabled;
  final VoidCallback? onDismiss;
  final Key? retryKey;
  final Key? dismissKey;

  const InlineErrorBanner({
    super.key,
    required this.message,
    this.onRetry,
    this.retryLabel = '重试',
    this.retryDisabled = false,
    this.onDismiss,
    this.retryKey,
    this.dismissKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: tokens.dangerSurface,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusLg),
        border: Border.all(color: tokens.alertBorder),
      ),
      child: Row(
        children: [
          Icon(LucideIcons.triangleAlert, size: 16, color: tokens.dangerText),
          const SizedBox(width: 10),
          Expanded(
            child: LiveStatusRegion(
              label: message,
              kind: LiveStatusKind.alert,
              child: Text(
                message,
                style: theme.typography.body.xs.copyWith(
                  color: tokens.dangerText,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
          if (onRetry != null) ...[
            const SizedBox(width: 10),
            SaButton.custom(
              key: retryKey,
              variant: SaButtonVariant.outline,
              size: SaButtonSize.xs,
              mainAxisSize: MainAxisSize.min,
              onPressed: retryDisabled ? null : onRetry,
              child: Text(retryLabel),
            ),
          ],
          if (onDismiss != null) ...[
            const SizedBox(width: 4),
            AppIconButton(
              key: dismissKey,
              semanticLabel: '关闭错误提示',
              variant: SaButtonVariant.ghost,
              size: SaButtonSize.xs,
              onPress: onDismiss,
              child: Icon(LucideIcons.x, size: 14, color: tokens.dangerText),
            ),
          ],
        ],
      ),
    );
  }
}
