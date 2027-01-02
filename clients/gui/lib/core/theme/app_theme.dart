import 'package:flutter/widgets.dart';
import 'package:superagent_ui/superagent_ui.dart';

import 'app_visual_tokens.dart';

/// Monochrome color palette derived directly from [AppVisualTokens] so legacy
/// `context.theme.colors.*` call sites stay in lockstep with `SaTokens` while
/// removing the `forui` dependency.
class AppColors {
  final Brightness brightness;
  final Color background;
  final Color foreground;
  final Color secondary;
  final Color secondaryForeground;
  final Color mutedForeground;
  final Color border;
  final Color card;
  final Color primary;
  final Color primaryForeground;
  final Color destructive;
  final Color destructiveForeground;
  final Color error;
  final Color errorForeground;

  const AppColors({
    required this.brightness,
    required this.background,
    required this.foreground,
    required this.secondary,
    required this.secondaryForeground,
    required this.mutedForeground,
    required this.border,
    required this.card,
    required this.primary,
    required this.primaryForeground,
    required this.destructive,
    required this.destructiveForeground,
    required this.error,
    required this.errorForeground,
  });

  factory AppColors.fromTokens(AppVisualTokens tokens, {required bool dark}) {
    final sa = dark ? SaTokens.dark : SaTokens.light;
    return AppColors(
      brightness: dark ? Brightness.dark : Brightness.light,
      background: tokens.canvas,
      foreground: tokens.textPrimary,
      secondary: tokens.userBubble,
      secondaryForeground: tokens.textPrimary,
      mutedForeground: tokens.textSecondary,
      border: tokens.borderSubtle,
      card: tokens.card,
      primary: tokens.actionBg,
      primaryForeground: tokens.actionFg,
      destructive: tokens.dangerText,
      destructiveForeground: sa.onError,
      error: sa.error,
      errorForeground: sa.onError,
    );
  }

  /// Returns a disabled-opacity variant of [color].
  Color disable(Color color) => AppVisualTokens.disabledOf(color);
}

/// Switch track/thumb color tokens retained for WCAG contrast invariants.
class AppSwitchColors {
  final Color offTrack;
  final Color offTrackDisabled;
  final Color onTrack;
  final Color onTrackDisabled;
  final Color thumbColor;

  const AppSwitchColors({
    required this.offTrack,
    required this.offTrackDisabled,
    required this.onTrack,
    required this.onTrackDisabled,
    required this.thumbColor,
  });

  factory AppSwitchColors.fromTokens(AppVisualTokens tokens) {
    final onTrack = tokens.statusSuccess;
    return AppSwitchColors(
      offTrack: tokens.borderFocus,
      offTrackDisabled: tokens.actionDisabledBg,
      onTrack: onTrack,
      onTrackDisabled: AppVisualTokens.disabledOf(onTrack),
      thumbColor: tokens.actionFg,
    );
  }
}

/// CJK-first text scale with even leading distribution matching [SaTypography].
class AppBodyTypography {
  final String fontFamily;
  final List<String> fontFamilyFallback;
  final TextStyle xs;
  final TextStyle sm;
  final TextStyle md;
  final TextStyle lg;

  const AppBodyTypography({
    required this.fontFamily,
    required this.fontFamilyFallback,
    required this.xs,
    required this.sm,
    required this.md,
    required this.lg,
  });

  factory AppBodyTypography.build({
    required Color foreground,
    required String fontFamily,
    required List<String> fontFamilyFallback,
    bool touch = false,
  }) {
    final scaleDelta = touch ? 1.0 : 0.0;
    TextStyle make(double size, double height) => TextStyle(
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      fontSize: size + scaleDelta,
      height: height,
      color: foreground,
      decoration: TextDecoration.none,
      leadingDistribution: TextLeadingDistribution.even,
    );
    return AppBodyTypography(
      fontFamily: fontFamily,
      fontFamilyFallback: fontFamilyFallback,
      xs: make(12, 1.35),
      sm: make(13.5, 1.45),
      md: make(14.5, 1.5),
      lg: make(16, 1.45),
    );
  }
}

/// Typography bundle backing `context.theme.typography.*`.
class AppTypography {
  final AppBodyTypography display;
  final AppBodyTypography body;

  const AppTypography({required this.display, required this.body});
}

/// Pure `widgets.dart` theme bundle replacing `FThemeData`.
class AppThemeData {
  final String debugLabel;
  final bool touch;
  final AppColors colors;
  final AppTypography typography;
  final AppSwitchColors switchColors;

  const AppThemeData({
    required this.debugLabel,
    required this.colors,
    required this.typography,
    required this.switchColors,
    this.touch = false,
  });

  Brightness get brightness => colors.brightness;
  bool get isDark => brightness == Brightness.dark;
}

/// Inherited theme providing [AppThemeData] across widget and route boundaries.
class AppTheme extends InheritedTheme {
  final AppThemeData data;

  const AppTheme({super.key, required this.data, required super.child});

  static AppThemeData of(BuildContext context) {
    final inherited = context.dependOnInheritedWidgetOfExactType<AppTheme>();
    if (inherited != null) return inherited.data;
    final tokens = context.visualTokens;
    final dark = tokens.canvas.computeLuminance() < 0.2;
    final bodyStyle = SaTypography.bodyMd;
    return AppThemeData(
      debugLabel: 'Fallback (${dark ? 'Dark' : 'Light'})',
      colors: AppColors.fromTokens(tokens, dark: dark),
      typography: AppTypography(
        display: AppBodyTypography.build(
          foreground: tokens.textPrimary,
          fontFamily: bodyStyle.fontFamily ?? 'PingFang SC',
          fontFamilyFallback:
              bodyStyle.fontFamilyFallback ?? const ['Hiragino Sans GB'],
        ),
        body: AppBodyTypography.build(
          foreground: tokens.textPrimary,
          fontFamily: bodyStyle.fontFamily ?? 'PingFang SC',
          fontFamilyFallback:
              bodyStyle.fontFamilyFallback ?? const ['Hiragino Sans GB'],
        ),
      ),
      switchColors: AppSwitchColors.fromTokens(tokens),
    );
  }

  @override
  bool updateShouldNotify(covariant AppTheme oldWidget) =>
      oldWidget.data != data;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      AppTheme(data: data, child: child);
}

extension AppThemeContext on BuildContext {
  /// Returns the nearest [AppThemeData] (pure `widgets.dart`, zero `forui`).
  AppThemeData get theme => AppTheme.of(this);
}
