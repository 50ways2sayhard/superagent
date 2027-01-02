import 'dart:math' as math;
import 'dart:typed_data';

import 'package:equatable/equatable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../core/theme/app_theme.dart';

import '../theme/app_visual_tokens.dart';

const _kAutomationSources = <String>{
  'github',
  'gitlab',
  'cron',
  'internal',
  'superagent',
  'decision_log',
  'webhook',
};

const _kSourceAccentLightPalette = <Color>[
  Color(0xFF1D4ED8), // Blue
  Color(0xFF065F46), // Emerald
  Color(0xFF6D28D9), // Violet
  Color(0xFF92400E), // Amber
  Color(0xFF9F1239), // Rose
  Color(0xFF155E75), // Cyan
  Color(0xFF9A3412), // Orange
  Color(0xFF4338CA), // Indigo
];

const _kSourceAccentDarkPalette = <Color>[
  Color(0xFF93C5FD), // Blue
  Color(0xFF6EE7B7), // Emerald
  Color(0xFFC4B5FD), // Violet
  Color(0xFFFCD34D), // Amber
  Color(0xFFFDA4AF), // Rose
  Color(0xFF67E8F9), // Cyan
  Color(0xFFFDBA74), // Orange
  Color(0xFFA5B4FC), // Indigo
];

const _kBuiltInSourceLightColors = <String, Color>{
  'lark': Color(0xFF1D4ED8),
  'github': Color(0xFF4B5563),
  'gitlab': Color(0xFF9A3412),
  'webhook': Color(0xFF6D28D9),
  'cron': Color(0xFF92400E),
};

const _kBuiltInSourceDarkColors = <String, Color>{
  'lark': Color(0xFF93C5FD),
  'github': Color(0xFFD1D5DB),
  'gitlab': Color(0xFFFDBA74),
  'webhook': Color(0xFFC4B5FD),
  'cron': Color(0xFFFCD34D),
};

/// Returns the WCAG AA 8-color source accent palette for [brightness].
List<Color> sourceAccentPaletteForBrightness(Brightness brightness) =>
    brightness == Brightness.dark
    ? _kSourceAccentDarkPalette
    : _kSourceAccentLightPalette;

/// Returns the WCAG AA built-in source accent colors for [brightness].
Map<String, Color> builtInSourceAccentColorsForBrightness(
  Brightness brightness,
) => brightness == Brightness.dark
    ? _kBuiltInSourceDarkColors
    : _kBuiltInSourceLightColors;

/// Display metadata exposed for built-in or plugin-provided message sources.
class SourceDisplayMeta extends Equatable {
  final String source;
  final String? label;
  final String? avatar;
  final String? accentColorHex;
  final bool? humanChannel;
  final String? integrationId;

  const SourceDisplayMeta({
    required this.source,
    this.label,
    this.avatar,
    this.accentColorHex,
    this.humanChannel,
    this.integrationId,
  });

  @override
  List<Object?> get props => [
    source,
    label,
    avatar,
    accentColorHex,
    humanChannel,
    integrationId,
  ];
}

/// Provides live external source display metadata (from `GovernanceState`) to
/// conversation bubbles and avatars without coupling `lib/core/` to feature BLoCs.
class SourceDisplayScope extends InheritedWidget {
  final Map<String, SourceDisplayMeta> sources;

  const SourceDisplayScope({
    super.key,
    required this.sources,
    required super.child,
  });

  static SourceDisplayScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<SourceDisplayScope>();
  }

  SourceDisplayMeta? resolve(String? source) {
    final key = source?.trim().toLowerCase();
    if (key == null || key.isEmpty) return null;
    return sources[key];
  }

  @override
  bool updateShouldNotify(covariant SourceDisplayScope oldWidget) {
    if (oldWidget.sources.length != sources.length) return true;
    for (final entry in sources.entries) {
      if (oldWidget.sources[entry.key] != entry.value) return true;
    }
    return false;
  }
}

Color? parseHexColor(String? raw) {
  final s = raw?.trim();
  if (s == null || s.isEmpty) return null;
  final hex = s.startsWith('#') ? s.substring(1) : s;
  if (!RegExp(r'^[0-9a-fA-F]{6}([0-9a-fA-F]{2})?$').hasMatch(hex)) {
    return null;
  }
  final normalized = hex.length == 6 ? 'FF$hex' : hex;
  final value = int.tryParse(normalized, radix: 16);
  return value == null ? null : Color(value);
}

