import 'package:material_ui/material_ui.dart';

/// ChatGPT-style tonal visual tokens defined by `DESIGN.md`.
///
/// All shell chrome (sidebar, center stage, right dock, headers) reads
/// surface/border/text/status colors plus elevation shadows from this single
/// extension so Light and Dark stay in lockstep with the design document.
class AppVisualTokens extends ThemeExtension<AppVisualTokens> {
  // Surface colors.
  final Color sidebar;
  final Color canvas;
  final Color panel;
  final Color elevated;
  final Color userBubble;
  final Color card;
  final Color cardHover;
  final Color softCard;
  final Color codeBg;
  final Color codeHeader;
  final Color hover;
  final Color hoverSubtle;
  final Color active;
  final Color panelSubtle;
  final Color elevatedSubtle;
  final Color selectionHighlight;
  final Color subtleTint;
  final Color searchHitSurface;
  final Color diffActiveOverlay;
  final Color scrim;

  // Borders.
  final Color hairline;
  final Color borderSubtle;
  final Color borderFocus;
  final Color focusRingSubtle;

  // Scroll & minimap indicators (>= 3.0:1 non-text contrast against canvas).
  final Color scrollIndicatorIdle;
  final Color scrollIndicatorActive;

  // Text & actions.
  final Color textPrimary;
  final Color textSecondary;
  final Color textTertiary;
  final Color actionBg;
  final Color actionBgHover;
  final Color actionFg;
  final Color actionDisabledBg;
  final Color actionDisabledFg;
  final Color link;
  final Color linkHover;

  // Status & semantic accents.
  final Color statusInfo;
  final Color statusInfoSurface;
  final Color statusInfoBorder;
  final Color statusSuccess;
  final Color statusSuccessSurface;
  final Color statusSuccessBorder;
  final Color statusWarning;
  final Color statusWarningSurface;
  final Color statusWarningBorder;
  final Color statusAttention;
  final Color statusLive;
  final Color dangerSurface;
  final Color dangerBorder;
  final Color dangerText;
  final Color dangerBadgeBg;
  final Color dangerBadgeFg;

  // Alert card surfaces & borders.
  final Color alertSurface;
  final Color alertSurfaceHover;
  final Color alertBorder;
  final Color alertBorderHover;
  final Color alertDivider;

  // Diff line backgrounds & markers.
  final Color diffAddedSurface;
  final Color diffAddedMarker;
  final Color diffRemovedSurface;
  final Color diffRemovedMarker;

  // Worker stream markers.
  final Color streamThinking;
  final Color streamThinkingSurface;
  final Color streamNeutralSurface;

  // Execution timing breakdown segments.
  final Color timingGeneration;
  final Color timingReadSearch;
  final Color timingCommand;
  final Color timingTool;

  // Shadows.
  final List<BoxShadow> floatingShadow;
  final List<BoxShadow> popoverShadow;
  final List<BoxShadow> cardShadow;
  final List<BoxShadow> segmentShadow;

  // Narrow dynamic color helpers for runtime-computed colors (role/plugin/status
  // accents, gradient fade endpoints, hex sanitization, disabled tints, and
  // animated canvas ripples) so feature code never writes ad-hoc `.withValues`.
  static Color transparentOf(Color color) => color.withValues(alpha: 0.0);
  static Color opaqueOf(Color color) => color.withValues(alpha: 1.0);
  static Color disabledOf(Color color) => color.withValues(alpha: 0.45);
  static Color accentSurface(Color accent) => accent.withValues(alpha: 0.14);
  static Color accentSubtleSurface(Color accent) =>
      accent.withValues(alpha: 0.12);
  static Color accentBorder(Color accent) => accent.withValues(alpha: 0.35);
  static Color accentSubtleBorder(Color accent) =>
      accent.withValues(alpha: 0.28);
  static Color animatedRipple(Color color, double alpha) =>
      color.withValues(alpha: alpha);

  /// Computes the inner corner radius for a child clipped inside a bordered
  /// container (`outer - borderWidth`) so inner and outer arcs stay concentric.
  static double innerRadius(double outer, {double borderWidth = 1.0}) =>
      (outer - borderWidth).clamp(0.0, double.infinity);

