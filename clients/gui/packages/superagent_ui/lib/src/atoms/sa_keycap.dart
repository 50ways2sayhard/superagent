import 'package:flutter/widgets.dart';

import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Visual variant for [SaKeycap].
enum SaKeycapVariant { elevated, flat }

/// Monospace keyboard shortcut keycap matching
/// `docs/components/sakeycap.md`.
class SaKeycap extends StatelessWidget {
  const SaKeycap(
    this.label, {
    this.variant = SaKeycapVariant.elevated,
    super.key,
  });

  final String label;
  final SaKeycapVariant variant;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final isElevated = variant == SaKeycapVariant.elevated;
    final bg = isElevated
        ? (t.isDark ? t.surfaceContainer : t.surfaceContainerLow)
        : (t.isDark ? t.surfaceContainerHigh : t.surfaceContainer);

    return Container(
      constraints: isElevated ? const BoxConstraints(minWidth: 22) : null,
      height: isElevated ? 22 : 20,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(SaTokens.radiusXs),
        border: isElevated
            ? Border.all(color: t.isDark ? t.overlayBorder : t.outlineVariant)
            : null,
        boxShadow: isElevated
            ? <BoxShadow>[
                BoxShadow(
                  color: t.isDark
                      ? const Color(0x0FFFFFFF)
                      : const Color(0x14000000),
                  offset: const Offset(0, 1),
                ),
              ]
            : null,
      ),
      alignment: Alignment.center,
      child: Text(
        label,
        maxLines: 1,
        textHeightBehavior: SaTypography.textHeightBehavior,
        style: SaTypography.monoSm.copyWith(
          color: t.onSurface,
          fontSize: 11,
          height: 1.0,
        ),
      ),
    );
  }
}

/// Series of [SaKeycap] chips separated by `4px` without `+` glyphs.
class SaKeycapCombo extends StatelessWidget {
  const SaKeycapCombo({
    required this.keys,
    this.variant = SaKeycapVariant.elevated,
    super.key,
  });

  final List<String> keys;
  final SaKeycapVariant variant;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (var i = 0; i < keys.length; i++) ...<Widget>[
          if (i > 0) const SizedBox(width: 4),
          SaKeycap(keys[i], variant: variant),
        ],
      ],
    );
  }
}
