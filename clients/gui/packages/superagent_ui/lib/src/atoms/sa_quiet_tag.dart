import 'package:flutter/widgets.dart';

import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Variants for [SaQuietTag] — zero-color classification chips for list de-noising.
enum SaQuietTagVariant { hairline, muted }

/// Restrained classification tag used for artifact types, readonly flags, and IDs.
class SaQuietTag extends StatelessWidget {
  const SaQuietTag({
    required this.label,
    this.variant = SaQuietTagVariant.hairline,
    this.mono = false,
    super.key,
  });

  final String label;
  final SaQuietTagVariant variant;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final isHairline = variant == SaQuietTagVariant.hairline;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: isHairline ? SaTokens.transparent : t.surfaceContainer,
        borderRadius: BorderRadius.circular(SaTokens.radiusXs),
        border: isHairline ? Border.all(color: t.outlineVariant) : null,
      ),
      child: Text(
        label,
        maxLines: 1,
        softWrap: false,
        textHeightBehavior: SaTypography.textHeightBehavior,
        style: (mono ? SaTypography.monoSm : SaTypography.labelSm).copyWith(
          color: t.onSurfaceVariant,
          fontSize: mono ? 11.5 : 11.5,
        ),
      ),
    );
  }
}
