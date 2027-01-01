import 'package:flutter/widgets.dart';

import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Semantic variants for [SaBadge].
enum SaBadgeVariant {
  numeric,
  neutral,
  outline,
  primary,
  success,
  warning,
  error,
}

/// Status or count badge using translucent 50% container washes in dark mode.
class SaBadge extends StatelessWidget {
  const SaBadge({
    required this.label,
    this.variant = SaBadgeVariant.neutral,
    this.mono = false,
    super.key,
  }) : _child = null;

  const SaBadge.numeric(int count, {super.key})
    : label = '$count',
      variant = SaBadgeVariant.numeric,
      mono = true,
      _child = null;

  /// Creates a [SaBadge] hosting a custom [child] widget (icon + text, etc.).
  const SaBadge.custom({
    required Widget child,
    this.variant = SaBadgeVariant.neutral,
    super.key,
  }) : label = '',
       mono = false,
       // ignore: prefer_initializing_formals
       _child = child;

  final String label;
  final SaBadgeVariant variant;
  final bool mono;
  final Widget? _child;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final (bg, fg, border) = switch (variant) {
      SaBadgeVariant.numeric => (
        t.surfaceContainer,
        t.onSurface,
        t.outlineVariant,
      ),
      SaBadgeVariant.neutral => (
        t.surfaceContainer,
        t.onSurfaceVariant,
        t.outlineVariant,
      ),
      SaBadgeVariant.outline => (
        t.surface.withValues(alpha: 0),
        t.onSurfaceVariant,
        t.outlineVariant,
      ),
      SaBadgeVariant.primary => (t.primary, t.onPrimary, null),
      SaBadgeVariant.success => (t.badgeSuccessBg, t.badgeSuccessFg, null),
      SaBadgeVariant.warning => (t.badgeWarningBg, t.badgeWarningFg, null),
      SaBadgeVariant.error => (t.badgeErrorBg, t.badgeErrorFg, null),
    };
    final isNumeric = variant == SaBadgeVariant.numeric;
    final textStyle = (mono ? SaTypography.monoSm : SaTypography.labelSm)
        .copyWith(color: fg, height: 1.15);

    final Widget content = _child != null
        ? DefaultTextStyle.merge(
            style: textStyle,
            child: IconTheme.merge(
              data: IconThemeData(color: fg, size: 12),
              child: _child,
            ),
          )
        : Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 1,
            softWrap: false,
            overflow: TextOverflow.ellipsis,
            textHeightBehavior: SaTypography.textHeightBehavior,
            style: textStyle,
          );

    final pill = Container(
      constraints: isNumeric ? const BoxConstraints(minWidth: 24) : null,
      padding: EdgeInsets.symmetric(
        horizontal: isNumeric ? 8 : 6,
        vertical: isNumeric ? 3 : 2,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(
          isNumeric ? SaTokens.radiusFull : SaTokens.radiusXs,
        ),
        border: border != null ? Border.all(color: border) : null,
      ),
      child: content,
    );

    if (_child != null) return pill;
    return Semantics(label: label, child: pill);
  }
}
