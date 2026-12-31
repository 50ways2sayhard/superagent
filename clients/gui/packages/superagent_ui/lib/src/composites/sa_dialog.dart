import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../base/sa_button.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Displays a modal [SaDialog] with `240ms easePanel` entrance/exit (or
/// `150ms linear` opacity fade under reduced motion).
Future<T?> showSaDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  bool? reducedMotionOverride,
}) {
  final tokens = context.saTokens;
  final reduced = SaMotion.isReduced(context, override: reducedMotionOverride);
  return Navigator.of(context, rootNavigator: true).push<T>(
    PageRouteBuilder<T>(
      opaque: false,
      barrierDismissible: barrierDismissible,
      barrierColor: tokens.scrim,
      barrierLabel: '关闭弹窗',
      transitionDuration: reduced
          ? SaMotion.reducedMotion
          : SaMotion.disclosure,
      reverseTransitionDuration: reduced
          ? SaMotion.reducedMotion
          : SaMotion.navRow,
      pageBuilder: (dialogContext, _, _) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: builder(dialogContext),
        ),
      ),
      transitionsBuilder: (context, anim, _, child) {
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
class SaDialog extends StatelessWidget {
  const SaDialog({
    required this.title,
    required this.description,
    this.confirmLabel = '确认',
    this.cancelLabel = '取消',
    this.destructive = false,
    this.onConfirm,
    this.onCancel,
    this.onClose,
    super.key,
  });

  final String title;
  final String description;
  final String confirmLabel;
  final String cancelLabel;
  final bool destructive;
  final VoidCallback? onConfirm;
  final VoidCallback? onCancel;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    void dismiss() {
      if (onClose != null) {
        onClose!();
      } else if (onCancel != null) {
        onCancel!();
      } else {
        Navigator.of(context, rootNavigator: true).maybePop(false);
      }
    }

    return Semantics(
      scopesRoute: true,
      explicitChildNodes: true,
      namesRoute: true,
      label: title,
      child: FocusScope(
        autofocus: true,
        child: Focus(
          onKeyEvent: (_, event) {
            if (event is KeyDownEvent &&
                event.logicalKey == LogicalKeyboardKey.escape) {
              dismiss();
              return KeyEventResult.handled;
            }
            return KeyEventResult.ignored;
          },
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 448),
            child: Container(
              padding: const EdgeInsets.all(SaTokens.spaceXl),
              decoration: BoxDecoration(
                color: t.overlayBg,
                borderRadius: BorderRadius.circular(SaTokens.radiusLg),
                boxShadow: t.dialogShadow,
              ),
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.circular(SaTokens.radiusLg),
                border: Border.all(color: t.overlayBorder),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              title,
                              textHeightBehavior:
                                  SaTypography.textHeightBehavior,
                              style: SaTypography.labelLg.copyWith(
                                color: t.onSurface,
                                fontWeight: SaTypography.weightSemibold,
                              ),
                            ),
                            const SizedBox(height: SaTokens.spaceXs),
                            Text(
                              description,
                              textHeightBehavior:
                                  SaTypography.textHeightBehavior,
                              style: SaTypography.bodySm.copyWith(
                                color: t.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: SaTokens.spaceSm),
                      SaIconButton(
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
                      _CompactDialogButton(
                        label: cancelLabel,
                        primary: false,
                        destructive: false,
                        onPressed: () {
                          if (onCancel != null) {
                            onCancel!();
                          } else {
                            Navigator.of(
                              context,
                              rootNavigator: true,
                            ).maybePop(false);
                          }
                        },
                      ),
                      const SizedBox(width: SaTokens.spaceSm),
                      _CompactDialogButton(
                        label: confirmLabel,
                        primary: true,
                        destructive: destructive,
                        onPressed: () {
                          if (onConfirm != null) {
                            onConfirm!();
                          } else {
                            Navigator.of(
                              context,
                              rootNavigator: true,
                            ).maybePop(true);
                          }
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _CompactDialogButton extends StatefulWidget {
  const _CompactDialogButton({
    required this.label,
    required this.primary,
    required this.destructive,
    required this.onPressed,
  });

  final String label;
  final bool primary;
  final bool destructive;
  final VoidCallback onPressed;

  @override
  State<_CompactDialogButton> createState() => _CompactDialogButtonState();
}

class _CompactDialogButtonState extends State<_CompactDialogButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final secondaryBase = t.isDark
        ? Color.alphaBlend(const Color(0x0FFFFFFF), t.overlayBg)
        : t.surface;
    final bg = widget.primary
        ? (widget.destructive ? t.error : t.primary)
        : (_pressed
              ? Color.alphaBlend(t.overlaySelectedBg, secondaryBase)
              : _hovered
              ? Color.alphaBlend(t.overlayHoverBg, secondaryBase)
              : secondaryBase);
    final fg = widget.primary
        ? (widget.destructive ? t.onError : t.onPrimary)
        : t.onSurface;
    final border = widget.primary
        ? bg.withValues(alpha: 0)
        : t.onSurface.withValues(alpha: t.isDark ? 0.22 : 0.24);

    return Semantics(
      button: true,
      label: widget.label,
      child: AnimatedOpacity(
        duration: SaMotion.resizeHandle,
        opacity: widget.primary
            ? (_pressed
                  ? 0.80
                  : _hovered
                  ? 0.90
                  : 1.0)
            : 1.0,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() {
            _hovered = false;
            _pressed = false;
          }),
          child: GestureDetector(
            onTapDown: (_) => setState(() => _pressed = true),
            onTapUp: (_) => setState(() => _pressed = false),
            onTapCancel: () => setState(() => _pressed = false),
            onTap: widget.onPressed,
            child: AnimatedContainer(
              duration: SaMotion.navRow,
              curve: SaMotion.linear,
              height: 28,
              constraints: const BoxConstraints(minWidth: 64),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                border: Border.all(color: border),
                boxShadow: !widget.primary && !t.isDark
                    ? const <BoxShadow>[
                        BoxShadow(
                          color: Color(0x0D000000),
                          blurRadius: 2,
                          offset: Offset(0, 1),
                        ),
                      ]
                    : null,
              ),
              alignment: Alignment.center,
              child: Text(
                widget.label,
                maxLines: 1,
                textHeightBehavior: SaTypography.textHeightBehavior,
                style: SaTypography.labelSm.copyWith(color: fg, height: 1.0),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
