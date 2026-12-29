import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// Returns whether the active UI should render macOS-style shortcut glyphs
/// (`⌘`, `⌥`) rather than `Ctrl` / `Alt`.
bool isMacOsShortcutPlatform(BuildContext context) {
  return (!kIsWeb && defaultTargetPlatform == TargetPlatform.macOS) ||
      Theme.of(context).platform == TargetPlatform.macOS;
}
