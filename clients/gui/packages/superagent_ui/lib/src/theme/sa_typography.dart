import 'package:flutter/widgets.dart';

/// Typography scale matching `clients/gui/DESIGN.md`.
///
/// Uses `PingFang SC` as the CJK-first primary sans family so mixed
/// Chinese/Latin content shares consistent font metrics (avoiding fallback
/// baseline drift), and `JetBrains Mono` with tabular figures for code, diff
/// counts, paths, and technical metadata.
abstract final class SaTypography {
  /// Paragraph-level even leading distribution so CJK/Latin glyphs stay
  /// vertically centered inside tight buttons, badges, tags, and tabs.
  static const TextHeightBehavior textHeightBehavior = TextHeightBehavior(
    applyHeightToFirstAscent: true,
    applyHeightToLastDescent: true,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const String primarySansFamily = 'PingFang SC';

  // ---------------------------------------------------------------------------
  // Font Weights
  // ---------------------------------------------------------------------------
  static const FontWeight weightRegular = FontWeight.w400;
  static const FontWeight weightMedium = FontWeight.w500;
  static const FontWeight weightSemibold = FontWeight.w600;

  static const List<String> sansFallback = <String>[
    'Hiragino Sans GB',
    'Microsoft YaHei',
    'Noto Sans CJK SC',
    'Inter',
    'SF Pro Text',
    'sans-serif',
  ];

  static const List<String> monoFallback = <String>[
    'SFMono-Regular',
    'Menlo',
    'Monaco',
    'Consolas',
    'monospace',
  ];

  static const TextStyle displayLg = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 36,
    fontWeight: FontWeight.w600,
    height: 44 / 36,
    letterSpacing: -0.72,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle displayLgMobile = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 28,
    fontWeight: FontWeight.w600,
    height: 34 / 28,
    letterSpacing: -0.56,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle headlineLg = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 24,
    fontWeight: FontWeight.w600,
    height: 30 / 24,
    letterSpacing: -0.36,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle headlineMd = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 20,
    fontWeight: FontWeight.w600,
    height: 26 / 20,
    letterSpacing: -0.20,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle titleLg = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 16,
    fontWeight: FontWeight.w600,
    height: 22 / 16,
    letterSpacing: -0.16,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle titleMd = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 14,
    fontWeight: FontWeight.w600,
    height: 20 / 14,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle bodyLg = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 15,
    fontWeight: FontWeight.w400,
    height: 24 / 15,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle bodyMd = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 13,
    fontWeight: FontWeight.w400,
    height: 20 / 13,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle bodySm = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 12,
    fontWeight: FontWeight.w400,
    height: 18 / 12,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle labelLg = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 13,
    fontWeight: FontWeight.w500,
    height: 18 / 13,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle labelMd = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 16 / 12,
    letterSpacing: 0.12,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle labelSm = TextStyle(
    fontFamily: primarySansFamily,
    fontFamilyFallback: sansFallback,
    fontSize: 12,
    fontWeight: FontWeight.w500,
    height: 14 / 12,
    letterSpacing: 0.24,
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle monoMd = TextStyle(
    fontFamily: 'JetBrains Mono',
    fontFamilyFallback: monoFallback,
    fontSize: 12,
    fontWeight: FontWeight.w400,
    height: 18 / 12,
    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
    leadingDistribution: TextLeadingDistribution.even,
  );

  static const TextStyle monoSm = TextStyle(
    fontFamily: 'JetBrains Mono',
    fontFamilyFallback: monoFallback,
    fontSize: 11.5,
    fontWeight: FontWeight.w400,
    height: 16 / 11.5,
    fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
    leadingDistribution: TextLeadingDistribution.even,
  );
}
