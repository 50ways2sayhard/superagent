import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Minimalist dashed empty-state placeholder matching
/// `docs/components/saemptystate_saerrorstate.md`.
///
/// Zero heavy illustrations — uses a crisp `36×36px` icon box, headline,
/// concise body, and optional compact `28px` secondary action button.
class SaEmptyState extends StatelessWidget {
  const SaEmptyState({
    required this.title,
    required this.description,
    this.icon,
    this.actionLabel,
    this.onAction,
    super.key,
  });

  final String title;
  final String description;
  final Widget? icon;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final borderColor = t.isDark ? t.overlayBorder : t.outlineVariant;
    final iconBg = t.isDark ? t.surfaceContainerHigh : t.surfaceContainer;

    return CustomPaint(
      painter: _DashedBorderPainter(
        color: borderColor,
        radius: SaTokens.radiusDefault,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: iconBg,
                borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
              ),
              alignment: Alignment.center,
              child: IconTheme(
                data: IconThemeData(color: t.onSurfaceVariant, size: 18),
                child: icon ?? const SaIcon(SaIconKind.inventory, size: 18),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              textHeightBehavior: SaTypography.textHeightBehavior,
              style: SaTypography.labelLg.copyWith(
                color: t.onSurface,
                fontWeight: SaTypography.weightMedium,
              ),
            ),
            const SizedBox(height: 4),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Text(
                description,
                textAlign: TextAlign.center,
                textHeightBehavior: SaTypography.textHeightBehavior,
                style: SaTypography.bodySm.copyWith(color: t.onSurfaceVariant),
              ),
            ),
            if (actionLabel != null && onAction != null) ...<Widget>[
              const SizedBox(height: 14),
              _StateButton(
                label: actionLabel!,
                variant: _StateButtonVariant.secondary,
                onPressed: onAction!,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Error placeholder matching
/// `docs/components/saemptystate_saerrorstate.md`.
class SaErrorState extends StatelessWidget {
  const SaErrorState({
    required this.title,
    required this.description,
    this.errorCode,
    this.icon,
    this.primaryLabel,
    this.onPrimary,
    this.secondaryLabel,
    this.onSecondary,
    super.key,
  });

  final String title;
  final String description;
  final String? errorCode;
  final Widget? icon;
  final String? primaryLabel;
  final VoidCallback? onPrimary;
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final borderColor = t.isDark ? t.overlayBorder : t.outlineVariant;
    final iconBg = t.isDark
        ? t.errorContainer.withValues(alpha: 0.50)
        : t.errorContainer;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
        border: Border.all(color: borderColor),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: iconBg,
              borderRadius: BorderRadius.circular(SaTokens.radiusDefault),
            ),
            alignment: Alignment.center,
            child: IconTheme(
              data: IconThemeData(color: t.error, size: 18),
              child: icon ?? const SaIcon(SaIconKind.error, size: 18),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            title,
            textAlign: TextAlign.center,
            textHeightBehavior: SaTypography.textHeightBehavior,
            style: SaTypography.labelLg.copyWith(
              color: t.onSurface,
              fontWeight: SaTypography.weightMedium,
            ),
          ),
          const SizedBox(height: 4),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 380),
            child: Text(
              description,
              textAlign: TextAlign.center,
              textHeightBehavior: SaTypography.textHeightBehavior,
              style: SaTypography.bodySm.copyWith(color: t.onSurfaceVariant),
            ),
          ),
          if (errorCode != null) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              errorCode!,
              textHeightBehavior: SaTypography.textHeightBehavior,
              style: SaTypography.monoSm.copyWith(color: t.error),
            ),
          ],
          if ((primaryLabel != null && onPrimary != null) ||
              (secondaryLabel != null && onSecondary != null)) ...<Widget>[
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: <Widget>[
                if (primaryLabel != null && onPrimary != null)
                  _StateButton(
                    label: primaryLabel!,
                    variant: _StateButtonVariant.primary,
                    onPressed: onPrimary!,
                  ),
                if (secondaryLabel != null && onSecondary != null)
                  _StateButton(
                    label: secondaryLabel!,
                    variant: _StateButtonVariant.ghost,
                    onPressed: onSecondary!,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

enum _StateButtonVariant { primary, secondary, ghost }

class _StateButton extends StatefulWidget {
  const _StateButton({
    required this.label,
    required this.variant,
    required this.onPressed,
  });

  final String label;
  final _StateButtonVariant variant;
  final VoidCallback onPressed;

  @override
  State<_StateButton> createState() => _StateButtonState();
}

class _StateButtonState extends State<_StateButton> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final secondaryBase = t.isDark ? t.surfaceContainer : t.surface;
    final (bg, fg, border) = switch (widget.variant) {
      _StateButtonVariant.primary => (
        t.primary,
        t.onPrimary,
        t.primary.withValues(alpha: 0),
      ),
      _StateButtonVariant.secondary => (
        _pressed
            ? Color.alphaBlend(t.overlaySelectedBg, secondaryBase)
            : _hovered
            ? Color.alphaBlend(t.overlayHoverBg, secondaryBase)
            : secondaryBase,
        t.onSurface,
        t.isDark ? t.controlBorder : t.onSurface.withValues(alpha: 0.24),
      ),
      _StateButtonVariant.ghost => (
        _pressed
            ? t.overlaySelectedBg
            : _hovered
            ? t.overlayHoverBg
            : t.overlayHoverBg.withValues(alpha: 0),
        _hovered ? t.onSurface : t.onSurfaceVariant,
        t.overlayHoverBg.withValues(alpha: 0),
      ),
    };

    return Semantics(
      button: true,
      label: widget.label,
      child: AnimatedOpacity(
        duration: SaMotion.resizeHandle,
        opacity: widget.variant == _StateButtonVariant.primary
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
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(SaTokens.radiusSm),
                border: Border.all(color: border),
                boxShadow:
                    widget.variant == _StateButtonVariant.secondary && !t.isDark
                    ? const <BoxShadow>[
                        BoxShadow(
                          color: Color(0x0D000000),
                          blurRadius: 2,
                          offset: Offset(0, 1),
                        ),
                      ]
                    : null,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Text(
                    widget.label,
                    maxLines: 1,
                    textHeightBehavior: SaTypography.textHeightBehavior,
                    style: SaTypography.labelSm.copyWith(
                      color: fg,
                      height: 1.0,
                    ),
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

class _DashedBorderPainter extends CustomPainter {
  const _DashedBorderPainter({required this.color, required this.radius});

  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    ).deflate(0.5);
    final path = Path()..addRRect(rrect);
    const dashLen = 5.0;
    const gapLen = 4.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = (distance + dashLen).clamp(0.0, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance += dashLen + gapLen;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.radius != radius;
}
