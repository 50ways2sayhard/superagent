import 'package:flutter/widgets.dart';

import 'sa_theme.dart';

/// Unified visual tokens derived from `clients/gui/DESIGN.md`.
///
/// Pure `widgets.dart` implementation — no dependency on `material.dart` or
/// `cupertino.dart`.
@immutable
class SaTokens {
  const SaTokens({
    required this.brightness,
    required this.primary,
    required this.onPrimary,
    required this.primaryContainer,
    required this.onPrimaryContainer,
    required this.secondary,
    required this.onSecondary,
    required this.secondaryContainer,
    required this.onSecondaryContainer,
    required this.tertiary,
    required this.onTertiary,
    required this.tertiaryContainer,
    required this.onTertiaryContainer,
    required this.error,
    required this.onError,
    required this.errorContainer,
    required this.onErrorContainer,
    required this.info,
    required this.infoAccent,
    required this.background,
    required this.onBackground,
    required this.surface,
    required this.surfaceDim,
    required this.surfaceBright,
    required this.surfaceContainerLowest,
    required this.surfaceContainerLow,
    required this.surfaceContainer,
    required this.surfaceContainerHigh,
    required this.surfaceContainerHighest,
    required this.onSurface,
    required this.onSurfaceVariant,
    required this.outline,
    required this.outlineVariant,
    required this.controlBorder,
    required this.hoverOverlay,
    required this.calloutSecondaryWash,
    required this.calloutTertiaryWash,
    required this.calloutErrorWash,
    required this.calloutInfoWash,
    required this.badgeSuccessBg,
    required this.badgeSuccessFg,
    required this.badgeWarningBg,
    required this.badgeWarningFg,
    required this.badgeErrorBg,
    required this.badgeErrorFg,
    required this.tableStripe,
    required this.codeBg,
    required this.linkColor,
    required this.linkUnderline,
    required this.scrim,
    required this.floatingShadow,
  });

  // ---------------------------------------------------------------------------
  // Spacing (4px base unit)
  // ---------------------------------------------------------------------------
  static const double spaceXs = 4;
  static const double spaceSm = 8;
  static const double spaceMd = 12;
  static const double spaceLg = 16;
  static const double spaceXl = 24;
  static const double space2xl = 32;
  static const double spaceSection = 48;
  static const double pageMargin = 24;
  static const double minTargetSize = 24;
  static const double sidebarWidth = 240;
  static const double sidebarRailWidth = 56;

  // ---------------------------------------------------------------------------
  // Corner Radii
  // ---------------------------------------------------------------------------
  static const double radiusXs = 4;
  static const double radiusSm = 6;
  static const double radiusDefault = 8;
  static const double radiusMd = 10;
  static const double radiusLg = 12;
  static const double radiusXl = 16;
  static const double radiusFull = 9999;

  // ---------------------------------------------------------------------------
  // Opacity Tokens
  // ---------------------------------------------------------------------------
  static const double opacityHoverOverlay = 0.06;
  static const double opacityTintSubtle = 0.08;
  static const double opacityTintCalloutDark = 0.30;
  static const double opacityTintCalloutLight = 0.40;
  static const double opacityTintErrorLight = 0.45;
  static const double opacityDisabled = 0.45;
  static const double opacityTintBadgeDark = 0.50;
  static const double opacityScrimLight = 0.40;
  static const double opacityScrimDark = 0.52;

  // ---------------------------------------------------------------------------
  // Breakpoints
  // ---------------------------------------------------------------------------
  static const double desktopBreakpoint = 1120;
  static const double compactBreakpoint = 900;
  static const double listPaneWide = 840;
  static const double listPaneMedium = 660;
  static const double listPaneCompact = 500;

  static const Color transparent = Color(0x00000000);
  static const Color infoHex = Color(0xFF2563EB);

