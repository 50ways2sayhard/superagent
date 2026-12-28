import 'dart:typed_data';

import 'package:equatable/equatable.dart';
import 'package:material_ui/material_ui.dart';
import 'package:forui/forui.dart';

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

const _kSourceAccentPalette = <Color>[
  Color(0xFF2563EB), // Blue
  Color(0xFF059669), // Emerald
  Color(0xFF7C3AED), // Violet
  Color(0xFFD97706), // Amber
  Color(0xFFE11D48), // Rose
  Color(0xFF0891B2), // Cyan
  Color(0xFFEA580C), // Orange
  Color(0xFF4F46E5), // Indigo
];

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

Color sourceAccentColor(String? source, {String? accentColorHex}) {
  final parsed = parseHexColor(accentColorHex);
  if (parsed != null) return parsed;
  final key = (source ?? '').trim().toLowerCase();
  if (key == 'lark') return const Color(0xFF3370FF);
  if (key == 'github') return const Color(0xFF6E7681);
  if (key == 'gitlab') return const Color(0xFFFC6D26);
  if (key == 'webhook') return const Color(0xFF7C3AED);
  if (key == 'cron') return const Color(0xFFD97706);
  var hash = 0;
  for (final code in key.runes) {
    hash = (hash * 31 + code) & 0x7fffffff;
  }
  return _kSourceAccentPalette[hash % _kSourceAccentPalette.length];
}

IconData? resolveLucideIcon(String? spec) {
  final s = spec?.trim().toLowerCase();
  if (s == null || !s.startsWith('lucide:')) return null;
  return switch (s.substring('lucide:'.length)) {
    'send' => FLucideIcons.send,
    'mail' => FLucideIcons.mail,
    'message-square' => FLucideIcons.messageSquare,
    'plug' => FLucideIcons.plug,
    'bell' => FLucideIcons.bell,
    'git-merge' => FLucideIcons.gitMerge,
    'git-pull-request' => FLucideIcons.gitPullRequest,
    'git-branch' => FLucideIcons.gitBranch,
    'globe' => FLucideIcons.globe,
    'bot' => FLucideIcons.bot,
    'terminal' => FLucideIcons.terminal,
    'sparkles' => FLucideIcons.sparkles,
    'hash' => FLucideIcons.hash,
    'webhook' => FLucideIcons.webhook,
    'inbox' => FLucideIcons.inbox,
    'radio' => FLucideIcons.radio,
    'shield' => FLucideIcons.shield,
    'cpu' => FLucideIcons.cpu,
    'zap' => FLucideIcons.zap,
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
  'cli' => FLucideIcons.terminal,
  'github' => FLucideIcons.circleDot,
  'cron' => FLucideIcons.clock,
  'internal' || 'superagent' || 'decision_log' => FLucideIcons.bot,
  'webhook' => FLucideIcons.webhook,
  'lark' => FLucideIcons.send,
  _ => FLucideIcons.user,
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
    final accent = sourceAccentColor(source, accentColorHex: accentColorHex);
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
            : accent.withValues(alpha: 0.12),
        border: Border.all(
          color: useNeutralTone
              ? tokens.borderSubtle
              : accent.withValues(alpha: 0.28),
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
