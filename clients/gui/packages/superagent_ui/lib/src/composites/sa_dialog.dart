import 'package:flutter/semantics.dart' show SemanticsRole;
import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../base/sa_button.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_theme.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Displays a modal [SaDialog] with `240ms easePanel` entrance/exit (or
/// `150ms linear` opacity fade under reduced motion).
///
/// Captures inherited themes from [context] so [SaTheme] and host theme scopes
/// remain available inside the dialog route even when [useRootNavigator] is
/// `true`.
Future<T?> showSaDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool useRootNavigator = false,
  String barrierLabel = '关闭弹窗',
  bool? reducedMotionOverride,
}) {
  final tokens = SaTheme.of(context);
  final reduced = SaMotion.isReduced(context, override: reducedMotionOverride);
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  final capturedThemes = InheritedTheme.capture(
    from: context,
    to: navigator.context,
  );
  return navigator.push<T>(
    RawDialogRoute<T>(
      barrierDismissible: barrierDismissible,
      barrierColor: tokens.scrim,
      barrierLabel: barrierLabel,
      transitionDuration: reduced
          ? SaMotion.reducedMotion
          : SaMotion.disclosure,
      pageBuilder: (dialogContext, _, _) => capturedThemes.wrap(
        Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
            child: builder(dialogContext),
          ),
        ),
      ),
      transitionBuilder: (context, anim, _, child) {
        final op = (reduced ? SaMotion.linear : SaMotion.easeOutCubic)
            .transform(anim.value)
            .clamp(0.0, 1.0);
        if (reduced) {
          return FadeTransition(
            opacity: AlwaysStoppedAnimation<double>(op),
            child: child,
          );
        }
        final geo = SaMotion.easePanel.transform(anim.value);
        return Opacity(
          opacity: op,
          child: Transform.scale(scale: 0.96 + 0.04 * geo, child: child),
        );
      },
    ),
  );
}

/// Unified single-surface modal confirmation dialog matching
/// `docs/components/sadialog.md`.
///
/// Intentionally avoids any `border-t` divider or separate footer background so
/// visual weight stays focused on the title and description. Action buttons use
/// a compact `28px` height.
///
/// Use [SaDialog.custom] to host complex form, viewer, or guarded authoring
/// content inside the identical elevated surface shell.
class SaDialog extends StatelessWidget {
  const SaDialog({
    required this.title,
    required this.description,
    this.confirmLabel = '确认',
    this.cancelLabel = '取消',
    this.destructive = false,
    this.icon,
    this.confirmKey,
    this.cancelKey,
    this.closeKey,
    this.constraints,
    this.onConfirm,
    this.onCancel,
    this.onClose,
    super.key,
  }) : _customChild = null,
       _clipBehavior = Clip.none,
       _interceptEscape = true,
       _namesRoute = true,
       _semanticLabel = title,
       _onDismiss = null;

  /// Creates a single-surface [SaDialog] hosting arbitrary custom [child]
  /// content (forms, lightboxes, guarded authoring shells, etc.).
  const SaDialog.custom({
    required Widget child,
    this.constraints,
    Clip clipBehavior = Clip.antiAlias,
    bool interceptEscape = true,
    VoidCallback? onDismiss,
    String? semanticLabel,
    bool namesRoute = false,
    super.key,
  }) : _customChild = child,
       // ignore: prefer_initializing_formals
       _clipBehavior = clipBehavior,
       // ignore: prefer_initializing_formals
       _interceptEscape = interceptEscape,
       // ignore: prefer_initializing_formals
       _namesRoute = namesRoute,
       // ignore: prefer_initializing_formals
       _semanticLabel = semanticLabel,
       // ignore: prefer_initializing_formals
       _onDismiss = onDismiss,
       title = '',
       description = '',
       confirmLabel = '',
       cancelLabel = '',
       destructive = false,
       icon = null,
       confirmKey = null,
       cancelKey = null,
       closeKey = null,
       onConfirm = null,
       onCancel = null,
       onClose = null;

  final String title;
  final String description;
  final String confirmLabel;
  final String cancelLabel;
  final bool destructive;
  final Widget? icon;
  final Key? confirmKey;
  final Key? cancelKey;
  final Key? closeKey;
  final BoxConstraints? constraints;
  final VoidCallback? onConfirm;
  final VoidCallback? onCancel;
  final VoidCallback? onClose;

