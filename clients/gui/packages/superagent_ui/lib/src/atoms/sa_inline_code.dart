import 'package:flutter/widgets.dart';

import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Inline monospace code chip with `4px` radius and `1px` hairline border.
class SaInlineCode extends StatelessWidget {
  const SaInlineCode(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: t.surfaceContainer,
        borderRadius: BorderRadius.circular(SaTokens.radiusXs),
        border: Border.all(color: t.outlineVariant),
      ),
      child: Text(
        text,
        textHeightBehavior: SaTypography.textHeightBehavior,
        style: SaTypography.monoSm.copyWith(color: t.onSurfaceVariant),
      ),
    );
  }
}
