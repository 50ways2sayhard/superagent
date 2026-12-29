import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../platform/system_fonts.dart';
import '../theme/app_visual_tokens.dart';

/// Returns whether the active UI should render macOS-style shortcut glyphs
/// (`⌘`, `⌥`) rather than `Ctrl` / `Alt`.
bool isMacOsShortcutPlatform(BuildContext context) {
  return (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) ||
      Theme.of(context).platform == TargetPlatform.macOS;
}

/// Compact monospace keyboard shortcut keycap pill shared by the quick-search
/// command palette and keyboard shortcuts cheat sheet dialog.
class ShortcutKeycap extends StatelessWidget {
  final String label;
  final bool active;
  final EdgeInsetsGeometry padding;

  const ShortcutKeycap({
    super.key,
    required this.label,
    this.active = false,
    this.padding = const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
  });

  @override
  Widget build(BuildContext context) {
    final tokens = context.visualTokens;
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: active ? tokens.canvas : tokens.panel,
        borderRadius: BorderRadius.circular(AppVisualTokens.radiusXs),
        border: Border.all(color: tokens.borderSubtle),
      ),
      child: Text(
        label,
        style: buildMonoTextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w500,
          color: active ? tokens.textPrimary : tokens.textSecondary,
        ),
      ),
    );
  }
}
