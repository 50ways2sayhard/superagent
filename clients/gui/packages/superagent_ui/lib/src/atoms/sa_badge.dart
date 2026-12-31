import 'package:flutter/widgets.dart';

import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Semantic variants for [SaBadge].
enum SaBadgeVariant { numeric, neutral, success, warning, error }

/// Status or count badge using translucent 50% container washes in dark mode.
class SaBadge extends StatelessWidget {
  const SaBadge({
    required this.label,
    this.variant = SaBadgeVariant.neutral,
    this.mono = false,
    super.key,
  });

  const SaBadge.numeric(int count, {super.key})
    : label = '$count',
      variant = SaBadgeVariant.numeric,
      mono = true;

  final String label;
  final SaBadgeVariant variant;
  final bool mono;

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
      SaBadgeVariant.success => (t.badgeSuccessBg, t.badgeSuccessFg, null),
      SaBadgeVariant.warning => (t.badgeWarningBg, t.badgeWarningFg, null),
      SaBadgeVariant.error => (t.badgeErrorBg, t.badgeErrorFg, null),
    };
    final isNumeric = variant == SaBadgeVariant.numeric;
    return Semantics(
      label: label,
      child: Container(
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
        child: Text(
          label,
          textAlign: TextAlign.center,
          maxLines: 1,
          softWrap: false,
          textHeightBehavior: SaTypography.textHeightBehavior,
          style: (mono ? SaTypography.monoSm : SaTypography.labelSm).copyWith(
            color: fg,
            height: 1.15,
          ),
        ),
      ),
    );
  }
}
