import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/painting.dart'
    show Color, FontWeight, TextLeadingDistribution, TextStyle;
import 'package:forui/forui.dart';

import 'text_selection_colors.dart';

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

FTypeface _withEvenLeading(FTypeface typeface) {
  TextStyle even(TextStyle s) =>
      s.copyWith(leadingDistribution: TextLeadingDistribution.even);
  return typeface.copyWith(
    xs3: even(typeface.xs3),
    xs2: even(typeface.xs2),
    xs: even(typeface.xs),
    sm: even(typeface.sm),
    md: even(typeface.md),
    lg: even(typeface.lg),
    xl: even(typeface.xl),
    xl2: even(typeface.xl2),
    xl3: even(typeface.xl3),
    xl4: even(typeface.xl4),
    xl5: even(typeface.xl5),
    xl6: even(typeface.xl6),
    xl7: even(typeface.xl7),
    xl8: even(typeface.xl8),
  );
}

/// Builds the neutral Forui theme with a CJK-first system font stack.
///
/// `FTypeface.copyWith` intentionally cannot replace the family, so the
/// typeface has to be constructed through `FTypeface.inherit` before the
/// widget styles derive from it.
FThemeData buildSystemCjkTheme({required bool dark, bool touch = false}) {
  final base = dark ? FColors.neutralDark : FColors.neutralLight;
  // Align the Forui palette with the DESIGN.md tonal tokens so `FColors` and
  // `AppVisualTokens` never disagree on the same surface.
  final colors = base.copyWith(
    background: dark ? const Color(0xFF212121) : const Color(0xFFFFFFFF),
    foreground: dark ? const Color(0xFFECECEC) : const Color(0xFF0D0D0D),
    secondary: dark ? const Color(0xFF2F2F2F) : const Color(0xFFF4F4F4),
    mutedForeground: dark ? const Color(0xFFB4B4B4) : const Color(0xFF5D5D5D),
    border: dark ? const Color(0xFF333333) : const Color(0xFFE8E8E8),
    card: dark ? const Color(0xFF252525) : const Color(0xFFFFFFFF),
    primary: dark ? const Color(0xFFFFFFFF) : const Color(0xFF0D0D0D),
    primaryForeground: dark ? const Color(0xFF0D0D0D) : const Color(0xFFFFFFFF),
  );
  final typeface = _withEvenLeading(
    FTypeface.inherit(
      colors: colors,
      touch: touch,
      fontFamily: systemCjkFontFamily,
      fontFamilyFallback: systemCjkFontFamilyFallback,
    ),
  );
  final typography = FTypography(display: typeface, body: typeface);
  final selectionAccent = textSelectionAccent(colors.brightness);
  final style = FStyle.inherit(
    colors: colors,
    typography: typography,
    touch: touch,
  );
  final inheritedTextFieldStyles = FTextFieldSizeStyles.inherit(
    colors: colors,
    typography: typography,
    style: style,
    touch: touch,
  );
  FTextFieldStyle withSystemSelection(FTextFieldStyle fieldStyle) =>
      fieldStyle.copyWith(cursorColor: selectionAccent);
  final textFieldStyles = FTextFieldSizeStyles(
    FVariants.raw(withSystemSelection(inheritedTextFieldStyles.base), {
      for (final entry in inheritedTextFieldStyles.variants.entries)
        entry.key: withSystemSelection(entry.value),
    }),
  );
  // Explicit switch track/thumb contrast: default neutralDark maps unchecked
  // track to colors.secondary (#2F2F2F == AppVisualTokens.dark.elevated) and
  // checked track/thumb to white on near-white.
  final offTrack = dark ? const Color(0xFF858585) : const Color(0xFF767676);
  final offTrackDisabled = dark
      ? const Color(0xFF3E3E3E)
      : const Color(0xFFE4E4E7);
  final onTrack = dark ? const Color(0xFF19C37D) : const Color(0xFF0B7259);
  final onTrackDisabled = dark
      ? const Color(0x7319C37D)
      : const Color(0x730B7259);
  final thumbColor = dark ? const Color(0xFF0D0D0D) : const Color(0xFFFFFFFF);
  final switchStyle = FSwitchStyle.inherit(colors: colors, style: style)
      .copyWith(
        trackColor: FVariants(
          offTrack,
          variants: {
            [.disabled]: offTrackDisabled,
            [.selected]: onTrack,
            [.selected.and(.disabled)]: onTrackDisabled,
          },
        ),
        thumbColor: FVariants.all(thumbColor),
      );
  final platform = touch ? 'Touch' : 'Desktop';
  return FThemeData(
    touch: touch,
    debugLabel: 'Neutral ${dark ? 'Dark' : 'Light'} $platform (System CJK)',
    colors: colors,
    typography: typography,
    textFieldStyles: textFieldStyles,
    switchStyle: switchStyle,
  );
}

/// Shared desktop themes, reused instead of rebuilding the full Forui style
/// tree on every shell rebuild.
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
  String? fontFamilyOverride,
  double fontSize = defaultMonoFontSize,
  double? height,
  Color? color,
  FontWeight? fontWeight,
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
  return TextStyle(
    fontFamily: family,
    fontFamilyFallback: fallback,
    fontSize: fontSize,
    height: height,
    color: color,
    fontWeight: fontWeight,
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