  final Widget? _customChild;
  final Clip _clipBehavior;
  final bool _interceptEscape;
  final bool _namesRoute;
  final String? _semanticLabel;
  final VoidCallback? _onDismiss;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final outerRadius = BorderRadius.circular(SaTokens.radiusLg);
    final innerRadius = BorderRadius.circular(SaTokens.radiusLg - 1);

    void dismiss() {
      if (_onDismiss != null) {
        _onDismiss();
      } else if (onClose != null) {
        onClose!();
      } else if (onCancel != null) {
        onCancel!();
      } else {
        Navigator.of(context).maybePop(_customChild != null ? null : false);
      }
    }

    final Widget surfaceContent;
    if (_customChild != null) {
      final Widget clipped = _clipBehavior == Clip.none
          ? _customChild
          : ClipRRect(borderRadius: innerRadius, child: _customChild);
      surfaceContent = Container(
        decoration: BoxDecoration(
          color: t.overlayBg,
          borderRadius: outerRadius,
          boxShadow: t.dialogShadow,
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: outerRadius,
          border: Border.all(color: t.overlayBorder),
        ),
        child: clipped,
      );
    } else {
      surfaceContent = Container(
        padding: const EdgeInsets.all(SaTokens.spaceXl),
        decoration: BoxDecoration(
          color: t.overlayBg,
          borderRadius: outerRadius,
          boxShadow: t.dialogShadow,
        ),
        foregroundDecoration: BoxDecoration(
          borderRadius: outerRadius,
          border: Border.all(color: t.overlayBorder),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (icon != null) ...<Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 1, right: 8),
                    child: icon!,
                  ),
                ],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Semantics(
                        header: true,
                        headingLevel: 2,
                        child: Text(
                          title,
                          textHeightBehavior: SaTypography.textHeightBehavior,
                          style: SaTypography.labelLg.copyWith(
                            color: t.onSurface,
                            fontWeight: SaTypography.weightSemibold,
                          ),
                        ),
                      ),
                      const SizedBox(height: SaTokens.spaceXs),
                      Text(
                        description,
                        textHeightBehavior: SaTypography.textHeightBehavior,
                        style: SaTypography.bodySm.copyWith(
                          color: t.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: SaTokens.spaceSm),
                SaIconButton(
                  key: closeKey,
                  icon: const SaIcon(SaIconKind.close, size: 16),
                  semanticLabel: '关闭',
                  size: 28,
                  iconSize: 16,
                  onPressed: dismiss,
                ),
              ],
            ),
            const SizedBox(height: SaTokens.spaceLg),
            // Compact 28px buttons, single unified surface (no footer divider).
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: <Widget>[
                SaButton(
                  key: cancelKey,
                  label: cancelLabel,
                  variant: SaButtonVariant.secondary,
                  size: SaButtonSize.sm,
                  minWidth: 64,
                  onPressed: () {
                    if (onCancel != null) {
                      onCancel!();
                    } else {
                      Navigator.of(context).maybePop(false);
                    }
                  },
                ),
                const SizedBox(width: SaTokens.spaceSm),
                SaButton(
                  key: confirmKey,
                  label: confirmLabel,
                  variant: destructive
                      ? SaButtonVariant.destructive
                      : SaButtonVariant.primary,
                  size: SaButtonSize.sm,
                  minWidth: 64,
                  onPressed: () {
                    if (onConfirm != null) {
                      onConfirm!();
                    } else {
                      Navigator.of(context).maybePop(true);
                    }
                  },
                ),
              ],
            ),
          ],
        ),
      );
    }

    Widget framed = ConstrainedBox(
      constraints: constraints ?? const BoxConstraints(maxWidth: 448),
      child: surfaceContent,
    );

    if (_interceptEscape) {
      framed = Actions(
        actions: <Type, Action<Intent>>{
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              dismiss();
              return null;
            },
          ),
        },
        child: FocusScope(autofocus: true, child: framed),
      );
    }

    return Semantics(
      role: SemanticsRole.dialog,
      container: true,
      explicitChildNodes: true,
      scopesRoute: true,
      namesRoute: _namesRoute,
      label: _semanticLabel,
      child: framed,
    );
  }
}