double _relativeLuminance(Color color) {
  double linearize(double channel) => channel <= 0.04045
      ? channel / 12.92
      : math.pow((channel + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * linearize(color.r) +
      0.7152 * linearize(color.g) +
      0.0722 * linearize(color.b);
}

double _contrastOnTint(Color accent, Color surface) {
  final bg = Color.alphaBlend(
    AppVisualTokens.accentSubtleSurface(accent),
    surface,
  );
  final l1 = _relativeLuminance(accent);
  final l2 = _relativeLuminance(bg);
  final lighter = math.max(l1, l2);
  final darker = math.min(l1, l2);
  return (lighter + 0.05) / (darker + 0.05);
}

/// Adjusts a plugin-supplied accent color's lightness so it meets >= 4.5:1
/// contrast (covering both >= 3.0:1 icons and >= 4.5:1 short text glyphs) on
/// the 12% alpha surface across all primary surfaces for [brightness].
Color _clampAccentForBrightness(Color raw, Brightness brightness) {
  final opaque = AppVisualTokens.opaqueOf(raw);
  final worstSurface = brightness == Brightness.dark
      ? AppVisualTokens.dark.elevated
      : AppVisualTokens.light.card;
  const targetRatio = 4.55;
  if (_contrastOnTint(opaque, worstSurface) >= targetRatio) {
    return opaque;
  }
  final hsl = HSLColor.fromColor(opaque);
  if (brightness == Brightness.dark) {
    var lo = hsl.lightness;
    var hi = 1.0;
    for (var i = 0; i < 14; i++) {
      final mid = (lo + hi) / 2;
      final candidate = hsl.withLightness(mid).toColor();
      if (_contrastOnTint(candidate, worstSurface) >= targetRatio) {
        hi = mid;
      } else {
        lo = mid;
      }
    }
    return hsl.withLightness(hi).toColor();
  } else {
    var lo = 0.0;
    var hi = hsl.lightness;
    for (var i = 0; i < 14; i++) {
      final mid = (lo + hi) / 2;
      final candidate = hsl.withLightness(mid).toColor();
      if (_contrastOnTint(candidate, worstSurface) >= targetRatio) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    return hsl.withLightness(lo).toColor();
  }
}

Color sourceAccentColor(
  String? source, {
  String? accentColorHex,
  Brightness brightness = Brightness.light,
}) {
  final parsed = parseHexColor(accentColorHex);
  if (parsed != null) {
    return _clampAccentForBrightness(parsed, brightness);
  }
  final key = (source ?? '').trim().toLowerCase();
  final builtIn = builtInSourceAccentColorsForBrightness(brightness)[key];
  if (builtIn != null) return builtIn;
  final palette = sourceAccentPaletteForBrightness(brightness);
  var hash = 0;
  for (final code in key.runes) {
    hash = (hash * 31 + code) & 0x7fffffff;
  }
  return palette[hash % palette.length];
}

IconData? resolveLucideIcon(String? spec) {
  final s = spec?.trim().toLowerCase();
  if (s == null || !s.startsWith('lucide:')) return null;
  return switch (s.substring('lucide:'.length)) {
    'send' => LucideIcons.send,
    'mail' => LucideIcons.mail,
    'message-square' => LucideIcons.messageSquare,
    'plug' => LucideIcons.plug,
    'bell' => LucideIcons.bell,
    'git-merge' => LucideIcons.gitMerge,
    'git-pull-request' => LucideIcons.gitPullRequest,
    'git-branch' => LucideIcons.gitBranch,
    'globe' => LucideIcons.globe,
    'bot' => LucideIcons.bot,
    'terminal' => LucideIcons.terminal,
    'sparkles' => LucideIcons.sparkles,
    'hash' => LucideIcons.hash,
    'webhook' => LucideIcons.webhook,
    'inbox' => LucideIcons.inbox,
    'radio' => LucideIcons.radio,
    'shield' => LucideIcons.shield,
    'cpu' => LucideIcons.cpu,
    'zap' => LucideIcons.zap,
    _ => null,
  };
}

String defaultExternalSourceLabel(String? source) {
  final key = source?.trim().toLowerCase() ?? '';
  return switch (key) {
    'lark' => '飞书',
    'github' => 'GitHub',
    'gitlab' => 'GitLab',
    'webhook' => 'Webhook',
    'cron' => '定时任务',
    'internal' || 'superagent' => '系统',
    'decision_log' => '决策日志',
    '' => '外部',
    _ => source!.trim(),
  };
}

/// Glyph identifying the source a person-authored message arrived through.
IconData personSourceIcon(String? source) => switch (source) {
  'cli' => LucideIcons.terminal,
  'github' => LucideIcons.circleDot,
  'cron' => LucideIcons.clock,
  'internal' || 'superagent' || 'decision_log' => LucideIcons.bot,
  'webhook' => LucideIcons.webhook,
  'lark' => LucideIcons.send,
  _ => LucideIcons.user,
};

/// Whether the source is a live human channel, honoring explicit plugin metadata
/// and treating known automation sources as non-human.
bool personSourceIsHuman(String? source, {SourceDisplayMeta? meta}) {
  if (meta?.humanChannel != null) return meta!.humanChannel!;
  final key = source?.trim().toLowerCase();
  if (key == null || key.isEmpty) return true;
  return !_kAutomationSources.contains(key);
}

Uint8List? _decodeDataImage(String? raw) {
  final s = raw?.trim();
  if (s == null || !s.toLowerCase().startsWith('data:image/')) return null;
  try {
    return UriData.parse(s).contentAsBytes();
  } catch (_) {
    return null;
  }
}

/// Reusable circular badge for external sources and plugin cards. Supports
/// `data:image/*` base64 URIs, `lucide:<name>` icons, emoji/short text glyphs,
/// and deterministic fallback icons tinted with [accentColorHex].
class SourceAvatarBadge extends StatelessWidget {
  final String? source;
  final String? avatar;
  final String? accentColorHex;
  final double size;
  final bool useNeutralTone;
  final BoxShape shape;
  final BorderRadius? borderRadius;

  /// Optional semantic label for standalone call sites without adjacent text.
  /// When omitted or empty, the badge is excluded from semantics as decorative.
  final String? semanticLabel;

  const SourceAvatarBadge({
    super.key,
    this.source,
    this.avatar,
    this.accentColorHex,
    this.size = 32,
    this.useNeutralTone = false,
    this.shape = BoxShape.circle,
    this.borderRadius,
    this.semanticLabel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.theme;
    final tokens = context.visualTokens;
    final accent = sourceAccentColor(
      source,
      accentColorHex: accentColorHex,
      brightness: Theme.of(context).brightness,
    );
    final imageBytes = _decodeDataImage(avatar);
    final lucideIcon = resolveLucideIcon(avatar);
    final trimmedAvatar = avatar?.trim();
    final isShortGlyph =
        imageBytes == null &&
        lucideIcon == null &&
        trimmedAvatar != null &&
        trimmedAvatar.isNotEmpty &&
        trimmedAvatar.runes.length <= 2;

    Widget content;
    if (imageBytes != null) {
      content = ClipRRect(
        borderRadius: shape == BoxShape.circle
            ? BorderRadius.circular(size)
            : (borderRadius ?? BorderRadius.circular(AppVisualTokens.radiusMd)),
        child: Image.memory(
          imageBytes,
          width: size,
          height: size,
          fit: BoxFit.cover,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => Icon(
            personSourceIcon(source),
            size: size * 0.48,
            color: useNeutralTone ? theme.colors.mutedForeground : accent,
          ),
        ),
      );
    } else if (lucideIcon != null) {
      content = Icon(
        lucideIcon,
        size: size * 0.48,
        color: useNeutralTone ? theme.colors.mutedForeground : accent,
      );
    } else if (isShortGlyph) {
      content = Text(
        trimmedAvatar,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: size * 0.48,
          height: 1.0,
          color: useNeutralTone ? theme.colors.mutedForeground : accent,
        ),
      );
    } else {
      content = Icon(
        personSourceIcon(source),
        size: size * 0.48,
        color: useNeutralTone ? theme.colors.mutedForeground : accent,
      );
    }

    final visual = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: shape,
        borderRadius: shape == BoxShape.circle ? null : borderRadius,
        color: useNeutralTone
            ? theme.colors.secondary
            : AppVisualTokens.accentSubtleSurface(accent),
        border: Border.all(
          color: useNeutralTone
              ? tokens.borderSubtle
              : AppVisualTokens.accentSubtleBorder(accent),
        ),
      ),
      child: content,
    );

    final label = semanticLabel?.trim();
    if (label != null && label.isNotEmpty) {
      return Semantics(
        label: label,
        image: true,
        excludeSemantics: true,
        child: visual,
      );
    }
    return ExcludeSemantics(child: visual);
  }
}

/// Circular avatar pinned to a person bubble, resolving plugin display metadata
/// from [SourceDisplayScope] when available.
class PersonSourceAvatar extends StatelessWidget {
  final String? source;
  final double size;

  /// Optional semantic label for standalone call sites without adjacent text.
  /// When omitted or empty, the avatar is excluded from semantics as decorative.
  final String? semanticLabel;

  const PersonSourceAvatar({
    super.key,
    this.source,
    this.size = 32,
    this.semanticLabel,
  });

  @override
  Widget build(BuildContext context) {
    final meta = SourceDisplayScope.maybeOf(context)?.resolve(source);
    final human = personSourceIsHuman(source, meta: meta);
    final isLocal =
        source == null ||
        source == 'gui' ||
        source == 'cli' ||
        source == 'user';
    final hasSemanticLabel =
        semanticLabel != null && semanticLabel!.trim().isNotEmpty;
    final badge = KeyedSubtree(
      key: Key('shell.personAvatar.${source ?? 'user'}'),
      child: SourceAvatarBadge(
        source: source,
        avatar: meta?.avatar,
        accentColorHex: meta?.accentColorHex ?? (isLocal ? null : null),
        size: size,
        useNeutralTone: !human,
        semanticLabel: semanticLabel,
      ),
    );
    if (isLocal) return badge;
    final tooltipLabel = meta?.label ?? defaultExternalSourceLabel(source);
    final tooltip =
        meta?.integrationId != null && meta!.integrationId!.isNotEmpty
        ? '$tooltipLabel (${meta.integrationId})'
        : tooltipLabel;
    return Tooltip(
      message: tooltip,
      excludeFromSemantics: !hasSemanticLabel,
      child: badge,
    );
  }
}