  // Layout constants (DESIGN.md `spacing:`).
  static const double headerHeight = 52.0;
  static const double readingMaxWidth = 768.0;
  static const double macOsTrafficLightsInset = 76.0;

  /// Minimum pointer target dimension (24x24 logical px) aligned with
  /// WCAG 2.2 SC 2.5.8 Target Size (Minimum) (Level AA) and Technique C42.
  static const double minTargetSize = 24.0;

  // Radius constants (DESIGN.md `rounded:` + §5 entity card `12px`).
  static const double radiusMicro = 2.0;
  static const double radius2xs = 4.0;
  static const double radiusXs = 6.0;
  static const double radiusSm = 8.0;
  static const double radiusMd = 10.0;
  static const double radiusCard = 12.0;
  static const double radiusLg = 14.0;
  static const double radiusXl = 20.0;
  static const double radius2xl = 24.0;
  static const double radiusFull = 999.0;

  const AppVisualTokens({
    required this.sidebar,
    required this.canvas,
    required this.panel,
    required this.elevated,
    required this.userBubble,
    required this.card,
    required this.cardHover,
    required this.softCard,
    required this.codeBg,
    required this.codeHeader,
    required this.hover,
    required this.hoverSubtle,
    required this.active,
    required this.panelSubtle,
    required this.elevatedSubtle,
    required this.selectionHighlight,
    required this.subtleTint,
    required this.searchHitSurface,
    required this.diffActiveOverlay,
    required this.scrim,
    required this.hairline,
    required this.borderSubtle,
    required this.borderFocus,
    required this.focusRingSubtle,
    required this.scrollIndicatorIdle,
    required this.scrollIndicatorActive,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
    required this.actionBg,
    required this.actionBgHover,
    required this.actionFg,
    required this.actionDisabledBg,
    required this.actionDisabledFg,
    required this.link,
    required this.linkHover,
    required this.statusInfo,
    required this.statusInfoSurface,
    required this.statusInfoBorder,
    required this.statusSuccess,
    required this.statusSuccessSurface,
    required this.statusSuccessBorder,
    required this.statusWarning,
    required this.statusWarningSurface,
    required this.statusWarningBorder,
    required this.statusAttention,
    required this.statusLive,
    required this.dangerSurface,
    required this.dangerBorder,
    required this.dangerText,
    required this.dangerBadgeBg,
    required this.dangerBadgeFg,
    required this.alertSurface,
    required this.alertSurfaceHover,
    required this.alertBorder,
    required this.alertBorderHover,
    required this.alertDivider,
    required this.diffAddedSurface,
    required this.diffAddedMarker,
    required this.diffRemovedSurface,
    required this.diffRemovedMarker,
    required this.streamThinking,
    required this.streamThinkingSurface,
    required this.streamNeutralSurface,
    required this.timingGeneration,
    required this.timingReadSearch,
    required this.timingCommand,
    required this.timingTool,
    required this.floatingShadow,
    required this.popoverShadow,
    required this.cardShadow,
    required this.segmentShadow,
  });

