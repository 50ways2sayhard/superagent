import 'dart:ui' show FontFeature;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/painting.dart'
    show
        Color,
        FontStyle,
        FontWeight,
        TextDecoration,
        TextLeadingDistribution,
        TextStyle;

import '../theme/app_theme.dart';
import '../theme/app_visual_tokens.dart';

/// Preferred Simplified-Chinese system font on Apple platforms.
///
/// Unlike Inter, PingFang covers CJK text and enclosed digits such as `①`, so
/// mixed Chinese/Latin content does not split across unrelated typefaces.
const systemCjkFontFamily = 'PingFang SC';

/// Cross-platform CJK system font fallbacks, in preference order.
const systemCjkFontFamilyFallback = [
  'Hiragino Sans GB',
  'Microsoft YaHei',
  'Noto Sans CJK SC',
  'Source Han Sans SC',
  'WenQuanYi Micro Hei',
];

/// Builds the neutral [AppThemeData] with a CJK-first system font stack derived
/// directly from [AppVisualTokens].
AppThemeData buildSystemCjkTheme({required bool dark, bool touch = false}) {
  final tokens = dark ? AppVisualTokens.dark : AppVisualTokens.light;
  final colors = AppColors.fromTokens(tokens, dark: dark);
  final body = AppBodyTypography.build(
    foreground: colors.foreground,
    fontFamily: systemCjkFontFamily,
    fontFamilyFallback: systemCjkFontFamilyFallback,
    touch: touch,
  );
  final typography = AppTypography(display: body, body: body);
  final platform = touch ? 'Touch' : 'Desktop';
  return AppThemeData(
    touch: touch,
    debugLabel: 'Neutral ${dark ? 'Dark' : 'Light'} $platform (System CJK)',
    colors: colors,
    typography: typography,
    switchColors: AppSwitchColors.fromTokens(tokens),
  );
}

/// Shared desktop themes, reused instead of rebuilding the theme tree on every
/// shell rebuild.
final systemCjkLightDesktopTheme = buildSystemCjkTheme(dark: false);
final systemCjkDarkDesktopTheme = buildSystemCjkTheme(dark: true);

// ---------------------------------------------------------------------------
// Monospace font stack (code preview, terminal, future diff viewer).
// ---------------------------------------------------------------------------

const double defaultMonoFontSize = 13.0;
const double minMonoFontSize = 10.0;
const double maxMonoFontSize = 24.0;

/// Well-known monospace families offered as one-tap presets in Settings.
const List<String> monoFontPresets = [
  'SF Mono',
  'Menlo',
  'JetBrains Mono',
  'Fira Code',
  'Maple Mono',
  'Cascadia Mono',
  'Sarasa Mono SC',
];

/// Platform default monospace family: the one virtually always installed.
String defaultMonoFontFamilyFor(
  TargetPlatform platform, {
  bool isWeb = kIsWeb,
}) {
  if (isWeb) return 'ui-monospace';
  return switch (platform) {
    TargetPlatform.macOS || TargetPlatform.iOS => 'SF Mono',
    TargetPlatform.windows => 'Cascadia Mono',
    _ => 'JetBrains Mono',
  };
}

/// Monospace fallback chain for [platform]. CJK fallbacks are always appended
/// after the platform monospace fallbacks so Chinese text in code or terminal
/// output never renders as tofu boxes.
List<String> monoFontFallbackFor(
  TargetPlatform platform, {
  bool isWeb = kIsWeb,
}) {
  final List<String> platformFallbacks;
  if (isWeb) {
    platformFallbacks = const ['Menlo', 'Consolas', 'monospace'];
  } else {
    platformFallbacks = switch (platform) {
      TargetPlatform.macOS ||
      TargetPlatform.iOS => const ['Menlo', 'JetBrains Mono', 'monospace'],
      TargetPlatform.windows => const [
        'Consolas',
        'JetBrains Mono',
        'monospace',
      ],
      _ => const ['DejaVu Sans Mono', 'Noto Sans Mono', 'monospace'],
    };
  }
  return [...platformFallbacks, ...systemCjkFontFamilyFallback];
}

/// Builds the monospace text style shared by code preview, terminal and the
/// future diff viewer. When [fontFamilyOverride] is a non-empty string it
/// becomes the primary family, with the platform default family prepended
/// ahead of the regular fallback chain so a missing custom font degrades to
/// the same rendering as the default configuration.
TextStyle buildMonoTextStyle({
  TextStyle? base,
  String? fontFamilyOverride,
  double? fontSize,
  double? height,
  Color? color,
  FontWeight? fontWeight,
  double? letterSpacing,
  TextDecoration? decoration,
  FontStyle? fontStyle,
  List<FontFeature>? fontFeatures,
  Color? backgroundColor,
  TextLeadingDistribution? leadingDistribution,
  TargetPlatform? platform,
  bool isWeb = kIsWeb,
}) {
  final effectivePlatform = platform ?? defaultTargetPlatform;
  final defaultFamily = defaultMonoFontFamilyFor(
    effectivePlatform,
    isWeb: isWeb,
  );
  final baseFallback = monoFontFallbackFor(effectivePlatform, isWeb: isWeb);
  final override = fontFamilyOverride?.trim();
  final String? family;
  final List<String> fallback;
  if (override != null && override.isNotEmpty) {
    family = override;
    fallback = [defaultFamily, ...baseFallback];
  } else {
    family = defaultFamily;
    fallback = baseFallback;
  }
  if (base != null) {
    return base.copyWith(
      fontFamily: family,
      fontFamilyFallback: fallback,
      fontSize: fontSize,
      height: height,
      color: color,
      fontWeight: fontWeight,
      letterSpacing: letterSpacing,
      decoration: decoration,
      fontStyle: fontStyle,
      fontFeatures: fontFeatures,
      backgroundColor: backgroundColor,
      leadingDistribution: leadingDistribution,
    );
  }
  return TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: fontSize ?? defaultMonoFontSize,
    height: height,
    color: color,
    fontWeight: fontWeight,
    letterSpacing: letterSpacing,
    decoration: decoration,
    fontStyle: fontStyle,
    fontFeatures: fontFeatures,
    backgroundColor: backgroundColor,
    leadingDistribution: leadingDistribution,
  );
}

// ---------------------------------------------------------------------------
// Installed system monospace font enumeration (desktop only).
// ---------------------------------------------------------------------------

/// Test seam: overrides the platform-channel font enumeration.
@visibleForTesting
Future<List<String>> Function()? debugSystemMonoFontsLoader;

/// Enumerates monospace font families installed on this machine.
///
/// On macOS the `superagent/system_fonts` MethodChannel asks AppKit for
/// fixed-pitch fonts plus well-known coding font families (many Nerd Fonts do
/// not set AppKit's fixed-pitch trait bit). Any failure — non-macOS platform,
/// web, missing plugin, empty result — falls back to [monoFontPresets] so the
/// settings dropdown is never empty.
Future<List<String>> loadInstalledMonospaceFonts() async {
  final debug = debugSystemMonoFontsLoader;
  if (debug != null) {
    try {
      final fonts = await debug();
      if (fonts.isNotEmpty) return fonts;
    } catch (_) {}
    return monoFontPresets;
  }
  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) {
    try {
      final result = await const MethodChannel('superagent/system_fonts')
          .invokeListMethod<String>('listMonospaceFonts');
      if (result != null && result.isNotEmpty) {
        return result;
      }
    } catch (_) {
      // MissingPluginException or native failure: fall through to presets.
    }
  }
  return monoFontPresets;
}
