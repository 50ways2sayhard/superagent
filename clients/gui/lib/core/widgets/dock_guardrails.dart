import 'dart:async';

import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import 'package:material_ui/material_ui.dart';

import '../theme/app_visual_tokens.dart';
import 'action_feedback.dart';
import 'error_callout.dart';
import 'live_status_region.dart';

import 'package:superagent_ui/superagent_ui.dart';

/// Shared destructive-action confirmation helper for Right Dock controls.
///
/// Built on [showConfirmActionDialog] with busy-state gating and post-dialog
/// mount/busy re-checks so concurrent or stale clicks never double-execute.
class DockActionConfirm {
  const DockActionConfirm._();

  static bool _dialogOpen = false;

  /// Prompts the user with a uniform confirmation dialog before invoking
  /// [onConfirmed].
  ///
  /// - If [busy] is `true` (or [isBusy] returns `true`), returns `false`
  ///   immediately without opening a dialog.
  /// - If [requireConfirm] is `false`, invokes [onConfirmed] directly and
  ///   returns `true`.
  /// - Prevents rapid double-taps from stacking multiple confirmation dialogs.
  /// - Re-checks `context.mounted` and [isBusy] after the dialog resolves.
  static Future<bool> confirmAndRun(
    BuildContext context, {
    required String title,
    required String description,
    required String confirmLabel,
    String cancelLabel = '取消',
    bool destructive = true,
    bool busy = false,
    bool Function()? isBusy,
    bool requireConfirm = true,
    Key? confirmButtonKey,
    required FutureOr<void> Function() onConfirmed,
  }) async {
    if (busy || (isBusy?.call() ?? false)) return false;
    if (!requireConfirm) {
      await onConfirmed();
      return true;
    }
    if (_dialogOpen) return false;
    _dialogOpen = true;
    final bool confirmed;
    try {
      confirmed = await showConfirmActionDialog(
        context,
        title: title,
        description: description,
        confirmLabel: confirmLabel,
        cancelLabel: cancelLabel,
        destructive: destructive,
        confirmButtonKey: confirmButtonKey,
      );
    } finally {
      _dialogOpen = false;
    }
    if (!confirmed || !context.mounted) return false;
    if (isBusy?.call() ?? false) return false;
    await onConfirmed();
    return true;
  }
}

/// Visual tone for [DockStatusBanner].
enum DockStatusBannerTone {
  /// Error / failure recovery banner backed by [ErrorCallout].
  error,

  /// Neutral informational / exited-session recovery banner.
  info,
}

/// Shared inline recovery banner for Right Dock tabs (context fetch errors,
/// exited terminal sessions, editor conflict/save banners, etc.).
///
/// Keeps all interactive controls ([actionLabel]/[onAction] and [actions])
/// outside [LiveStatusRegion] so screen readers announce status updates without
/// hiding recovery controls.
class DockStatusBanner extends StatelessWidget {
  final DockStatusBannerTone tone;
  final String message;
  final IconData icon;
  final String? actionLabel;
  final VoidCallback? onAction;
  final bool actionBusy;
  final Key? actionKey;
  final List<Widget> actions;
  final bool flush;
  final EdgeInsetsGeometry? margin;
  final EdgeInsetsGeometry padding;

  /// When `true` (default), wraps [message] in a [LiveStatusRegion]. Set to
  /// `false` when an adjacent widget already announces the same status
  /// transition so screen readers do not announce it twice.
  final bool announce;

  const DockStatusBanner.error({
    super.key,
    required this.message,
    this.icon = LucideIcons.triangleAlert,
    this.actionLabel,
    this.onAction,
    this.actionBusy = false,
    this.actionKey,
    this.actions = const [],
    this.flush = false,
    this.margin,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    this.announce = true,
  }) : tone = DockStatusBannerTone.error;

  const DockStatusBanner.info({
    super.key,
    required this.message,
    this.icon = LucideIcons.terminal,
    this.actionLabel,
    this.onAction,
    this.actionBusy = false,
    this.actionKey,
    this.actions = const [],
    this.flush = false,
    this.margin,
    this.padding = const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    this.announce = true,
  }) : tone = DockStatusBannerTone.info;

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final isError = tone == DockStatusBannerTone.error;
    final foregroundColor = isError ? tokens.dangerText : tokens.textPrimary;
    final iconColor = isError ? tokens.dangerText : tokens.textSecondary;

    final actionWidget = (actionLabel != null && onAction != null)
        ? SaButton.custom(
            key: actionKey,
            variant: SaButtonVariant.outline,
            size: SaButtonSize.xs,
            mainAxisSize: MainAxisSize.min,
            onPressed: actionBusy ? null : onAction,
            child: Text(actionLabel!),
          )
        : null;

    final trailingWidgets = <Widget>[?actionWidget, ...actions];

    final messageText = Text(
      message,
      style: theme.typography.body.xs.copyWith(
        color: foregroundColor,
        fontWeight: flush ? null : FontWeight.w500,
      ),
    );

    Widget buildContent(Widget messageRegion) {
      final iconSize = flush ? 14.0 : 15.0;
      final iconGap = flush ? 6.0 : 8.0;

      if (trailingWidgets.length > 1) {
        return Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          alignment: WrapAlignment.spaceBetween,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: iconSize, color: iconColor),
                SizedBox(width: iconGap),
                Flexible(child: messageRegion),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < trailingWidgets.length; i++) ...[
                  if (i > 0) const SizedBox(width: 6),
                  trailingWidgets[i],
                ],
              ],
            ),
          ],
        );
      }

      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(icon, size: iconSize, color: iconColor),
          SizedBox(width: iconGap),
          Expanded(child: messageRegion),
          if (trailingWidgets.isNotEmpty) ...[
            const SizedBox(width: 8),
            trailingWidgets.first,
          ],
        ],
      );
    }

    if (flush) {
      return Container(
        width: double.infinity,
        margin: margin,
        padding: padding,
        decoration: BoxDecoration(
          color: isError ? tokens.dangerSurface : tokens.softCard,
          border: Border(bottom: BorderSide(color: tokens.hairline)),
        ),
        child: buildContent(
          announce
              ? LiveStatusRegion(
                  label: message,
                  kind: isError ? LiveStatusKind.alert : LiveStatusKind.status,
                  child: messageText,
                )
              : messageText,
        ),
      );
    }

    if (isError) {
      return ErrorCallout.custom(
        width: double.infinity,
        margin: margin,
        padding: padding,
        borderRadius: AppVisualTokens.radiusSm,
        child: buildContent(
          announce
              ? LiveStatusRegion(
                  label: message,
                  kind: LiveStatusKind.alert,
                  child: messageText,
                )
              : messageText,
        ),
      );
    }

    return Container(
      width: double.infinity,
      margin: margin,
      padding: padding,
      decoration: BoxDecoration(
        color: tokens.softCard,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusSm),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: buildContent(
        announce
            ? LiveStatusRegion(
                label: message,
                kind: LiveStatusKind.status,
                child: messageText,
              )
            : messageText,
      ),
    );
  }
}