  static const light = AppVisualTokens(
    sidebar: Color(0xFFF9F9F8),
    canvas: Color(0xFFFFFFFF),
    panel: Color(0xFFF9F9F8),
    elevated: Color(0xFFFFFFFF),
    userBubble: Color(0xFFF4F4F5),
    card: Color(0xFFFFFFFF),
    cardHover: Color(0xFFF4F4F5),
    softCard: Color(0xFFF4F4F5),
    codeBg: Color(0xFFF9F9F8),
    codeHeader: Color(0xFFEFEFEF),
    hover: Color(0xFFF4F4F5),
    hoverSubtle: Color(0xFFF9F9F8),
    active: Color(0xFFEFEFEF),
    panelSubtle: Color(0x80F9F9F8),
    elevatedSubtle: Color(0x8CFFFFFF),
    selectionHighlight: Color(0x1F18181B),
    subtleTint: Color(0x0D18181B),
    searchHitSurface: Color(0x4D18181B),
    diffActiveOverlay: Color(0x99EFEFEF),
    scrim: Color(0x66000000),
    hairline: Color(0xFFE4E4E7),
    borderSubtle: Color(0xFFE4E4E7),
    borderFocus: Color(0xFF71717A),
    focusRingSubtle: Color(0x7318181B),
    scrollIndicatorIdle: Color(0xFF85858E),
    scrollIndicatorActive: Color(0xFF52525B),
    textPrimary: Color(0xFF18181B),
    textSecondary: Color(0xFF52525B),
    textTertiary: Color(0xFF5D5D66),
    actionBg: Color(0xFF18181B),
    actionBgHover: Color(0xFF27272A),
    actionFg: Color(0xFFFFFFFF),
    actionDisabledBg: Color(0xFFF4F4F5),
    actionDisabledFg: Color(0xFF71717A),
    link: Color(0xFF2563EB),
    linkHover: Color(0xFF1D4ED8),
    statusInfo: Color(0xFF2563EB),
    statusInfoSurface: Color(0xFFEFF6FF),
    statusInfoBorder: Color(0xFFBFDBFE),
    statusSuccess: Color(0xFF006C49),
    statusSuccessSurface: Color(0x66DCFCE7),
    statusSuccessBorder: Color(0xFFA7F3D0),
    statusWarning: Color(0xFF92400E),
    statusWarningSurface: Color(0x66FEF3C7),
    statusWarningBorder: Color(0xFFFDE68A),
    statusAttention: Color(0xFFDC2626),
    statusLive: Color(0xFF006C49),
    dangerSurface: Color(0x73FEE2E2),
    dangerBorder: Color(0x47DC2626),
    dangerText: Color(0xFFB91C1C),
    dangerBadgeBg: Color(0xFFDC2626),
    dangerBadgeFg: Color(0xFFFFFFFF),
    alertSurface: Color(0xFFFEF6F6),
    alertSurfaceHover: Color(0xFFFDECEC),
    alertBorder: Color(0xFFF1B8B8),
    alertBorderHover: Color(0xFFE58A8A),
    alertDivider: Color(0xFFF5D0D0),
    diffAddedSurface: Color(0xFFECFDF3),
    diffAddedMarker: Color(0xFF15803D),
    diffRemovedSurface: Color(0xFFFEF2F2),
    diffRemovedMarker: Color(0xFFB91C1C),
    streamThinking: Color(0xFF7C3AED),
    streamThinkingSurface: Color(0xFFF5F3FF),
    streamNeutralSurface: Color(0xFFF3F4F6),
    timingGeneration: Color(0xFF4F46E5),
    timingReadSearch: Color(0xFF047857),
    timingCommand: Color(0xFFB45309),
    timingTool: Color(0xFF2563EB),
    floatingShadow: [
      BoxShadow(color: Color(0x0F000000), blurRadius: 20, offset: Offset(0, 4)),
      BoxShadow(color: Color(0x0A000000), blurRadius: 3, offset: Offset(0, 1)),
    ],
    popoverShadow: [
      BoxShadow(color: Color(0x1A000000), blurRadius: 30, offset: Offset(0, 8)),
    ],
    cardShadow: [
      BoxShadow(color: Color(0x0A000000), blurRadius: 14, offset: Offset(0, 2)),
      BoxShadow(color: Color(0x06000000), blurRadius: 3, offset: Offset(0, 1)),
    ],
    segmentShadow: [
      BoxShadow(color: Color(0x0D000000), blurRadius: 4, offset: Offset(0, 1)),
    ],
  );

