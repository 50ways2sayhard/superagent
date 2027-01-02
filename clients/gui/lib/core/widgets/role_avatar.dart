import 'package:material_ui/material_ui.dart';
import 'package:superagent_ui/superagent_ui.dart';

import '../theme/app_visual_tokens.dart';

/// Unified diameter for speaker avatars across all conversation timelines
/// (Main Session, Plan conversation, Ticket conversation, and Right Panel).
const double kConversationAvatarSize = 18;

/// Telegram-style emoji reaction badge tucked inside a user prompt card once a
/// role claims the task.
const kRoleAvatarPresets = <String>[
  '🤖',
  '🧑‍💻',
  '🔍',
  '📝',
  '🎨',
  '🛡️',
  '🚀',
  '📊',
  '🦉',
  '🦊',
  '⚡',
  '🧭',
];

const _kRoleAccentLightPalette = <Color>[
  Color(0xFF1D4ED8), // Blue
  Color(0xFF065F46), // Emerald
  Color(0xFF6D28D9), // Violet
  Color(0xFF92400E), // Amber
  Color(0xFF9F1239), // Rose
  Color(0xFF155E75), // Cyan
  Color(0xFF9A3412), // Orange
  Color(0xFF4338CA), // Indigo
];

const _kRoleAccentDarkPalette = <Color>[
  Color(0xFF93C5FD), // Blue
  Color(0xFF6EE7B7), // Emerald
  Color(0xFFC4B5FD), // Violet
  Color(0xFFFCD34D), // Amber
  Color(0xFFFDA4AF), // Rose
  Color(0xFF67E8F9), // Cyan
  Color(0xFFFDBA74), // Orange
  Color(0xFFA5B4FC), // Indigo
];

/// Returns the WCAG AA 8-color role accent palette for [brightness].
List<Color> roleAccentPaletteForBrightness(Brightness brightness) =>
    brightness == Brightness.dark
    ? _kRoleAccentDarkPalette
    : _kRoleAccentLightPalette;

bool isImageAvatarUrl(String? raw) {
  final s = raw?.trim().toLowerCase() ?? '';
  return s.startsWith('http://') ||
      s.startsWith('https://') ||
      s.startsWith('data:image/');
}

/// Deterministic semantic accent color for a role name, shared across avatars,
/// chat bubbles, and the composer routing bar.
Color roleAccentColor(
  String roleName, {
  Brightness brightness = Brightness.light,
}) {
  final palette = roleAccentPaletteForBrightness(brightness);
  final lower = roleName.trim().toLowerCase();
  if (lower.contains('coder') ||
      lower.contains('dev') ||
      lower.contains('engineer') ||
      lower.contains('exec')) {
    return palette[0]; // Blue
  }
  if (lower.contains('review') || lower.contains('audit')) {
    return palette[2]; // Violet
  }
  if (lower.contains('research') ||
      lower.contains('insight') ||
      lower.contains('analyst')) {
    return palette[5]; // Cyan
  }
  if (lower.contains('design') ||
      lower.contains('artist') ||
      lower.contains('captain')) {
    return palette[3]; // Amber
  }
  if (lower.contains('ops') ||
      lower.contains('infra') ||
      lower.contains('sre')) {
    return palette[1]; // Emerald
  }
  var hash = 0;
  for (final code in lower.runes) {
    hash = (hash * 31 + code) & 0x7fffffff;
  }
  return palette[hash % palette.length];
}

/// Circular role avatar rendered across chat bubbles, reaction pills, and role cards.
/// Supports emojis/text glyphs, HTTP/HTTPS URLs, and base64 `data:image/*` URIs,
/// with deterministic per-role accent coloring and initial fallback.
class RoleAvatar extends StatelessWidget {
  final String roleName;
  final String? avatar;
  final double size;

  /// Optional semantic label for standalone call sites without adjacent speaker
  /// text. When omitted or empty, the avatar is excluded from semantics as
  /// decorative (WCAG 2.2 SC 1.1.1 Situation F).
  final String? semanticLabel;

  const RoleAvatar({
    super.key,
    required this.roleName,
    this.avatar,
    this.size = 24,
    this.semanticLabel,
  });

  Widget _buildFallback(Color accent) {
    final trimmed = roleName.trim();
    final runes = trimmed.runes.toList();
    final initial = runes.isEmpty
        ? '?'
        : String.fromCharCode(runes.first).toUpperCase();
    return Center(
      child: Text(
        initial,
        style: TextStyle(
          fontSize: size * 0.46,
          fontWeight: FontWeight.w700,
          color: accent,
          height: 1.0,
        ),
      ),
    );
  }

