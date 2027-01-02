import 'package:flutter/widgets.dart';

import '../atoms/sa_icon.dart';
import '../theme/sa_motion.dart';
import '../theme/sa_tokens.dart';
import '../theme/sa_typography.dart';

/// Semantic tones for [SaCallout].
enum SaCalloutTone { info, secondary, tertiary, error }

/// Translucent semantic callout / banner matching `clients/gui/DESIGN.md`:
/// - Light mode: `40%`–`45%` tinted wash
/// - Dark mode: `30%` translucent wash (avoids heavy opaque `#451A03` / `#7F1D1D`)
/// - Body prose always uses `onSurface`; semantic accent is reserved for the
///   `4px` left border, title, and leading icon.
class SaCallout extends StatelessWidget {
  const SaCallout({
    required this.title,
    required this.body,
    this.tone = SaCalloutTone.info,
    this.icon,
    this.trailing,
    this.reducedMotionOverride,
    super.key,
  });

  final String title;
  final Widget body;
  final SaCalloutTone tone;
  final Widget? icon;
  final Widget? trailing;
  final bool? reducedMotionOverride;

  @override
  Widget build(BuildContext context) {
    final t = context.saTokens;
    final (accent, wash, defaultIconKind) = switch (tone) {
      SaCalloutTone.info => (t.infoAccent, t.calloutInfoWash, SaIconKind.info),
      SaCalloutTone.secondary => (
        t.secondary,
        t.calloutSecondaryWash,
        SaIconKind.verified,
      ),
      SaCalloutTone.tertiary => (
        t.tertiary,
        t.calloutTertiaryWash,
        SaIconKind.gavel,
      ),
      SaCalloutTone.error => (t.error, t.calloutErrorWash, SaIconKind.error),
    };

    final outerRadius = BorderRadius.circular(SaTokens.radiusDefault);
    final innerRadius = BorderRadius.circular(SaTokens.radiusDefault - 1);
    return AnimatedContainer(
      duration: SaMotion.opacityDuration(
        context,
        SaMotion.navRow,
        reducedOverride: reducedMotionOverride,
      ),
      curve: SaMotion.linear,
      decoration: BoxDecoration(color: wash, borderRadius: outerRadius),
      foregroundDecoration: BoxDecoration(
        borderRadius: outerRadius,
        border: Border.all(color: t.outlineVariant),
      ),
      child: ClipRRect(
        borderRadius: innerRadius,
        child: Stack(
          children: <Widget>[
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: 4,
              child: AnimatedContainer(
                duration: SaMotion.opacityDuration(
                  context,
                  SaMotion.navRow,
                  reducedOverride: reducedMotionOverride,
                ),
                curve: SaMotion.linear,
                color: accent,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                SaTokens.spaceMd + 4,
                SaTokens.spaceMd,
                SaTokens.spaceMd,
                SaTokens.spaceMd,
              ),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final stackActions =
                      trailing != null && constraints.maxWidth < 460;
                  final textBlock = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          IconTheme(
                            data: IconThemeData(color: accent, size: 16),
                            child:
                                icon ??
                                SaIcon(
                                  defaultIconKind,
                                  size: 16,
                                  color: accent,
                                ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              title,
                              style: SaTypography.labelMd.copyWith(
                                color: accent,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 4),
                      DefaultTextStyle.merge(
                        style: SaTypography.bodySm.copyWith(color: t.onSurface),
                        child: body,
                      ),
                    ],
                  );

                  if (trailing == null) return textBlock;
                  if (stackActions) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        textBlock,
                        const SizedBox(height: 12),
                        trailing!,
                      ],
                    );
                  }
                  return Row(
                    children: <Widget>[
                      Expanded(child: textBlock),
                      const SizedBox(width: 12),
                      trailing!,
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
