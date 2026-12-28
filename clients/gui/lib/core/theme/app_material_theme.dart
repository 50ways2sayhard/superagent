import 'package:forui/forui.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/text_selection_colors.dart';
import 'app_visual_tokens.dart';

final Expando<ThemeData> _materialThemeCache = Expando<ThemeData>(
  'appMaterialTheme',
);

/// Builds the unified `material_ui` [ThemeData] tokens shared by the root
/// `MaterialApp` and standalone widgets (such as `GptMarkdown`'s `CodeField`,
/// `Table`, `Radio`, and `Scrollbar`) that read via `Theme.of`.
ThemeData buildAppMaterialTheme(FThemeData fTheme) {
  final cached = _materialThemeCache[fTheme];
  if (cached != null) return cached;
  final base = fTheme.toApproximateMaterialTheme();
  final colors = fTheme.colors;
  final isDark = colors.brightness == Brightness.dark;
  final tokens = isDark ? AppVisualTokens.dark : AppVisualTokens.light;
  final selectionAccent = textSelectionAccent(colors.brightness);
  final bodyType = fTheme.typography.body;
  final baseTextTheme = base.textTheme.apply(
    fontFamily: bodyType.fontFamily,
    fontFamilyFallback: bodyType.fontFamilyFallback,
  );
  final theme = base.copyWith(
    brightness: colors.brightness,
    textTheme: baseTextTheme.copyWith(
      bodyMedium: baseTextTheme.bodyMedium?.copyWith(height: 1.55),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: selectionAccent,
      selectionColor: textSelectionHighlight(colors.brightness),
      selectionHandleColor: selectionAccent,
    ),
    colorScheme: ColorScheme(
      brightness: colors.brightness,
      primary: colors.primary,
      onPrimary: colors.primaryForeground,
      secondary: colors.secondary,
      onSecondary: colors.secondaryForeground,
      error: colors.error,
      onError: colors.errorForeground,
      surface: colors.background,
      onSurface: colors.foreground,
      surfaceContainer: isDark
          ? Color.lerp(colors.background, colors.card, 0.5)!
          : colors.background,
      surfaceContainerHighest: colors.secondary,
      onSurfaceVariant: colors.mutedForeground,
      outline: colors.border,
      outlineVariant: colors.border,
    ),
    splashFactory: NoSplash.splashFactory,
    scaffoldBackgroundColor: tokens.canvas,
    extensions: [tokens],
  );
  _materialThemeCache[fTheme] = theme;
  return theme;
}