  Widget _buildInner(Color accent) {
    final trimmed = avatar?.trim() ?? '';
    if (trimmed.isEmpty) return _buildFallback(accent);
    if (trimmed.toLowerCase().startsWith('data:image/')) {
      try {
        final bytes = UriData.fromUri(Uri.parse(trimmed)).contentAsBytes();
        return ClipOval(
          child: Image.memory(
            bytes,
            width: size,
            height: size,
            fit: BoxFit.cover,
            excludeFromSemantics: true,
            errorBuilder: (_, _, _) => _buildFallback(accent),
          ),
        );
      } catch (_) {
        return _buildFallback(accent);
      }
    }
    if (trimmed.toLowerCase().startsWith('http://') ||
        trimmed.toLowerCase().startsWith('https://')) {
      return ClipOval(
        child: Image.network(
          trimmed,
          width: size,
          height: size,
          fit: BoxFit.cover,
          excludeFromSemantics: true,
          errorBuilder: (_, _, _) => _buildFallback(accent),
        ),
      );
    }
    // Render emoji at a single fixed size inside FittedBox so macOS uses one
    // consistent Apple Color Emoji strike across 18/24/28/40px avatars instead
    // of jumping horizontally between bitmap strike tables.
    return Center(
      child: SizedBox.square(
        dimension: size * 0.66,
        child: FittedBox(
          fit: BoxFit.contain,
          alignment: Alignment.center,
          child: Text(
            trimmed,
            textAlign: TextAlign.center,
            maxLines: 1,
            softWrap: false,
            strutStyle: StrutStyle.disabled,
            style: const TextStyle(
              inherit: false,
              fontSize: 20,
              height: 1.0,
              letterSpacing: 0,
              wordSpacing: 0,
              leadingDistribution: TextLeadingDistribution.even,
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent = roleAccentColor(
      roleName,
      brightness: Theme.of(context).brightness,
    );
    final visual = Container(
      key: Key('shell.roleAvatar.$roleName'),
      width: size,
      height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: AppVisualTokens.accentSurface(accent),
        border: Border.all(color: AppVisualTokens.accentBorder(accent)),
      ),
      child: _buildInner(accent),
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

/// Default avatar for unassigned/router SuperAgent replies.
class DefaultAgentAvatar extends StatelessWidget {
  final double size;

  /// Optional semantic label for standalone call sites without adjacent text.
  /// When omitted or empty, the avatar is excluded from semantics as decorative.
  final String? semanticLabel;

  const DefaultAgentAvatar({
    super.key,
    this.size = kConversationAvatarSize,
    this.semanticLabel,
  });

  @override
  Widget build(BuildContext context) {
    final visual = SaAvatar(
      role: SaAvatarRole.subagent,
      child: SizedBox(
        width: size,
        height: size,
        child: Center(
          child: SaIcon(
            SaIconKind.grain,
            size: size * 0.52,
            color: context.visualTokens.textSecondary,
          ),
        ),
      ),
    );
    final sized = SizedBox(width: size, height: size, child: visual);
    final label = semanticLabel?.trim();
    if (label != null && label.isNotEmpty) {
      return Semantics(
        label: label,
        image: true,
        excludeSemantics: true,
        child: sized,
      );
    }
    return ExcludeSemantics(child: sized);
  }
}

/// Compact bottom signature & metadata row shared by assistant/role replies
/// across Main Session, Plan conversation, Ticket conversation, and Right Panel.
class MessageSignatureRow extends StatelessWidget {
  final Widget avatar;
  final String speaker;
  final List<Widget> badges;
  final List<Widget> metaItems;

  /// Optional widget pinned to the far right of the same line — normally the
  /// hover action bar — so a reply's identity and its actions share one
  /// compact footer row instead of stacking two rows of chrome.
  ///
  /// Needs a bounded width (every conversation bubble has one); without a
  /// [trailing] widget the signature stays an unconstrained [Wrap].
  final Widget? trailing;

  const MessageSignatureRow({
    super.key,
    required this.avatar,
    required this.speaker,
    this.badges = const [],
    this.metaItems = const [],
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    final dot = Text(
      '·',
      style: TextStyle(fontSize: 11.5, color: tokens.textTertiary),
    );
    final signature = Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            avatar,
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                speaker,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: tokens.textSecondary,
                ),
              ),
            ),
          ],
        ),
        ...badges,
        for (final item in metaItems) ...[dot, item],
      ],
    );
    final trailing = this.trailing;
    if (trailing == null) return signature;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: signature),
        const SizedBox(width: 8),
        trailing,
      ],
    );
  }
}