  static const dark = AppVisualTokens(
    sidebar: Color(0xFF0D0D0D),
    canvas: Color(0xFF0D0D0D),
    panel: Color(0xFF141416),
    elevated: Color(0xFF242428),
    userBubble: Color(0xFF1C1C1F),
    card: Color(0xFF141416),
    cardHover: Color(0xFF1C1C1F),
    softCard: Color(0xFF1C1C1F),
    codeBg: Color(0xFF0A0A0B),
    codeHeader: Color(0xFF141416),
    hover: Color(0xFF1C1C1F),
    hoverSubtle: Color(0xFF141416),
    active: Color(0xFF34343B),
    panelSubtle: Color(0x80141416),
    elevatedSubtle: Color(0x8C242428),
    selectionHighlight: Color(0x24FFFFFF),
    subtleTint: Color(0x14FAFAFA),
    searchHitSurface: Color(0x4DFFFFFF),
    diffActiveOverlay: Color(0x99242428),
    scrim: Color(0x85000000),
    hairline: Color(0xFF27272A),
    borderSubtle: Color(0xFF27272A),
    borderFocus: Color(0xFF82828C),
    focusRingSubtle: Color(0x73FFFFFF),
    scrollIndicatorIdle: Color(0xFF71717A),
    scrollIndicatorActive: Color(0xFFA1A1AA),
    textPrimary: Color(0xFFFAFAFA),
    textSecondary: Color(0xFFA1A1AA),
    textTertiary: Color(0xFFA1A1AA),
    actionBg: Color(0xFFFFFFFF),
    actionBgHover: Color(0xFFE4E4E7),
    actionFg: Color(0xFF0D0D0D),
    actionDisabledBg: Color(0xFF27272A),
    actionDisabledFg: Color(0xFFA1A1AA),
    link: Color(0xFFFFFFFF),
    linkHover: Color(0xFFE4E4E7),
    statusInfo: Color(0xFFFFFFFF),
    statusInfoSurface: Color(0xA61C1C1F),
    statusInfoBorder: Color(0xFF27272A),
    statusSuccess: Color(0xFF4EDEA3),
    statusSuccessSurface: Color(0x4D064E3B),
    statusSuccessBorder: Color(0xFF064E3B),
    statusWarning: Color(0xFFFFB77D),
    statusWarningSurface: Color(0x4D451A03),
    statusWarningBorder: Color(0xFF451A03),
    statusAttention: Color(0xFFFFB4AB),
    statusLive: Color(0xFF4EDEA3),
    dangerSurface: Color(0x4D7F1D1D),
    dangerBorder: Color(0x47FFB4AB),
    dangerText: Color(0xFFFFB4AB),
    dangerBadgeBg: Color(0x807F1D1D),
    dangerBadgeFg: Color(0xFFFFB4AB),
    alertSurface: Color(0xFF322325),
    alertSurfaceHover: Color(0xFF3A272A),
    alertBorder: Color(0xFF7A383A),
    alertBorderHover: Color(0xFFA64A4D),
    alertDivider: Color(0xFF542B2D),
    diffAddedSurface: Color(0xFF172D22),
    diffAddedMarker: Color(0xFF4ADE80),
    diffRemovedSurface: Color(0xFF331C1E),
    diffRemovedMarker: Color(0xFFF87171),
    streamThinking: Color(0xFFC084FC),
    streamThinkingSurface: Color(0xFF2B2038),
    streamNeutralSurface: Color(0xFF2E2E30),
    timingGeneration: Color(0xFF818CF8),
    timingReadSearch: Color(0xFF34D399),
    timingCommand: Color(0xFFFBBF24),
    timingTool: Color(0xFF60A5FA),
    floatingShadow: [
      BoxShadow(color: Color(0x47000000), blurRadius: 24, offset: Offset(0, 6)),
    ],
    popoverShadow: [
      BoxShadow(
        color: Color(0x73000000),
        blurRadius: 36,
        offset: Offset(0, 10),
      ),
    ],
    cardShadow: [
      BoxShadow(color: Color(0x33000000), blurRadius: 16, offset: Offset(0, 3)),
    ],
    segmentShadow: [],
  );