  static const SaTokens light = SaTokens(
    brightness: Brightness.light,
    primary: Color(0xFF18181B),
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFF4F4F5),
    onPrimaryContainer: Color(0xFF18181B),
    secondary: Color(0xFF006C49),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFDCFCE7),
    onSecondaryContainer: Color(0xFF005236),
    tertiary: Color(0xFFB45309),
    onTertiary: Color(0xFFFFFFFF),
    tertiaryContainer: Color(0xFFFEF3C7),
    onTertiaryContainer: Color(0xFF6E3900),
    error: Color(0xFFDC2626),
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFFEE2E2),
    onErrorContainer: Color(0xFF991B1B),
    info: infoHex,
    infoAccent: infoHex,
    background: Color(0xFFF9F9F8),
    onBackground: Color(0xFF18181B),
    surface: Color(0xFFFFFFFF),
    surfaceDim: Color(0xFFF4F4F5),
    surfaceBright: Color(0xFFFFFFFF),
    surfaceContainerLowest: Color(0xFFFFFFFF),
    surfaceContainerLow: Color(0xFFF9F9F8),
    surfaceContainer: Color(0xFFF4F4F5),
    surfaceContainerHigh: Color(0xFFECECEF),
    surfaceContainerHighest: Color(0xFFE4E4E7),
    onSurface: Color(0xFF18181B),
    onSurfaceVariant: Color(0xFF52525B),
    outline: Color(0xFF71717A),
    outlineVariant: Color(0xFFE4E4E7),
    controlBorder: Color(0x3318181B),
    hoverOverlay: Color(0x0D18181B),
    calloutSecondaryWash: Color(0x66DCFCE7),
    calloutTertiaryWash: Color(0x66FEF3C7),
    calloutErrorWash: Color(0x73FEE2E2),
    calloutInfoWash: Color(0xB3F4F4F5),
    badgeSuccessBg: Color(0xFFDCFCE7),
    badgeSuccessFg: Color(0xFF005236),
    badgeWarningBg: Color(0xFFFEF3C7),
    badgeWarningFg: Color(0xFF6E3900),
    badgeErrorBg: Color(0xFFFEE2E2),
    badgeErrorFg: Color(0xFF991B1B),
    tableStripe: Color(0xFFF9F9F8),
    codeBg: Color(0xFFF9F9F8),
    linkColor: infoHex,
    linkUnderline: false,
    scrim: Color(0x66000000),
    floatingShadow: <BoxShadow>[
      BoxShadow(
        color: Color(0x29000000),
        blurRadius: 40,
        spreadRadius: -12,
        offset: Offset(0, 16),
      ),
    ],
  );

  static const SaTokens dark = SaTokens(
    brightness: Brightness.dark,
    primary: Color(0xFFFFFFFF),
    onPrimary: Color(0xFF0D0D0D),
    primaryContainer: Color(0xFF27272A),
    onPrimaryContainer: Color(0xFFFAFAFA),
    secondary: Color(0xFF4EDEA3),
    onSecondary: Color(0xFF003824),
    secondaryContainer: Color(0xFF064E3B),
    onSecondaryContainer: Color(0xFF6EE7B7),
    tertiary: Color(0xFFFFB77D),
    onTertiary: Color(0xFF4D2600),
    tertiaryContainer: Color(0xFF451A03),
    onTertiaryContainer: Color(0xFFFCD34D),
    error: Color(0xFFFFB4AB),
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF7F1D1D),
    onErrorContainer: Color(0xFFFECACA),
    info: infoHex,
    // High-contrast white for dark mode [!NOTE] titles and links (>= 4.5:1).
    infoAccent: Color(0xFFFFFFFF),
    background: Color(0xFF0D0D0D),
    onBackground: Color(0xFFFAFAFA),
    surface: Color(0xFF141416),
    surfaceDim: Color(0xFF0D0D0D),
    surfaceBright: Color(0xFF27272A),
    surfaceContainerLowest: Color(0xFF0A0A0B),
    surfaceContainerLow: Color(0xFF141416),
    surfaceContainer: Color(0xFF1C1C1F),
    surfaceContainerHigh: Color(0xFF242428),
    surfaceContainerHighest: Color(0xFF2E2E33),
    onSurface: Color(0xFFFAFAFA),
    onSurfaceVariant: Color(0xFFA1A1AA),
    outline: Color(0xFF71717A),
    outlineVariant: Color(0xFF27272A),
    controlBorder: Color(0x33FAFAFA),
    hoverOverlay: Color(0x14FAFAFA),
    // 30% translucent dark callout washes (avoid solid #451A03 / #7F1D1D).
    calloutSecondaryWash: Color(0x4D064E3B),
    calloutTertiaryWash: Color(0x4D451A03),
    calloutErrorWash: Color(0x4D7F1D1D),
    calloutInfoWash: Color(0xA61C1C1F),
    // 50% translucent dark badge washes + semantic light ink.
    badgeSuccessBg: Color(0x80064E3B),
    badgeSuccessFg: Color(0xFF6EE7B7),
    badgeWarningBg: Color(0x80451A03),
    badgeWarningFg: Color(0xFFFFB77D),
    badgeErrorBg: Color(0x807F1D1D),
    badgeErrorFg: Color(0xFFFFB4AB),
    // Must use surface-container (#1C1C1F), NOT surface-container-low (#141416).
    tableStripe: Color(0xFF1C1C1F),
    codeBg: Color(0xFF0A0A0B),
    linkColor: Color(0xFFFFFFFF),
    linkUnderline: true,
    scrim: Color(0x85000000),
    floatingShadow: <BoxShadow>[
      BoxShadow(
        color: Color(0x8C000000),
        blurRadius: 40,
        spreadRadius: -12,
        offset: Offset(0, 16),
      ),
    ],
  );

  final Brightness brightness;
  final Color primary;
  final Color onPrimary;
  final Color primaryContainer;
  final Color onPrimaryContainer;
  final Color secondary;
  final Color onSecondary;
  final Color secondaryContainer;
  final Color onSecondaryContainer;
  final Color tertiary;
  final Color onTertiary;
  final Color tertiaryContainer;
  final Color onTertiaryContainer;
  final Color error;
  final Color onError;
  final Color errorContainer;
  final Color onErrorContainer;
  final Color info;
  final Color infoAccent;
  final Color background;
  final Color onBackground;
  final Color surface;
  final Color surfaceDim;
  final Color surfaceBright;
  final Color surfaceContainerLowest;
  final Color surfaceContainerLow;
  final Color surfaceContainer;
  final Color surfaceContainerHigh;
  final Color surfaceContainerHighest;
  final Color onSurface;
  final Color onSurfaceVariant;
  final Color outline;
  final Color outlineVariant;
  final Color controlBorder;
  final Color hoverOverlay;
  final Color calloutSecondaryWash;
  final Color calloutTertiaryWash;
  final Color calloutErrorWash;
  final Color calloutInfoWash;
  final Color badgeSuccessBg;
  final Color badgeSuccessFg;
  final Color badgeWarningBg;
  final Color badgeWarningFg;
  final Color badgeErrorBg;
  final Color badgeErrorFg;
  final Color tableStripe;
  final Color codeBg;
  final Color linkColor;
  final bool linkUnderline;
  final Color scrim;
  final List<BoxShadow> floatingShadow;

  bool get isDark => brightness == Brightness.dark;

  // ---------------------------------------------------------------------------
  // Elevated Overlay Tokens (SaAutocomplete / SaSelect / SaPopover / SaDialog /
  // SaToast / SaTooltip) — matches `docs/components/*.md`.
  // ---------------------------------------------------------------------------
  Color get overlayBg => isDark ? surfaceContainerHigh : surface;
  Color get overlayBorder => isDark ? const Color(0x26FFFFFF) : outlineVariant;
  Color get overlayHoverBg =>
      isDark ? const Color(0x0AFFFFFF) : surfaceContainerLow;
  Color get overlaySelectedBg =>
      isDark ? const Color(0x14FFFFFF) : surfaceContainer;
  Color get overlaySelectedBorder =>
      isDark ? const Color(0x33FFFFFF) : outlineVariant;
  List<BoxShadow> get overlayShadow => isDark
      ? const <BoxShadow>[
          BoxShadow(color: Color(0x0FFFFFFF), spreadRadius: 1),
          BoxShadow(
            color: Color(0xD9000000),
            blurRadius: 42,
            offset: Offset(0, 18),
          ),
        ]
      : floatingShadow;
  List<BoxShadow> get dialogShadow => isDark
      ? const <BoxShadow>[
          BoxShadow(color: Color(0x14FFFFFF), spreadRadius: 1),
          BoxShadow(
            color: Color(0xE6000000),
            blurRadius: 50,
            offset: Offset(0, 22),
          ),
        ]
      : floatingShadow;

  /// Resolves the nearest [SaTheme] tokens, falling back to the platform
  /// brightness when no [SaTheme] ancestor is mounted.
  static SaTokens of(BuildContext context) => SaTheme.of(context);

  /// Linearly interpolates between two [SaTokens] snapshots.
  static SaTokens lerp(SaTokens a, SaTokens b, double t) {
    return SaTokens(
      brightness: t < 0.5 ? a.brightness : b.brightness,
      primary: Color.lerp(a.primary, b.primary, t)!,
      onPrimary: Color.lerp(a.onPrimary, b.onPrimary, t)!,
      primaryContainer: Color.lerp(a.primaryContainer, b.primaryContainer, t)!,
      onPrimaryContainer: Color.lerp(
        a.onPrimaryContainer,
        b.onPrimaryContainer,
        t,
      )!,
      secondary: Color.lerp(a.secondary, b.secondary, t)!,
      onSecondary: Color.lerp(a.onSecondary, b.onSecondary, t)!,
      secondaryContainer: Color.lerp(
        a.secondaryContainer,
        b.secondaryContainer,
        t,
      )!,
      onSecondaryContainer: Color.lerp(
        a.onSecondaryContainer,
        b.onSecondaryContainer,
        t,
      )!,
      tertiary: Color.lerp(a.tertiary, b.tertiary, t)!,
      onTertiary: Color.lerp(a.onTertiary, b.onTertiary, t)!,
      tertiaryContainer: Color.lerp(
        a.tertiaryContainer,
        b.tertiaryContainer,
        t,
      )!,
      onTertiaryContainer: Color.lerp(
        a.onTertiaryContainer,
        b.onTertiaryContainer,
        t,
      )!,
      error: Color.lerp(a.error, b.error, t)!,
      onError: Color.lerp(a.onError, b.onError, t)!,
      errorContainer: Color.lerp(a.errorContainer, b.errorContainer, t)!,
      onErrorContainer: Color.lerp(a.onErrorContainer, b.onErrorContainer, t)!,
      info: Color.lerp(a.info, b.info, t)!,
      infoAccent: Color.lerp(a.infoAccent, b.infoAccent, t)!,
      background: Color.lerp(a.background, b.background, t)!,
      onBackground: Color.lerp(a.onBackground, b.onBackground, t)!,
      surface: Color.lerp(a.surface, b.surface, t)!,
      surfaceDim: Color.lerp(a.surfaceDim, b.surfaceDim, t)!,
      surfaceBright: Color.lerp(a.surfaceBright, b.surfaceBright, t)!,
      surfaceContainerLowest: Color.lerp(
        a.surfaceContainerLowest,
        b.surfaceContainerLowest,
        t,
      )!,
      surfaceContainerLow: Color.lerp(
        a.surfaceContainerLow,
        b.surfaceContainerLow,
        t,
      )!,
      surfaceContainer: Color.lerp(a.surfaceContainer, b.surfaceContainer, t)!,
      surfaceContainerHigh: Color.lerp(
        a.surfaceContainerHigh,
        b.surfaceContainerHigh,
        t,
      )!,
      surfaceContainerHighest: Color.lerp(
        a.surfaceContainerHighest,
        b.surfaceContainerHighest,
        t,
      )!,
      onSurface: Color.lerp(a.onSurface, b.onSurface, t)!,
      onSurfaceVariant: Color.lerp(a.onSurfaceVariant, b.onSurfaceVariant, t)!,
      outline: Color.lerp(a.outline, b.outline, t)!,
      outlineVariant: Color.lerp(a.outlineVariant, b.outlineVariant, t)!,
      controlBorder: Color.lerp(a.controlBorder, b.controlBorder, t)!,
      hoverOverlay: Color.lerp(a.hoverOverlay, b.hoverOverlay, t)!,
      calloutSecondaryWash: Color.lerp(
        a.calloutSecondaryWash,
        b.calloutSecondaryWash,
        t,
      )!,
      calloutTertiaryWash: Color.lerp(
        a.calloutTertiaryWash,
        b.calloutTertiaryWash,
        t,
      )!,
      calloutErrorWash: Color.lerp(a.calloutErrorWash, b.calloutErrorWash, t)!,
      calloutInfoWash: Color.lerp(a.calloutInfoWash, b.calloutInfoWash, t)!,
      badgeSuccessBg: Color.lerp(a.badgeSuccessBg, b.badgeSuccessBg, t)!,
      badgeSuccessFg: Color.lerp(a.badgeSuccessFg, b.badgeSuccessFg, t)!,
      badgeWarningBg: Color.lerp(a.badgeWarningBg, b.badgeWarningBg, t)!,
      badgeWarningFg: Color.lerp(a.badgeWarningFg, b.badgeWarningFg, t)!,
      badgeErrorBg: Color.lerp(a.badgeErrorBg, b.badgeErrorBg, t)!,
      badgeErrorFg: Color.lerp(a.badgeErrorFg, b.badgeErrorFg, t)!,
      tableStripe: Color.lerp(a.tableStripe, b.tableStripe, t)!,
      codeBg: Color.lerp(a.codeBg, b.codeBg, t)!,
      linkColor: Color.lerp(a.linkColor, b.linkColor, t)!,
      linkUnderline: t < 0.5 ? a.linkUnderline : b.linkUnderline,
      scrim: Color.lerp(a.scrim, b.scrim, t)!,
      floatingShadow: t < 0.5 ? a.floatingShadow : b.floatingShadow,
    );
  }
}

/// Convenience getter for [SaTokens] inside widgets.
extension SaTokensBuildContext on BuildContext {
  SaTokens get saTokens => SaTheme.of(this);
}