  @override
  AppVisualTokens copyWith({
    Color? sidebar,
    Color? canvas,
    Color? panel,
    Color? elevated,
    Color? userBubble,
    Color? card,
    Color? cardHover,
    Color? softCard,
    Color? codeBg,
    Color? codeHeader,
    Color? hover,
    Color? hoverSubtle,
    Color? active,
    Color? panelSubtle,
    Color? elevatedSubtle,
    Color? selectionHighlight,
    Color? subtleTint,
    Color? searchHitSurface,
    Color? diffActiveOverlay,
    Color? scrim,
    Color? hairline,
    Color? borderSubtle,
    Color? borderFocus,
    Color? focusRingSubtle,
    Color? scrollIndicatorIdle,
    Color? scrollIndicatorActive,
    Color? textPrimary,
    Color? textSecondary,
    Color? textTertiary,
    Color? actionBg,
    Color? actionBgHover,
    Color? actionFg,
    Color? actionDisabledBg,
    Color? actionDisabledFg,
    Color? link,
    Color? linkHover,
    Color? statusInfo,
    Color? statusInfoSurface,
    Color? statusInfoBorder,
    Color? statusSuccess,
    Color? statusSuccessSurface,
    Color? statusSuccessBorder,
    Color? statusWarning,
    Color? statusWarningSurface,
    Color? statusWarningBorder,
    Color? statusAttention,
    Color? statusLive,
    Color? dangerSurface,
    Color? dangerBorder,
    Color? dangerText,
    Color? dangerBadgeBg,
    Color? dangerBadgeFg,
    Color? alertSurface,
    Color? alertSurfaceHover,
    Color? alertBorder,
    Color? alertBorderHover,
    Color? alertDivider,
    Color? diffAddedSurface,
    Color? diffAddedMarker,
    Color? diffRemovedSurface,
    Color? diffRemovedMarker,
    Color? streamThinking,
    Color? streamThinkingSurface,
    Color? streamNeutralSurface,
    Color? timingGeneration,
    Color? timingReadSearch,
    Color? timingCommand,
    Color? timingTool,
    List<BoxShadow>? floatingShadow,
    List<BoxShadow>? popoverShadow,
    List<BoxShadow>? cardShadow,
    List<BoxShadow>? segmentShadow,
  }) {
    return AppVisualTokens(
      sidebar: sidebar ?? this.sidebar,
      canvas: canvas ?? this.canvas,
      panel: panel ?? this.panel,
      elevated: elevated ?? this.elevated,
      userBubble: userBubble ?? this.userBubble,
      card: card ?? this.card,
      cardHover: cardHover ?? this.cardHover,
      softCard: softCard ?? this.softCard,
      codeBg: codeBg ?? this.codeBg,
      codeHeader: codeHeader ?? this.codeHeader,
      hover: hover ?? this.hover,
      hoverSubtle: hoverSubtle ?? this.hoverSubtle,
      active: active ?? this.active,
      panelSubtle: panelSubtle ?? this.panelSubtle,
      elevatedSubtle: elevatedSubtle ?? this.elevatedSubtle,
      selectionHighlight: selectionHighlight ?? this.selectionHighlight,
      subtleTint: subtleTint ?? this.subtleTint,
      searchHitSurface: searchHitSurface ?? this.searchHitSurface,
      diffActiveOverlay: diffActiveOverlay ?? this.diffActiveOverlay,
      scrim: scrim ?? this.scrim,
      hairline: hairline ?? this.hairline,
      borderSubtle: borderSubtle ?? this.borderSubtle,
      borderFocus: borderFocus ?? this.borderFocus,
      focusRingSubtle: focusRingSubtle ?? this.focusRingSubtle,
      scrollIndicatorIdle: scrollIndicatorIdle ?? this.scrollIndicatorIdle,
      scrollIndicatorActive:
          scrollIndicatorActive ?? this.scrollIndicatorActive,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textTertiary: textTertiary ?? this.textTertiary,
      actionBg: actionBg ?? this.actionBg,
      actionBgHover: actionBgHover ?? this.actionBgHover,
      actionFg: actionFg ?? this.actionFg,
      actionDisabledBg: actionDisabledBg ?? this.actionDisabledBg,
      actionDisabledFg: actionDisabledFg ?? this.actionDisabledFg,
      link: link ?? this.link,
      linkHover: linkHover ?? this.linkHover,
      statusInfo: statusInfo ?? this.statusInfo,
      statusInfoSurface: statusInfoSurface ?? this.statusInfoSurface,
      statusInfoBorder: statusInfoBorder ?? this.statusInfoBorder,
      statusSuccess: statusSuccess ?? this.statusSuccess,
      statusSuccessSurface: statusSuccessSurface ?? this.statusSuccessSurface,
      statusSuccessBorder: statusSuccessBorder ?? this.statusSuccessBorder,
      statusWarning: statusWarning ?? this.statusWarning,
      statusWarningSurface: statusWarningSurface ?? this.statusWarningSurface,
      statusWarningBorder: statusWarningBorder ?? this.statusWarningBorder,
      statusAttention: statusAttention ?? this.statusAttention,
      statusLive: statusLive ?? this.statusLive,
      dangerSurface: dangerSurface ?? this.dangerSurface,
      dangerBorder: dangerBorder ?? this.dangerBorder,
      dangerText: dangerText ?? this.dangerText,
      dangerBadgeBg: dangerBadgeBg ?? this.dangerBadgeBg,
      dangerBadgeFg: dangerBadgeFg ?? this.dangerBadgeFg,
      alertSurface: alertSurface ?? this.alertSurface,
      alertSurfaceHover: alertSurfaceHover ?? this.alertSurfaceHover,
      alertBorder: alertBorder ?? this.alertBorder,
      alertBorderHover: alertBorderHover ?? this.alertBorderHover,
      alertDivider: alertDivider ?? this.alertDivider,
      diffAddedSurface: diffAddedSurface ?? this.diffAddedSurface,
      diffAddedMarker: diffAddedMarker ?? this.diffAddedMarker,
      diffRemovedSurface: diffRemovedSurface ?? this.diffRemovedSurface,
      diffRemovedMarker: diffRemovedMarker ?? this.diffRemovedMarker,
      streamThinking: streamThinking ?? this.streamThinking,
      streamThinkingSurface:
          streamThinkingSurface ?? this.streamThinkingSurface,
      streamNeutralSurface: streamNeutralSurface ?? this.streamNeutralSurface,
      timingGeneration: timingGeneration ?? this.timingGeneration,
      timingReadSearch: timingReadSearch ?? this.timingReadSearch,
      timingCommand: timingCommand ?? this.timingCommand,
      timingTool: timingTool ?? this.timingTool,
      floatingShadow: floatingShadow ?? this.floatingShadow,
      popoverShadow: popoverShadow ?? this.popoverShadow,
      cardShadow: cardShadow ?? this.cardShadow,
      segmentShadow: segmentShadow ?? this.segmentShadow,
    );
  }

  static List<BoxShadow> _lerpShadows(
    List<BoxShadow> a,
    List<BoxShadow> b,
    double t,
  ) {
    if (a.length != b.length) return t < 0.5 ? a : b;
    return [for (var i = 0; i < a.length; i++) BoxShadow.lerp(a[i], b[i], t)!];
  }

  @override
  AppVisualTokens lerp(ThemeExtension<AppVisualTokens>? other, double t) {
    if (other is! AppVisualTokens) return this;
    Color lerpColor(Color a, Color b) => Color.lerp(a, b, t)!;
    return AppVisualTokens(
      sidebar: lerpColor(sidebar, other.sidebar),
      canvas: lerpColor(canvas, other.canvas),
      panel: lerpColor(panel, other.panel),
      elevated: lerpColor(elevated, other.elevated),
      userBubble: lerpColor(userBubble, other.userBubble),
      card: lerpColor(card, other.card),
      cardHover: lerpColor(cardHover, other.cardHover),
      softCard: lerpColor(softCard, other.softCard),
      codeBg: lerpColor(codeBg, other.codeBg),
      codeHeader: lerpColor(codeHeader, other.codeHeader),
      hover: lerpColor(hover, other.hover),
      hoverSubtle: lerpColor(hoverSubtle, other.hoverSubtle),
      active: lerpColor(active, other.active),
      panelSubtle: lerpColor(panelSubtle, other.panelSubtle),
      elevatedSubtle: lerpColor(elevatedSubtle, other.elevatedSubtle),
      selectionHighlight: lerpColor(
        selectionHighlight,
        other.selectionHighlight,
      ),
      subtleTint: lerpColor(subtleTint, other.subtleTint),
      searchHitSurface: lerpColor(searchHitSurface, other.searchHitSurface),
      diffActiveOverlay: lerpColor(diffActiveOverlay, other.diffActiveOverlay),
      scrim: lerpColor(scrim, other.scrim),
      hairline: lerpColor(hairline, other.hairline),
      borderSubtle: lerpColor(borderSubtle, other.borderSubtle),
      borderFocus: lerpColor(borderFocus, other.borderFocus),
      focusRingSubtle: lerpColor(focusRingSubtle, other.focusRingSubtle),
      scrollIndicatorIdle: lerpColor(
        scrollIndicatorIdle,
        other.scrollIndicatorIdle,
      ),
      scrollIndicatorActive: lerpColor(
        scrollIndicatorActive,
        other.scrollIndicatorActive,
      ),
      textPrimary: lerpColor(textPrimary, other.textPrimary),
      textSecondary: lerpColor(textSecondary, other.textSecondary),
      textTertiary: lerpColor(textTertiary, other.textTertiary),
      actionBg: lerpColor(actionBg, other.actionBg),
      actionBgHover: lerpColor(actionBgHover, other.actionBgHover),
      actionFg: lerpColor(actionFg, other.actionFg),
      actionDisabledBg: lerpColor(actionDisabledBg, other.actionDisabledBg),
      actionDisabledFg: lerpColor(actionDisabledFg, other.actionDisabledFg),
      link: lerpColor(link, other.link),
      linkHover: lerpColor(linkHover, other.linkHover),
      statusInfo: lerpColor(statusInfo, other.statusInfo),
      statusInfoSurface: lerpColor(statusInfoSurface, other.statusInfoSurface),
      statusInfoBorder: lerpColor(statusInfoBorder, other.statusInfoBorder),
      statusSuccess: lerpColor(statusSuccess, other.statusSuccess),
      statusSuccessSurface: lerpColor(
        statusSuccessSurface,
        other.statusSuccessSurface,
      ),
      statusSuccessBorder: lerpColor(
        statusSuccessBorder,
        other.statusSuccessBorder,
      ),
      statusWarning: lerpColor(statusWarning, other.statusWarning),
      statusWarningSurface: lerpColor(
        statusWarningSurface,
        other.statusWarningSurface,
      ),
      statusWarningBorder: lerpColor(
        statusWarningBorder,
        other.statusWarningBorder,
      ),
      statusAttention: lerpColor(statusAttention, other.statusAttention),
      statusLive: lerpColor(statusLive, other.statusLive),
      dangerSurface: lerpColor(dangerSurface, other.dangerSurface),
      dangerBorder: lerpColor(dangerBorder, other.dangerBorder),
      dangerText: lerpColor(dangerText, other.dangerText),
      dangerBadgeBg: lerpColor(dangerBadgeBg, other.dangerBadgeBg),
      dangerBadgeFg: lerpColor(dangerBadgeFg, other.dangerBadgeFg),
      alertSurface: lerpColor(alertSurface, other.alertSurface),
      alertSurfaceHover: lerpColor(alertSurfaceHover, other.alertSurfaceHover),
      alertBorder: lerpColor(alertBorder, other.alertBorder),
      alertBorderHover: lerpColor(alertBorderHover, other.alertBorderHover),
      alertDivider: lerpColor(alertDivider, other.alertDivider),
      diffAddedSurface: lerpColor(diffAddedSurface, other.diffAddedSurface),
      diffAddedMarker: lerpColor(diffAddedMarker, other.diffAddedMarker),
      diffRemovedSurface: lerpColor(
        diffRemovedSurface,
        other.diffRemovedSurface,
      ),
      diffRemovedMarker: lerpColor(diffRemovedMarker, other.diffRemovedMarker),
      streamThinking: lerpColor(streamThinking, other.streamThinking),
      streamThinkingSurface: lerpColor(
        streamThinkingSurface,
        other.streamThinkingSurface,
      ),
      streamNeutralSurface: lerpColor(
        streamNeutralSurface,
        other.streamNeutralSurface,
      ),
      timingGeneration: lerpColor(timingGeneration, other.timingGeneration),
      timingReadSearch: lerpColor(timingReadSearch, other.timingReadSearch),
      timingCommand: lerpColor(timingCommand, other.timingCommand),
      timingTool: lerpColor(timingTool, other.timingTool),
      floatingShadow: _lerpShadows(floatingShadow, other.floatingShadow, t),
      popoverShadow: _lerpShadows(popoverShadow, other.popoverShadow, t),
      cardShadow: _lerpShadows(cardShadow, other.cardShadow, t),
      segmentShadow: _lerpShadows(segmentShadow, other.segmentShadow, t),
    );
  }
}

extension AppVisualTokensContext on BuildContext {
  /// Visual tokens for the current brightness. Falls back to a brightness
  /// matched static instance when the extension was never mounted on the
  /// theme (standalone widget tests), so chrome never crashes in isolation.
  AppVisualTokens get visualTokens {
    final ext = Theme.of(this).extension<AppVisualTokens>();
    if (ext != null) return ext;
    final brightness = Theme.of(this).brightness;
    return brightness == Brightness.dark
        ? AppVisualTokens.dark
        : AppVisualTokens.light;
  }
}
